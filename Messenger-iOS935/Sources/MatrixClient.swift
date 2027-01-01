import Foundation

// All network traffic flows exclusively through curl_bridge (OpenSSL 3.x + libcurl).
// URLSession is intentionally NOT used because iOS 9.3.5 CFNetwork lacks TLS 1.3
// and modern Cloudflare cipher suites required by https://matrix.beeper.com.
final class MatrixClient {
    static let shared = MatrixClient()

    private let workQueue = DispatchQueue(label: "com.messenger.ios9.matrix_http", qos: .userInitiated)
    private let syncQueue = DispatchQueue(label: "com.messenger.ios9.matrix_sync", qos: .userInitiated)
    private var session: MatrixSession?
    private var roomCache: [String: MatrixRoom] = [:]
    private let avatarCache = NSCache<NSString, NSData>()
    private let cacheLock = NSLock()

    private init() {
        avatarCache.countLimit = 30
    }

    var currentSession: MatrixSession? {
        return session
    }

    func configure(with newSession: MatrixSession) {
        self.session = newSession
        SessionStore.shared.saveSession(newSession)
        restoreCachedRoomSummaries()
    }

    func logout() {
        self.session = nil
        cacheLock.lock()
        roomCache.removeAll()
        cacheLock.unlock()
        SessionStore.shared.clearSession()
        E2EEManager.shared.resetAll()
    }

    // MARK: - Low-level libcurl JSON wrapper
    func performRequest(
        homeserver: String? = nil,
        method: String,
        path: String,
        query: [String: String]? = nil,
        bodyJSON: String? = nil,
        accessTokenOverride: String? = nil,
        timeoutSeconds: Int32 = 45,
        useSyncQueue: Bool = false,
        completion: @escaping (Result<[String: Any], MatrixClientError>) -> Void
    ) {
        let baseHS: String
        if let overrideHS = homeserver {
            baseHS = SafeURL.normalizeHomeserver(overrideHS)
        } else if let activeSession = self.session {
            baseHS = SafeURL.normalizeHomeserver(activeSession.homeserver)
        } else {
            DispatchQueue.main.async {
                completion(.failure(.notAuthenticated))
            }
            return
        }

        let token = accessTokenOverride ?? self.session?.accessToken
        var urlString = baseHS + path

        if let queryParams = query, !queryParams.isEmpty {
            var pairs = [String]()
            for (k, v) in queryParams {
                pairs.append("\(SafeURL.encodePathComponent(k))=\(SafeURL.encodePathComponent(v))")
            }
            urlString += "?" + pairs.joined(separator: "&")
        }

        let targetQueue = useSyncQueue ? syncQueue : workQueue
        targetQueue.async {
            autoreleasepool {
                var response = CurlHttpResponse(
                    http_status: 0,
                    curl_code: 0,
                    body: nil,
                    body_len: 0,
                    error_msg: nil
                )

                let ok: Int32 = method.withCString { methodPtr -> Int32 in
                    urlString.withCString { urlPtr -> Int32 in
                        if let body = bodyJSON {
                            return body.withCString { bodyPtr -> Int32 in
                                if let authToken = token, !authToken.isEmpty {
                                    return authToken.withCString { tokenPtr -> Int32 in
                                        return curl_http_request(methodPtr, urlPtr, tokenPtr, bodyPtr, timeoutSeconds, &response)
                                    }
                                } else {
                                    return curl_http_request(methodPtr, urlPtr, nil, bodyPtr, timeoutSeconds, &response)
                                }
                            }
                        } else {
                            if let authToken = token, !authToken.isEmpty {
                                return authToken.withCString { tokenPtr -> Int32 in
                                    return curl_http_request(methodPtr, urlPtr, tokenPtr, nil, timeoutSeconds, &response)
                                }
                            } else {
                                return curl_http_request(methodPtr, urlPtr, nil, nil, timeoutSeconds, &response)
                            }
                        }
                    }
                }

                let status = response.http_status
                let curlCode = response.curl_code
                let bodyStr: String
                if let rawBody = response.body {
                    bodyStr = String(cString: rawBody)
                } else {
                    bodyStr = ""
                }
                let errStr: String
                if let rawErr = response.error_msg {
                    errStr = String(cString: rawErr)
                } else {
                    errStr = "Request failed"
                }

                curl_http_response_free(&response)

                if ok == 0 || curlCode != 0 {
                    DispatchQueue.main.async {
                        completion(.failure(.network(code: curlCode, message: errStr)))
                    }
                    return
                }
                if status < 200 || status >= 300 {
                    DispatchQueue.main.async {
                        completion(.failure(.http(status: status, body: bodyStr)))
                    }
                    return
                }
                if bodyStr.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines).isEmpty {
                    DispatchQueue.main.async {
                        completion(.success([:]))
                    }
                    return
                }
                guard let parsed = SafeJSON.parseObject(bodyStr) else {
                    if path.hasPrefix("/user/login") {
                        DispatchQueue.main.async {
                            completion(.success(["raw": bodyStr]))
                        }
                    } else {
                        DispatchQueue.main.async {
                            completion(.failure(.invalidJSON))
                        }
                    }
                    return
                }
                if let errCode = parsed["errcode"] as? String {
                    let errMsg = (parsed["error"] as? String) ?? errCode
                    DispatchQueue.main.async {
                        completion(.failure(.apiError(code: errCode, message: errMsg)))
                    }
                    return
                }
                DispatchQueue.main.async {
                    completion(.success(parsed))
                }
            }
        }
    }

    // MARK: - Authentication (Access Token syt_... & Password fallback)
    func loginWithAccessToken(
        homeserver: String,
        accessToken: String,
        completion: @escaping (Result<MatrixSession, MatrixClientError>) -> Void
    ) {
        let normalizedHS = SafeURL.normalizeHomeserver(homeserver)
        let trimmedToken = accessToken.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)

        performRequest(
            homeserver: normalizedHS,
            method: "GET",
            path: "/_matrix/client/v3/account/whoami",
            accessTokenOverride: trimmedToken
        ) { [weak self] result in
            switch result {
            case .failure(let err):
                completion(.failure(err))
            case .success(let json):
                guard let userId = json["user_id"] as? String, !userId.isEmpty else {
                    completion(.failure(.apiError(code: "M_INVALID", message: "whoami did not return user_id")))
                    return
                }
                let deviceId = (json["device_id"] as? String) ?? "MESSENGER_IOS9_\(Int64(Date().timeIntervalSince1970))"
                let newSession = MatrixSession(
                    homeserver: normalizedHS,
                    userId: userId,
                    deviceId: deviceId,
                    accessToken: trimmedToken
                )
                self?.configure(with: newSession)
                E2EEManager.shared.bootstrap(for: newSession)
                completion(.success(newSession))
            }
        }
    }

    func loginWithPassword(
        homeserver: String,
        username: String,
        password: String,
        completion: @escaping (Result<MatrixSession, MatrixClientError>) -> Void
    ) {
        let normalizedHS = SafeURL.normalizeHomeserver(homeserver)
        let payload: [String: Any] = [
            "type": "m.login.password",
            "identifier": [
                "type": "m.id.user",
                "user": username.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
            ],
            "password": password,
            "initial_device_display_name": "Messenger iOS 9.3.5"
        ]
        guard let body = SafeJSON.encode(payload) else {
            completion(.failure(.invalidJSON))
            return
        }

        performRequest(
            homeserver: normalizedHS,
            method: "POST",
            path: "/_matrix/client/v3/login",
            bodyJSON: body,
            accessTokenOverride: ""
        ) { [weak self] result in
            switch result {
            case .failure(let err):
                completion(.failure(err))
            case .success(let json):
                guard let userId = json["user_id"] as? String,
                      let accessToken = json["access_token"] as? String else {
                    completion(.failure(.apiError(code: "M_LOGIN_FAILED", message: "Missing user_id or access_token")))
                    return
                }
                let deviceId = (json["device_id"] as? String) ?? "MESSENGER_IOS9"
                let newSession = MatrixSession(
                    homeserver: normalizedHS,
                    userId: userId,
                    deviceId: deviceId,
                    accessToken: accessToken
                )
                self?.configure(with: newSession)
                E2EEManager.shared.bootstrap(for: newSession)
                completion(.success(newSession))
            }
        }
    }

    // MARK: - Beeper Email + Verification Code (Separate Device Session via org.matrix.login.jwt)
    func requestBeeperEmailCode(
        email: String,
        completion: @escaping (Result<String, MatrixClientError>) -> Void
    ) {
        let trimmedEmail = email.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        guard !trimmedEmail.isEmpty, trimmedEmail.contains("@") else {
            completion(.failure(.apiError(code: "INVALID_EMAIL", message: "Please enter a valid Beeper email address.")))
            return
        }

        let beeperAPI = "https://api.beeper.com"
        let beeperAuth = "BEEPER-PRIVATE-API-PLEASE-DONT-USE"

        performRequest(
            homeserver: beeperAPI,
            method: "POST",
            path: "/user/login",
            bodyJSON: "{}",
            accessTokenOverride: beeperAuth
        ) { [weak self] startResult in
            guard let strongSelf = self else {
                return
            }
            switch startResult {
            case .failure(let err):
                completion(.failure(.apiError(code: "EMAIL_STEP1", message: err.readableMessage)))
            case .success(let startJSON):
                guard let requestId = startJSON["request"] as? String, !requestId.isEmpty else {
                    completion(.failure(.apiError(code: "EMAIL_STEP1", message: "Missing login request ID from api.beeper.com.")))
                    return
                }
                let emailPayload: [String: Any] = [
                    "request": requestId,
                    "email": trimmedEmail,
                    "appType": "bbctl",
                    "onlyExistingAccounts": true
                ]
                guard let emailBody = SafeJSON.encode(emailPayload) else {
                    completion(.failure(.invalidJSON))
                    return
                }
                strongSelf.performRequest(
                    homeserver: beeperAPI,
                    method: "POST",
                    path: "/user/login/email",
                    bodyJSON: emailBody,
                    accessTokenOverride: beeperAuth
                ) { emailResult in
                    switch emailResult {
                    case .failure(let err):
                        completion(.failure(.apiError(code: "EMAIL_STEP2", message: err.readableMessage)))
                    case .success:
                        completion(.success(requestId))
                    }
                }
            }
        }
    }

    func completeBeeperEmailLogin(
        homeserver: String,
        requestId: String,
        code: String,
        completion: @escaping (Result<MatrixSession, MatrixClientError>) -> Void
    ) {
        let trimmedCode = code.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        guard !trimmedCode.isEmpty else {
            completion(.failure(.apiError(code: "MISSING_CODE", message: "Enter the verification code sent to your email.")))
            return
        }

        let normalizedHS = SafeURL.normalizeHomeserver(homeserver)
        let beeperAPI = "https://api.beeper.com"
        let beeperAuth = "BEEPER-PRIVATE-API-PLEASE-DONT-USE"

        let verifyPayload: [String: Any] = [
            "request": requestId,
            "response": trimmedCode,
            "appType": "bbctl",
            "onlyExistingAccounts": true
        ]
        guard let verifyBody = SafeJSON.encode(verifyPayload) else {
            completion(.failure(.invalidJSON))
            return
        }

        performRequest(
            homeserver: beeperAPI,
            method: "POST",
            path: "/user/login/response",
            bodyJSON: verifyBody,
            accessTokenOverride: beeperAuth
        ) { [weak self] respResult in
            guard let strongSelf = self else {
                return
            }
            switch respResult {
            case .failure(let err):
                completion(.failure(.apiError(code: "EMAIL_VERIFY", message: err.readableMessage)))
            case .success(let json):
                if let matrixObj = json["matrix"] as? [String: Any],
                   let directToken = matrixObj["accessToken"] as? String,
                   !directToken.isEmpty {
                    strongSelf.loginWithAccessToken(homeserver: normalizedHS, accessToken: directToken, completion: completion)
                    return
                }

                let jwtToken = (json["token"] as? String)
                    ?? (json["loginToken"] as? String)
                    ?? (json["login_token"] as? String)
                    ?? (json["jwt"] as? String)
                guard let validJWT = jwtToken, !validJWT.isEmpty else {
                    let keysList = Array(json.keys).sorted().joined(separator: ",")
                    completion(.failure(.apiError(code: "EMAIL_VERIFY", message: "No login token returned (keys: \(keysList)).")))
                    return
                }

                let jwtLoginPayload: [String: Any] = [
                    "type": "org.matrix.login.jwt",
                    "token": validJWT,
                    "initial_device_display_name": "Messenger iOS 9.3.5"
                ]
                guard let matrixBody = SafeJSON.encode(jwtLoginPayload) else {
                    completion(.failure(.invalidJSON))
                    return
                }

                strongSelf.performRequest(
                    homeserver: normalizedHS,
                    method: "POST",
                    path: "/_matrix/client/v3/login",
                    bodyJSON: matrixBody,
                    accessTokenOverride: ""
                ) { matrixResult in
                    switch matrixResult {
                    case .failure(let err):
                        completion(.failure(.apiError(code: "MATRIX_JWT", message: err.readableMessage)))
                    case .success(let loginJSON):
                        guard let userId = loginJSON["user_id"] as? String,
                              let accessToken = loginJSON["access_token"] as? String else {
                            completion(.failure(.apiError(code: "M_LOGIN_FAILED", message: "Missing user_id or access_token from JWT login.")))
                            return
                        }
                        let deviceId = (loginJSON["device_id"] as? String) ?? "MESSENGER_IOS9_\(Int64(Date().timeIntervalSince1970))"
                        let newSession = MatrixSession(
                            homeserver: normalizedHS,
                            userId: userId,
                            deviceId: deviceId,
                            accessToken: accessToken
                        )
                        strongSelf.configure(with: newSession)
                        E2EEManager.shared.bootstrap(for: newSession)
                        completion(.success(newSession))
                    }
                }
            }
        }
    }

    // MARK: - Sync Loop
    func sync(
        timeoutMs: Int = 10000,
        completion: @escaping (Result<SyncBatchResult, MatrixClientError>) -> Void
    ) {
        let isInitialSync: Bool
        var query: [String: String] = [:]
        if let since = SessionStore.shared.loadNextBatch(), !since.isEmpty {
            isInitialSync = false
            query["since"] = since
            query["timeout"] = "\(timeoutMs)"
        } else {
            isInitialSync = true
            // Use timeout=0 on initial sync so Beeper returns right away instead of hanging.
            query["timeout"] = "0"
            let initialFilter: [String: Any] = [
                "presence": ["types": [String]()],
                "account_data": ["types": [String]()],
                "room": [
                    "ephemeral": ["types": [String]()],
                    "account_data": ["types": [String]()],
                    "timeline": ["limit": 15],
                    "state": ["lazy_load_members": true]
                ]
            ]
            if let filterStr = SafeJSON.encode(initialFilter) {
                query["filter"] = filterStr
            }
        }

        let curlTimeout: Int32 = isInitialSync ? 60 : Int32((timeoutMs / 1000) + 25)
        performRequest(
            method: "GET",
            path: "/_matrix/client/v3/sync",
            query: query,
            timeoutSeconds: curlTimeout,
            useSyncQueue: true
        ) { [weak self] result in
            guard let strongSelf = self else {
                return
            }
            switch result {
            case .failure(let err):
                completion(.failure(err))
            case .success(let json):
                let nextBatch = (json["next_batch"] as? String) ?? ""
                if !nextBatch.isEmpty {
                    SessionStore.shared.saveNextBatch(nextBatch)
                }

                // 1. Handle incoming to_device Olm room keys FIRST so new timeline messages decrypt immediately.
                var toDeviceCount = 0
                if let toDevice = json["to_device"] as? [String: Any],
                   let events = toDevice["events"] as? [[String: Any]] {
                    toDeviceCount = events.count
                    E2EEManager.shared.processToDeviceEvents(events)
                }

                // 2. Check one-time key count and replenish if low.
                if let otkCounts = json["device_one_time_keys_count"] as? [String: Any],
                   let signedCount = otkCounts["signed_curve25519"] as? Int,
                   signedCount < 15 {
                    E2EEManager.shared.uploadKeysIfNeeded(forceOneTimeKeys: true)
                }

                // 3. Parse joined rooms.
                let roomsObj = json["rooms"] as? [String: Any]
                let joinMap = roomsObj?["join"] as? [String: Any] ?? [:]
                let myUserId = strongSelf.session?.userId ?? ""

                strongSelf.cacheLock.lock()
                for (roomId, rawRoomVal) in joinMap {
                    guard let roomDict = rawRoomVal as? [String: Any] else {
                        continue
                    }
                    var room = strongSelf.roomCache[roomId] ?? MatrixRoom(
                        roomId: roomId,
                        displayName: roomId,
                        hasExplicitName: false,
                        lastMessagePreview: "",
                        lastTimestampMs: 0,
                        unreadCount: 0,
                        isEncrypted: false,
                        isSpace: false,
                        encryptionAlgorithm: nil,
                        bridgeLabel: strongSelf.detectBridgeLabel(roomId: roomId, roomDict: roomDict),
                        avatarMxcUrl: nil,
                        messages: [],
                        memberNames: [:],
                        memberAvatars: [:],
                        heroIds: []
                    )

                    if let summaryObj = roomDict["summary"] as? [String: Any],
                       let heroes = summaryObj["m.heroes"] as? [String] {
                        room.heroIds = heroes
                    }

                    if let stateObj = roomDict["state"] as? [String: Any],
                       let stateEvents = stateObj["events"] as? [[String: Any]] {
                        strongSelf.applyStateEvents(stateEvents, to: &room)
                    }

                    if let unread = roomDict["unread_notifications"] as? [String: Any],
                       let count = unread["notification_count"] as? Int {
                        room.unreadCount = count
                    }

                    if let timelineObj = roomDict["timeline"] as? [String: Any],
                       let timelineEvents = timelineObj["events"] as? [[String: Any]] {
                        // Also apply state events that arrived inside the timeline (e.g., name/avatar/member updates)
                        strongSelf.applyStateEvents(timelineEvents, to: &room)
                        strongSelf.applyTimelineEvents(timelineEvents, to: &room, myUserId: myUserId)
                    }

                    strongSelf.finalizeRoomMetadata(&room, myUserId: myUserId)
                    strongSelf.roomCache[roomId] = room
                }

                let sortedRooms = strongSelf.roomCache.values
                    .filter { !$0.isSpace }
                    .sorted { lhs, rhs in
                        return lhs.lastTimestampMs > rhs.lastTimestampMs
                    }
                strongSelf.persistRoomSummariesLocked(sortedRooms)
                strongSelf.cacheLock.unlock()

                completion(.success(SyncBatchResult(
                    nextBatch: nextBatch,
                    roomsUpdated: sortedRooms,
                    toDeviceCount: toDeviceCount
                )))
            }
        }
    }

    func cachedRooms() -> [MatrixRoom] {
        cacheLock.lock()
        let sorted = roomCache.values
            .filter { !$0.isSpace }
            .sorted { lhs, rhs in
                return lhs.lastTimestampMs > rhs.lastTimestampMs
            }
        cacheLock.unlock()
        return sorted
    }

    func room(for roomId: String) -> MatrixRoom? {
        cacheLock.lock()
        let found = roomCache[roomId]
        cacheLock.unlock()
        return found
    }

    func cachedMemberIds(in roomId: String) -> [String] {
        cacheLock.lock()
        let ids = roomCache[roomId].map { Array($0.memberNames.keys) } ?? []
        cacheLock.unlock()
        return ids
    }

    func ensureAllJoinedRoomsLoaded(completion: @escaping ([MatrixRoom]) -> Void) {
        performRequest(method: "GET", path: "/_matrix/client/v3/joined_rooms", timeoutSeconds: 30) { [weak self] result in
            guard let strongSelf = self else {
                completion([])
                return
            }
            if case .success(let json) = result,
               let roomIds = json["joined_rooms"] as? [String] {
                strongSelf.cacheLock.lock()
                for rid in roomIds {
                    if strongSelf.roomCache[rid] == nil {
                        strongSelf.roomCache[rid] = MatrixRoom(
                            roomId: rid,
                            displayName: rid,
                            hasExplicitName: false,
                            lastMessagePreview: "",
                            lastTimestampMs: 0,
                            unreadCount: 0,
                            isEncrypted: false,
                            isSpace: false,
                            encryptionAlgorithm: nil,
                            bridgeLabel: nil,
                            avatarMxcUrl: nil,
                            messages: [],
                            memberNames: [:],
                            memberAvatars: [:],
                            heroIds: []
                        )
                    }
                }
                let sorted = strongSelf.roomCache.values
                    .filter { !$0.isSpace }
                    .sorted { lhs, rhs in
                        return lhs.lastTimestampMs > rhs.lastTimestampMs
                    }
                strongSelf.persistRoomSummariesLocked(sorted)
                strongSelf.cacheLock.unlock()
                completion(sorted)
            } else {
                completion(strongSelf.cachedRooms())
            }
        }
    }

    func fetchRoomMetadataRaw(roomId: String, completion: @escaping (MatrixRoom?) -> Void) {
        guard let activeSession = self.session else {
            completion(nil)
            return
        }
        let encoded = SafeURL.encodePathComponent(roomId)
        let baseHS = SafeURL.normalizeHomeserver(activeSession.homeserver)
        let token = activeSession.accessToken
        let urlString = "\(baseHS)/_matrix/client/v3/rooms/\(encoded)/state"
        let myUserId = activeSession.userId

        workQueue.async { [weak self] in
            autoreleasepool {
                var response = CurlHttpResponse(http_status: 0, curl_code: 0, body: nil, body_len: 0, error_msg: nil)
                let ok: Int32 = "GET".withCString { methodPtr -> Int32 in
                    urlString.withCString { urlPtr -> Int32 in
                        token.withCString { tokPtr -> Int32 in
                            return curl_http_request(methodPtr, urlPtr, tokPtr, nil, 30, &response)
                        }
                    }
                }
                var bodyStr = ""
                if let rawBody = response.body {
                    bodyStr = String(cString: rawBody)
                }
                let status = response.http_status
                let curlCode = response.curl_code
                curl_http_response_free(&response)

                var updatedRoom: MatrixRoom? = nil
                if ok == 1 && curlCode == 0 && status >= 200 && status < 300,
                   let data = bodyStr.data(using: .utf8),
                   let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
                   let stateEvents = parsed as? [[String: Any]],
                   let strongSelf = self {
                    strongSelf.cacheLock.lock()
                    var room = strongSelf.roomCache[roomId] ?? MatrixRoom(
                        roomId: roomId,
                        displayName: roomId,
                        hasExplicitName: false,
                        lastMessagePreview: "",
                        lastTimestampMs: 0,
                        unreadCount: 0,
                        isEncrypted: false,
                        isSpace: false,
                        encryptionAlgorithm: nil,
                        bridgeLabel: nil,
                        avatarMxcUrl: nil,
                        messages: [],
                        memberNames: [:],
                        memberAvatars: [:],
                        heroIds: []
                    )
                    strongSelf.applyStateEvents(stateEvents, to: &room)
                    if room.bridgeLabel == nil {
                        for ev in stateEvents {
                            let sender = (ev["sender"] as? String) ?? ""
                            if sender.contains("facebook") || sender.contains("meta") {
                                room.bridgeLabel = "Messenger"
                                break
                            } else if sender.contains("whatsapp") {
                                room.bridgeLabel = "WhatsApp"
                                break
                            } else if sender.contains("instagram") {
                                room.bridgeLabel = "Instagram"
                                break
                            } else if sender.contains("telegram") {
                                room.bridgeLabel = "Telegram"
                                break
                            }
                        }
                    }
                    strongSelf.finalizeRoomMetadata(&room, myUserId: myUserId)
                    strongSelf.roomCache[roomId] = room
                    let sorted = strongSelf.roomCache.values
                        .filter { !$0.isSpace }
                        .sorted { lhs, rhs in
                            return lhs.lastTimestampMs > rhs.lastTimestampMs
                        }
                    strongSelf.persistRoomSummariesLocked(sorted)
                    updatedRoom = room
                    strongSelf.cacheLock.unlock()
                }

                DispatchQueue.main.async {
                    completion(updatedRoom)
                }
            }
        }
    }

    func fetchRoomMessages(roomId: String, limit: Int = 40, completion: @escaping (Result<MatrixRoom, MatrixClientError>) -> Void) {
        let encoded = SafeURL.encodePathComponent(roomId)
        let myUserId = self.session?.userId ?? ""
        performRequest(
            method: "GET",
            path: "/_matrix/client/v3/rooms/\(encoded)/messages",
            query: ["dir": "b", "limit": "\(limit)"],
            timeoutSeconds: 45
        ) { [weak self] result in
            guard let strongSelf = self else {
                completion(.failure(.notAuthenticated))
                return
            }
            switch result {
            case .failure(let err):
                completion(.failure(err))
            case .success(let json):
                let chunk = (json["chunk"] as? [[String: Any]]) ?? []
                let stateArr = (json["state"] as? [[String: Any]]) ?? []
                let chronological = Array(chunk.reversed())

                strongSelf.cacheLock.lock()
                var room = strongSelf.roomCache[roomId] ?? MatrixRoom(
                    roomId: roomId,
                    displayName: roomId,
                    hasExplicitName: false,
                    lastMessagePreview: "",
                    lastTimestampMs: 0,
                    unreadCount: 0,
                    isEncrypted: false,
                    isSpace: false,
                    encryptionAlgorithm: nil,
                    bridgeLabel: nil,
                    avatarMxcUrl: nil,
                    messages: [],
                    memberNames: [:],
                    memberAvatars: [:],
                    heroIds: []
                )
                if !stateArr.isEmpty {
                    strongSelf.applyStateEvents(stateArr, to: &room)
                }
                strongSelf.applyStateEvents(chronological, to: &room)
                strongSelf.applyTimelineEvents(chronological, to: &room, myUserId: myUserId)
                strongSelf.finalizeRoomMetadata(&room, myUserId: myUserId)
                strongSelf.roomCache[roomId] = room
                let sorted = strongSelf.roomCache.values
                    .filter { !$0.isSpace }
                    .sorted { lhs, rhs in
                        return lhs.lastTimestampMs > rhs.lastTimestampMs
                    }
                strongSelf.persistRoomSummariesLocked(sorted)
                strongSelf.cacheLock.unlock()
                completion(.success(room))
            }
        }
    }

    func appendLocalMessage(_ message: MatrixMessage) {
        cacheLock.lock()
        if var room = roomCache[message.roomId] {
            if !room.messages.contains(where: { $0.eventId == message.eventId }) {
                room.messages.append(message)
                if message.timestampMs >= room.lastTimestampMs {
                    room.lastTimestampMs = message.timestampMs
                    room.lastMessagePreview = message.body
                }
                roomCache[message.roomId] = room
            }
        }
        cacheLock.unlock()
    }

    func updateLocalMessageEventId(
        roomId: String,
        localTempId: String,
        realEventId: String,
        state: MessageSendState,
        failureReason: String? = nil
    ) {
        cacheLock.lock()
        if var room = roomCache[roomId] {
            var updated = [MatrixMessage]()
            var alreadyHasReal = (realEventId != localTempId) && room.messages.contains(where: { $0.eventId == realEventId })
            for var msg in room.messages {
                if msg.eventId == localTempId {
                    if alreadyHasReal {
                        // Prefer preserving the local plaintext body if the echoed server copy failed decryption.
                        let localBody = msg.body
                        var idx = 0
                        while idx < updated.count {
                            if updated[idx].eventId == realEventId && !updated[idx].isDecrypted {
                                updated[idx].body = localBody
                                updated[idx].isDecrypted = true
                            }
                            idx += 1
                        }
                        continue
                    }
                    msg = MatrixMessage(
                        eventId: realEventId,
                        roomId: msg.roomId,
                        sender: msg.sender,
                        senderDisplayName: msg.senderDisplayName,
                        timestampMs: msg.timestampMs,
                        body: msg.body,
                        isEncrypted: msg.isEncrypted,
                        isDecrypted: msg.isDecrypted,
                        decryptionError: failureReason ?? msg.decryptionError,
                        isOutgoing: msg.isOutgoing,
                        sendState: state,
                        rawEvent: msg.rawEvent
                    )
                    alreadyHasReal = true
                }
                updated.append(msg)
            }
            room.messages = updated
            roomCache[roomId] = room
        }
        cacheLock.unlock()
    }

    func retryDecryptMessages(in roomId: String) -> [MatrixMessage] {
        cacheLock.lock()
        guard var room = roomCache[roomId] else {
            cacheLock.unlock()
            return []
        }
        var updatedMessages = [MatrixMessage]()
        for var msg in room.messages {
            if msg.isEncrypted && !msg.isDecrypted, let rawEvent = msg.rawEvent {
                if let decrypted = E2EEManager.shared.decryptMegolmEvent(roomId: roomId, event: rawEvent) {
                    if let content = decrypted["content"] as? [String: Any],
                       let body = content["body"] as? String {
                        msg.body = body
                        msg.isDecrypted = true
                        msg.decryptionError = nil
                    }
                }
            }
            updatedMessages.append(msg)
        }
        room.messages = updatedMessages
        if let lastMsg = updatedMessages.last {
            room.lastMessagePreview = lastMsg.body
        }
        roomCache[roomId] = room
        cacheLock.unlock()
        return updatedMessages
    }

    private func detectBridgeLabel(roomId: String, roomDict: [String: Any]) -> String? {
        if let stateObj = roomDict["state"] as? [String: Any],
           let stateEvents = stateObj["events"] as? [[String: Any]] {
            for ev in stateEvents {
                let sender = (ev["sender"] as? String) ?? ""
                if sender.contains("facebook") || sender.contains("meta") {
                    return "Messenger"
                }
                if sender.contains("whatsapp") {
                    return "WhatsApp"
                }
                if sender.contains("instagram") {
                    return "Instagram"
                }
                if sender.contains("telegram") {
                    return "Telegram"
                }
            }
        }
        return nil
    }

    private func isBridgeBotUserId(_ userId: String) -> Bool {
        let lower = userId.lowercased()
        return lower.contains("bot:") ||
            lower.contains("whatsappbot") ||
            lower.contains("messengerbot") ||
            lower.contains("instagrambot") ||
            lower.contains("telegrambot") ||
            lower.contains("beeperbot") ||
            lower.hasPrefix("@meta:") ||
            lower.hasPrefix("@facebookbot:")
    }

    private func applyStateEvents(_ events: [[String: Any]], to room: inout MatrixRoom) {
        for ev in events {
            let type = (ev["type"] as? String) ?? ""
            let content = (ev["content"] as? [String: Any]) ?? [:]
            if type == "m.room.create" {
                if let roomType = content["type"] as? String, roomType == "m.space" {
                    room.isSpace = true
                }
            } else if type == "m.room.name" {
                if let name = content["name"] as? String, !name.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines).isEmpty {
                    room.displayName = name
                    room.hasExplicitName = true
                }
            } else if type == "m.room.canonical_alias" {
                if !room.hasExplicitName, let alias = content["alias"] as? String, !alias.isEmpty {
                    room.displayName = alias
                }
            } else if type == "m.room.avatar" {
                if let url = content["url"] as? String, url.hasPrefix("mxc://") {
                    room.avatarMxcUrl = url
                }
            } else if type == "m.room.encryption" {
                room.isEncrypted = true
                room.encryptionAlgorithm = content["algorithm"] as? String
            } else if type == "m.room.member" {
                let stateKey = (ev["state_key"] as? String) ?? ""
                if stateKey.isEmpty {
                    continue
                }
                if let displayName = content["displayname"] as? String, !displayName.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines).isEmpty {
                    room.memberNames[stateKey] = displayName
                }
                if let avatarUrl = content["avatar_url"] as? String, avatarUrl.hasPrefix("mxc://") {
                    room.memberAvatars[stateKey] = avatarUrl
                }
            }
        }
    }

    private func finalizeRoomMetadata(_ room: inout MatrixRoom, myUserId: String) {
        if room.hasExplicitName {
            return
        }

        // Prefer non-bot hero members reported by Matrix summary.m.heroes
        var candidateIds = room.heroIds.filter { $0 != myUserId && !isBridgeBotUserId($0) }
        if candidateIds.isEmpty {
            candidateIds = room.heroIds.filter { $0 != myUserId }
        }
        if candidateIds.isEmpty {
            candidateIds = room.memberNames.keys.filter { $0 != myUserId && !isBridgeBotUserId($0) }.sorted()
        }
        if candidateIds.isEmpty {
            candidateIds = room.memberNames.keys.filter { $0 != myUserId }.sorted()
        }

        if let firstHero = candidateIds.first {
            if candidateIds.count == 1 {
                room.displayName = room.memberNames[firstHero] ?? firstHero
            } else {
                let names = candidateIds.prefix(3).map { room.memberNames[$0] ?? $0 }
                room.displayName = names.joined(separator: ", ")
            }
            if room.avatarMxcUrl == nil, let heroAvatar = room.memberAvatars[firstHero] {
                room.avatarMxcUrl = heroAvatar
            }
        }

        if room.displayName.hasPrefix("!") && room.bridgeLabel != nil {
            room.displayName = "\(room.bridgeLabel!) Chat"
        }
    }

    private func persistRoomSummariesLocked(_ rooms: [MatrixRoom]) {
        let summaries: [[String: Any]] = rooms.prefix(60).map { room in
            return [
                "room_id": room.roomId,
                "display_name": room.displayName,
                "preview": room.lastMessagePreview,
                "ts": NSNumber(value: room.lastTimestampMs),
                "unread": room.unreadCount,
                "encrypted": room.isEncrypted,
                "bridge": room.bridgeLabel ?? "",
                "avatar": room.avatarMxcUrl ?? ""
            ]
        }
        SessionStore.shared.saveRoomSummaries(summaries)
    }

    private func restoreCachedRoomSummaries() {
        let summaries = SessionStore.shared.loadRoomSummaries()
        if summaries.isEmpty {
            return
        }
        cacheLock.lock()
        for dict in summaries {
            guard let roomId = dict["room_id"] as? String, !roomId.isEmpty else {
                continue
            }
            if roomCache[roomId] != nil {
                continue
            }
            let bridgeRaw = (dict["bridge"] as? String) ?? ""
            let avatarRaw = (dict["avatar"] as? String) ?? ""
            let savedName = (dict["display_name"] as? String) ?? roomId
            let restored = MatrixRoom(
                roomId: roomId,
                displayName: savedName,
                hasExplicitName: !(savedName.hasPrefix("!") || savedName.hasPrefix("@")),
                lastMessagePreview: (dict["preview"] as? String) ?? "",
                lastTimestampMs: (dict["ts"] as? NSNumber)?.int64Value ?? 0,
                unreadCount: (dict["unread"] as? Int) ?? 0,
                isEncrypted: (dict["encrypted"] as? Bool) ?? false,
                isSpace: false,
                encryptionAlgorithm: nil,
                bridgeLabel: bridgeRaw.isEmpty ? nil : bridgeRaw,
                avatarMxcUrl: avatarRaw.isEmpty ? nil : avatarRaw,
                messages: [],
                memberNames: [:],
                memberAvatars: [:],
                heroIds: []
            )
            roomCache[roomId] = restored
        }
        cacheLock.unlock()
    }

    func downloadAvatar(mxcUrl: String, completion: @escaping (Data?) -> Void) {
        guard mxcUrl.hasPrefix("mxc://") else {
            completion(nil)
            return
        }
        if let cached = avatarCache.object(forKey: mxcUrl as NSString) {
            completion(cached as Data)
            return
        }
        guard let activeSession = self.session else {
            completion(nil)
            return
        }
        let withoutScheme = String(mxcUrl.dropFirst("mxc://".count))
        guard let slashIdx = withoutScheme.firstIndex(of: "/") else {
            completion(nil)
            return
        }
        let server = String(withoutScheme[..<slashIdx])
        let mediaId = String(withoutScheme[withoutScheme.index(after: slashIdx)...])
        if server.isEmpty || mediaId.isEmpty {
            completion(nil)
            return
        }
        let baseHS = SafeURL.normalizeHomeserver(activeSession.homeserver)
        let encServer = SafeURL.encodePathComponent(server)
        let encMedia = SafeURL.encodePathComponent(mediaId)
        let token = activeSession.accessToken

        // Try Matrix v1.11 authenticated media first (Beeper/Synapse), then legacy media v3.
        let primaryUrl = "\(baseHS)/_matrix/client/v1/media/thumbnail/\(encServer)/\(encMedia)?width=96&height=96&method=crop"
        let fallbackUrl = "\(baseHS)/_matrix/media/v3/thumbnail/\(encServer)/\(encMedia)?width=96&height=96&method=crop"

        workQueue.async { [weak self] in
            autoreleasepool {
                let fetchBytes: (String) -> Data? = { urlStr -> Data? in
                    var response = CurlHttpResponse(http_status: 0, curl_code: 0, body: nil, body_len: 0, error_msg: nil)
                    let ok: Int32 = "GET".withCString { methodPtr -> Int32 in
                        urlStr.withCString { urlPtr -> Int32 in
                            token.withCString { tokPtr -> Int32 in
                                return curl_http_request(methodPtr, urlPtr, tokPtr, nil, 20, &response)
                            }
                        }
                    }
                    var imageData: Data? = nil
                    if ok == 1 && response.curl_code == 0 && response.http_status >= 200 && response.http_status < 300,
                       let rawPtr = response.body, response.body_len > 0 {
                        imageData = Data(bytes: rawPtr, count: response.body_len)
                    }
                    curl_http_response_free(&response)
                    return imageData
                }

                let data = fetchBytes(primaryUrl) ?? fetchBytes(fallbackUrl)
                if let validData = data {
                    self?.avatarCache.setObject(validData as NSData, forKey: mxcUrl as NSString)
                }
                DispatchQueue.main.async {
                    completion(data)
                }
            }
        }
    }

    private func applyTimelineEvents(_ events: [[String: Any]], to room: inout MatrixRoom, myUserId: String) {
        var existingIds = Set<String>()
        for m in room.messages {
            existingIds.insert(m.eventId)
        }

        for ev in events {
            let type = (ev["type"] as? String) ?? ""
            let eventId = (ev["event_id"] as? String) ?? ""
            if eventId.isEmpty || existingIds.contains(eventId) {
                continue
            }

            if type == "m.room.encryption" {
                room.isEncrypted = true
                if let content = ev["content"] as? [String: Any] {
                    room.encryptionAlgorithm = content["algorithm"] as? String
                }
                continue
            }

            let sender = (ev["sender"] as? String) ?? ""
            let ts = (ev["origin_server_ts"] as? NSNumber)?.int64Value ?? 0
            let senderName = room.memberNames[sender] ?? sender
            let isOutgoing = (sender == myUserId)

            if type == "m.room.message" {
                guard let content = ev["content"] as? [String: Any],
                      let body = content["body"] as? String else {
                    continue
                }
                let msg = MatrixMessage(
                    eventId: eventId,
                    roomId: room.roomId,
                    sender: sender,
                    senderDisplayName: senderName,
                    timestampMs: ts,
                    body: body,
                    isEncrypted: false,
                    isDecrypted: true,
                    decryptionError: nil,
                    isOutgoing: isOutgoing,
                    sendState: .sent,
                    rawEvent: ev
                )
                room.messages.append(msg)
                existingIds.insert(eventId)
                if ts >= room.lastTimestampMs {
                    room.lastTimestampMs = ts
                    room.lastMessagePreview = body
                }
            } else if type == "m.room.encrypted" {
                room.isEncrypted = true
                if let decrypted = E2EEManager.shared.decryptMegolmEvent(roomId: room.roomId, event: ev) {
                    let decryptedType = (decrypted["type"] as? String) ?? ""
                    if decryptedType == "m.room.message",
                       let content = decrypted["content"] as? [String: Any],
                       let body = content["body"] as? String {
                        let msg = MatrixMessage(
                            eventId: eventId,
                            roomId: room.roomId,
                            sender: sender,
                            senderDisplayName: senderName,
                            timestampMs: ts,
                            body: body,
                            isEncrypted: true,
                            isDecrypted: true,
                            decryptionError: nil,
                            isOutgoing: isOutgoing,
                            sendState: .sent,
                            rawEvent: ev
                        )
                        room.messages.append(msg)
                        existingIds.insert(eventId)
                        if ts >= room.lastTimestampMs {
                            room.lastTimestampMs = ts
                            room.lastMessagePreview = body
                        }
                        continue
                    } else if decryptedType == "com.beeper.message_send_status",
                              let content = decrypted["content"] as? [String: Any] {
                        applyMessageSendStatus(content: content, to: &room)
                        continue
                    } else if !decryptedType.isEmpty {
                        // Decrypted cleanly (e.g., m.reaction or edit metadata); do not display as undecryptable.
                        continue
                    }
                }

                let placeholder = "Unable to decrypt — import 4S Recovery Key"
                let msg = MatrixMessage(
                    eventId: eventId,
                    roomId: room.roomId,
                    sender: sender,
                    senderDisplayName: senderName,
                    timestampMs: ts,
                    body: placeholder,
                    isEncrypted: true,
                    isDecrypted: false,
                    decryptionError: "Missing Megolm session key",
                    isOutgoing: isOutgoing,
                    sendState: .sent,
                    rawEvent: ev
                )
                room.messages.append(msg)
                existingIds.insert(eventId)
                if ts >= room.lastTimestampMs {
                    room.lastTimestampMs = ts
                    room.lastMessagePreview = "Encrypted message"
                }
            } else if type == "com.beeper.message_send_status" {
                if let content = ev["content"] as? [String: Any] {
                    applyMessageSendStatus(content: content, to: &room)
                }
            }
        }

        room.messages.sort { lhs, rhs in
            return lhs.timestampMs < rhs.timestampMs
        }
    }

    private func applyMessageSendStatus(content: [String: Any], to room: inout MatrixRoom) {
        guard let relates = content["m.relates_to"] as? [String: Any],
              let targetEventId = relates["event_id"] as? String,
              let status = content["status"] as? String else {
            return
        }
        let reason = (content["message"] as? String)
            ?? (content["error"] as? String)
            ?? (content["reason"] as? String)
            ?? status
        let upper = status.uppercased()
        var idx = 0
        while idx < room.messages.count {
            if room.messages[idx].eventId == targetEventId {
                if upper.contains("FAIL") {
                    room.messages[idx].sendState = .failed
                    room.messages[idx].decryptionError = reason
                } else if upper.contains("SUCCESS") {
                    room.messages[idx].sendState = .sent
                    room.messages[idx].decryptionError = nil
                }
                break
            }
            idx += 1
        }
    }

    // MARK: - Outbound Sending (Plaintext & Full E2EE Megolm)
    func sendMessage(
        roomId: String,
        body: String,
        isEncrypted: Bool,
        completion: @escaping (Result<String, MatrixClientError>) -> Void
    ) {
        let txnId = SessionStore.shared.nextTransactionId(prefix: "msg")
        let encodedRoomId = SafeURL.encodePathComponent(roomId)

        if !isEncrypted {
            let content: [String: Any] = [
                "msgtype": "m.text",
                "body": body
            ]
            guard let jsonStr = SafeJSON.encode(content) else {
                completion(.failure(.invalidJSON))
                return
            }
            performRequest(
                method: "PUT",
                path: "/_matrix/client/v3/rooms/\(encodedRoomId)/send/m.room.message/\(txnId)",
                bodyJSON: jsonStr
            ) { result in
                switch result {
                case .failure(let err):
                    completion(.failure(err))
                case .success(let json):
                    let eventId = (json["event_id"] as? String) ?? txnId
                    completion(.success(eventId))
                }
            }
            return
        }

        // Full E2EE outbound Megolm pipeline:
        // 1. Fetch joined members -> 2. Query device keys -> 3. Claim OTKs & sendToDevice m.room_key -> 4. olm_group_encrypt & PUT m.room.encrypted
        E2EEManager.shared.prepareAndEncryptMessage(roomId: roomId, body: body) { [weak self] cryptoResult in
            guard let strongSelf = self else {
                return
            }
            switch cryptoResult {
            case .failure(let err):
                completion(.failure(err))
            case .success(let encryptedContent):
                guard let payloadJSON = SafeJSON.encode(encryptedContent) else {
                    completion(.failure(.invalidJSON))
                    return
                }
                strongSelf.performRequest(
                    method: "PUT",
                    path: "/_matrix/client/v3/rooms/\(encodedRoomId)/send/m.room.encrypted/\(txnId)",
                    bodyJSON: payloadJSON
                ) { sendResult in
                    switch sendResult {
                    case .failure(let err):
                        completion(.failure(err))
                    case .success(let json):
                        let eventId = (json["event_id"] as? String) ?? txnId
                        completion(.success(eventId))
                    }
                }
            }
        }
    }

    // MARK: - Key Management & 4S Backup Endpoints
    func fetchJoinedMembers(roomId: String, completion: @escaping (Result<[String], MatrixClientError>) -> Void) {
        let encoded = SafeURL.encodePathComponent(roomId)
        performRequest(method: "GET", path: "/_matrix/client/v3/rooms/\(encoded)/joined_members") { result in
            switch result {
            case .failure(let err):
                completion(.failure(err))
            case .success(let json):
                let joined = (json["joined"] as? [String: Any]) ?? [:]
                completion(.success(Array(joined.keys)))
            }
        }
    }

    func queryDeviceKeysWithTrust(userIds: [String], completion: @escaping (Result<DeviceQueryTrustResult, MatrixClientError>) -> Void) {
        var deviceKeysReq = [String: Any]()
        for uid in userIds {
            deviceKeysReq[uid] = [String]()
        }
        let payload: [String: Any] = [
            "device_keys": deviceKeysReq,
            "timeout": 10000
        ]
        guard let body = SafeJSON.encode(payload) else {
            completion(.failure(.invalidJSON))
            return
        }
        let myUserId = self.session?.userId ?? ""
        performRequest(method: "POST", path: "/_matrix/client/v3/keys/query", bodyJSON: body, timeoutSeconds: 30) { result in
            switch result {
            case .failure(let err):
                completion(.failure(err))
            case .success(let json):
                var devices = [DeviceKeyInfo]()
                var sigKeysByDevice = [String: [String]]()
                let userMap = (json["device_keys"] as? [String: Any]) ?? [:]
                for (uid, rawDevices) in userMap {
                    guard let devDict = rawDevices as? [String: Any] else {
                        continue
                    }
                    for (did, rawInfo) in devDict {
                        guard let info = rawInfo as? [String: Any],
                              let keys = info["keys"] as? [String: Any] else {
                            continue
                        }
                        let cKey = (keys["curve25519:\(did)"] as? String) ?? ""
                        let eKey = (keys["ed25519:\(did)"] as? String) ?? ""
                        if !cKey.isEmpty && !eKey.isEmpty {
                            devices.append(DeviceKeyInfo(
                                userId: uid,
                                deviceId: did,
                                curve25519Key: cKey,
                                ed25519Key: eKey
                            ))
                            if let sigsAll = info["signatures"] as? [String: Any],
                               let userSigs = sigsAll[uid] as? [String: Any] {
                                sigKeysByDevice["\(uid)|\(did)"] = Array(userSigs.keys)
                            }
                        }
                    }
                }

                var selfSigningKeyIds = [String]()
                if !myUserId.isEmpty,
                   let ssAll = json["self_signing_keys"] as? [String: Any],
                   let mySS = ssAll[myUserId] as? [String: Any],
                   let ssKeys = mySS["keys"] as? [String: Any] {
                    selfSigningKeyIds = Array(ssKeys.keys)
                }

                completion(.success(DeviceQueryTrustResult(
                    devices: devices,
                    selfSigningKeyIds: selfSigningKeyIds,
                    signatureKeysByDevice: sigKeysByDevice
                )))
            }
        }
    }

    func queryDeviceKeys(userIds: [String], completion: @escaping (Result<[DeviceKeyInfo], MatrixClientError>) -> Void) {
        queryDeviceKeysWithTrust(userIds: userIds) { result in
            switch result {
            case .failure(let err):
                completion(.failure(err))
            case .success(let trustRes):
                completion(.success(trustRes.devices))
            }
        }
    }

    func claimOneTimeKeys(devices: [DeviceKeyInfo], completion: @escaping (Result<[String: String], MatrixClientError>) -> Void) {
        var claimMap = [String: [String: String]]()
        for dev in devices {
            var userEntry = claimMap[dev.userId] ?? [:]
            userEntry[dev.deviceId] = "signed_curve25519"
            claimMap[dev.userId] = userEntry
        }
        let payload: [String: Any] = [
            "one_time_keys": claimMap,
            "timeout": 10000
        ]
        guard let body = SafeJSON.encode(payload) else {
            completion(.failure(.invalidJSON))
            return
        }
        performRequest(method: "POST", path: "/_matrix/client/v3/keys/claim", bodyJSON: body, timeoutSeconds: 30) { result in
            switch result {
            case .failure(let err):
                completion(.failure(err))
            case .success(let json):
                var claimed = [String: String]()
                let otkUsers = (json["one_time_keys"] as? [String: Any]) ?? [:]
                for (uid, rawDevs) in otkUsers {
                    guard let devMap = rawDevs as? [String: Any] else {
                        continue
                    }
                    for (did, rawKeyDict) in devMap {
                        guard let keyDict = rawKeyDict as? [String: Any] else {
                            continue
                        }
                        for (_, val) in keyDict {
                            if let keyObj = val as? [String: Any],
                               let keyStr = keyObj["key"] as? String {
                                claimed["\(uid)|\(did)"] = keyStr
                                break
                            }
                        }
                    }
                }
                completion(.success(claimed))
            }
        }
    }

    func sendToDeviceEncrypted(messages: [String: [String: [String: Any]]], completion: @escaping (Result<Void, MatrixClientError>) -> Void) {
        let txnId = SessionStore.shared.nextTransactionId(prefix: "todevice")
        let payload: [String: Any] = ["messages": messages]
        guard let body = SafeJSON.encode(payload) else {
            completion(.failure(.invalidJSON))
            return
        }
        performRequest(
            method: "PUT",
            path: "/_matrix/client/v3/sendToDevice/m.room.encrypted/\(txnId)",
            bodyJSON: body
        ) { result in
            switch result {
            case .failure(let err):
                completion(.failure(err))
            case .success:
                completion(.success(()))
            }
        }
    }

    func uploadDeviceAndOneTimeKeys(payload: [String: Any], completion: @escaping (Result<Void, MatrixClientError>) -> Void) {
        guard let body = SafeJSON.encode(payload) else {
            completion(.failure(.invalidJSON))
            return
        }
        performRequest(method: "POST", path: "/_matrix/client/v3/keys/upload", bodyJSON: body) { result in
            switch result {
            case .failure(let err):
                completion(.failure(err))
            case .success:
                completion(.success(()))
            }
        }
    }

    func uploadKeySignatures(payload: [String: Any], completion: @escaping (Result<Void, MatrixClientError>) -> Void) {
        guard let body = SafeJSON.encode(payload) else {
            completion(.failure(.invalidJSON))
            return
        }
        performRequest(method: "POST", path: "/_matrix/client/v3/keys/signatures/upload", bodyJSON: body) { result in
            switch result {
            case .failure(let err):
                completion(.failure(err))
            case .success(let json):
                if let failures = json["failures"] as? [String: Any], !failures.isEmpty {
                    let detail = SafeJSON.encode(failures) ?? "signature rejected"
                    completion(.failure(.apiError(code: "M_SIG_FAIL", message: detail)))
                } else {
                    completion(.success(()))
                }
            }
        }
    }

    func fetchAccountData(type: String, completion: @escaping (Result<[String: Any], MatrixClientError>) -> Void) {
        guard let activeSession = self.session else {
            completion(.failure(.notAuthenticated))
            return
        }
        let encodedUser = SafeURL.encodePathComponent(activeSession.userId)
        let encodedType = SafeURL.encodePathComponent(type)
        performRequest(
            method: "GET",
            path: "/_matrix/client/v3/user/\(encodedUser)/account_data/\(encodedType)",
            completion: completion
        )
    }

    func fetchRoomKeyBackupVersion(completion: @escaping (Result<[String: Any], MatrixClientError>) -> Void) {
        performRequest(method: "GET", path: "/_matrix/client/v3/room_keys/version", completion: completion)
    }

    func fetchRoomKeys(version: String, completion: @escaping (Result<[String: Any], MatrixClientError>) -> Void) {
        performRequest(
            method: "GET",
            path: "/_matrix/client/v3/room_keys/keys",
            query: ["version": version],
            timeoutSeconds: 90,
            completion: completion
        )
    }
}
