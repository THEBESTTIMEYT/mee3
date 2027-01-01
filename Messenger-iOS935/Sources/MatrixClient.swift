import Foundation

// All network traffic flows exclusively through curl_bridge (OpenSSL 3.x + libcurl).
// URLSession is intentionally NOT used because iOS 9.3.5 CFNetwork lacks TLS 1.3
// and modern Cloudflare cipher suites required by https://matrix.beeper.com.
final class MatrixClient {
    static let shared = MatrixClient()

    private let workQueue = DispatchQueue(label: "com.messenger.ios9.matrix_http", qos: .userInitiated)
    private let syncQueue = DispatchQueue(label: "com.messenger.ios9.matrix_sync", qos: .userInitiated)
    private let cloudQueue = DispatchQueue(label: "com.messenger.ios9.cloud_browser", qos: .userInitiated)
    private var session: MatrixSession?
    private var roomCache: [String: MatrixRoom] = [:]
    private let avatarCache = NSCache<NSString, NSData>()
    private let mediaDataCache = NSCache<NSString, NSData>()
    private let cacheLock = NSLock()
    private var serverClockOffsetMs: Int64 = 0
    private var hasServerClockOffset = false
    var onIncomingMessages: (([MatrixMessage], [String: String]) -> Void)?

    private init() {
        avatarCache.countLimit = 25
        mediaDataCache.countLimit = 14
        mediaDataCache.totalCostLimit = 8 * 1024 * 1024
    }

    var currentSession: MatrixSession? {
        return session
    }

    func trimMemoryCaches(aggressive: Bool) {
        avatarCache.removeAllObjects()
        mediaDataCache.removeAllObjects()
        if aggressive {
            cacheLock.lock()
            for (rid, var room) in roomCache {
                if room.messages.count > 60 {
                    room.messages = Array(room.messages.suffix(60))
                    roomCache[rid] = room
                }
            }
            cacheLock.unlock()
        }
    }

    func clearTempMediaCache() -> String {
        trimMemoryCaches(aggressive: false)
        var freedBytes: Int64 = 0
        let fm = FileManager.default
        let tempPath = NSTemporaryDirectory()
        if let files = try? fm.contentsOfDirectory(atPath: tempPath) {
            for name in files {
                if name.hasPrefix("voice_") || name.hasPrefix("play_") || name.hasPrefix("vid_") || name.hasPrefix("audio_") {
                    let full = (tempPath as NSString).appendingPathComponent(name)
                    if let attrs = try? fm.attributesOfItem(atPath: full),
                       let size = attrs[.size] as? NSNumber {
                        freedBytes += size.int64Value
                    }
                    try? fm.removeItem(atPath: full)
                }
            }
        }
        if let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let thumbDir = caches.appendingPathComponent("MediaThumbs")
            if let files = try? fm.contentsOfDirectory(at: thumbDir, includingPropertiesForKeys: nil) {
                for url in files {
                    if let attrs = try? fm.attributesOfItem(atPath: url.path),
                       let size = attrs[.size] as? NSNumber {
                        freedBytes += size.int64Value
                    }
                    try? fm.removeItem(at: url)
                }
            }
        }
        let mb = Double(freedBytes) / (1024.0 * 1024.0)
        return String(format: "%.1f MB", max(0.0, mb))
    }

    func currentServerAdjustedTimestampMs() -> Int64 {
        let localNow = Int64(Date().timeIntervalSince1970 * 1000.0)
        cacheLock.lock()
        let offset = hasServerClockOffset ? serverClockOffsetMs : 0
        cacheLock.unlock()
        return localNow + offset
    }

    private func sortRoomsList(_ rooms: [MatrixRoom]) -> [MatrixRoom] {
        let pinned = SessionStore.shared.loadPinnedRoomIds()
        return rooms
            .filter { !$0.isSpace }
            .sorted { lhs, rhs in
                let lp = pinned.contains(lhs.roomId)
                let rp = pinned.contains(rhs.roomId)
                if lp != rp {
                    return lp
                }
                return lhs.lastTimestampMs > rhs.lastTimestampMs
            }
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
        avatarCache.removeAllObjects()
        mediaDataCache.removeAllObjects()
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
        lightweight: Bool = false,
        completion: @escaping (Result<SyncBatchResult, MatrixClientError>) -> Void
    ) {
        let isInitialSync: Bool
        var query: [String: String] = [:]
        if let since = SessionStore.shared.loadNextBatch(), !since.isEmpty {
            isInitialSync = false
            query["since"] = since
            query["timeout"] = "\(timeoutMs)"
            if lightweight {
                let bgFilter: [String: Any] = [
                    "presence": ["types": [String]()],
                    "account_data": ["types": [String]()],
                    "room": [
                        "ephemeral": ["types": [String]()],
                        "account_data": ["types": [String]()],
                        "timeline": ["limit": 8],
                        "state": ["lazy_load_members": true]
                    ]
                ]
                if let filterStr = SafeJSON.encode(bgFilter) {
                    query["filter"] = filterStr
                }
            }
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
                var newlyArrivedIncoming = [MatrixMessage]()
                var roomNamesMap = [String: String]()
                var newestIncrementalServerTs: Int64 = 0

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
                        let added = strongSelf.applyTimelineEvents(timelineEvents, to: &room, myUserId: myUserId)
                        if !isInitialSync {
                            for msg in added {
                                if msg.timestampMs > newestIncrementalServerTs {
                                    newestIncrementalServerTs = msg.timestampMs
                                }
                                if !msg.isOutgoing {
                                    newlyArrivedIncoming.append(msg)
                                }
                            }
                        } else if let lastEvt = added.last, lastEvt.timestampMs > newestIncrementalServerTs {
                            newestIncrementalServerTs = lastEvt.timestampMs
                        }
                    }

                    strongSelf.finalizeRoomMetadata(&room, myUserId: myUserId)
                    strongSelf.roomCache[roomId] = room
                    roomNamesMap[roomId] = room.displayName
                }

                if newestIncrementalServerTs > 0 {
                    let localNow = Int64(Date().timeIntervalSince1970 * 1000.0)
                    let diff = newestIncrementalServerTs - localNow
                    // Calibrate optimistic clock offset when device clock differs from server UTC (e.g. manual iOS 9 clock offset)
                    if abs(diff) <= 18_000_000 {
                        strongSelf.serverClockOffsetMs = diff
                        strongSelf.hasServerClockOffset = true
                    }
                }

                let sortedRooms = strongSelf.sortRoomsList(Array(strongSelf.roomCache.values))
                strongSelf.persistRoomSummariesLocked(sortedRooms)
                strongSelf.cacheLock.unlock()

                if !newlyArrivedIncoming.isEmpty {
                    strongSelf.onIncomingMessages?(newlyArrivedIncoming, roomNamesMap)
                }

                completion(.success(SyncBatchResult(
                    nextBatch: nextBatch,
                    roomsUpdated: sortedRooms,
                    toDeviceCount: toDeviceCount,
                    newIncomingMessages: newlyArrivedIncoming
                )))
            }
        }
    }

    func cachedRooms() -> [MatrixRoom] {
        cacheLock.lock()
        let sorted = sortRoomsList(Array(roomCache.values))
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
                let sorted = strongSelf.sortRoomsList(Array(strongSelf.roomCache.values))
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
                    let sorted = strongSelf.sortRoomsList(Array(strongSelf.roomCache.values))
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
                _ = strongSelf.applyTimelineEvents(chronological, to: &room, myUserId: myUserId)
                strongSelf.finalizeRoomMetadata(&room, myUserId: myUserId)
                strongSelf.roomCache[roomId] = room
                let sorted = strongSelf.sortRoomsList(Array(strongSelf.roomCache.values))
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
            let alreadyHasReal = (realEventId != localTempId) && room.messages.contains(where: { $0.eventId == realEventId })
            var localCopy: MatrixMessage? = nil
            for msg in room.messages {
                if msg.eventId == localTempId {
                    localCopy = msg
                    break
                }
            }
            var updated = [MatrixMessage]()
            for var msg in room.messages {
                if msg.eventId == localTempId {
                    if alreadyHasReal {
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
                        rawEvent: msg.rawEvent,
                        mediaKind: msg.mediaKind,
                        mediaUrl: msg.mediaUrl,
                        mediaMimeType: msg.mediaMimeType,
                        mediaFileInfo: msg.mediaFileInfo,
                        mediaDurationMs: msg.mediaDurationMs,
                        mediaFileName: msg.mediaFileName,
                        mediaThumbnailUrl: msg.mediaThumbnailUrl,
                        mediaThumbnailFileInfo: msg.mediaThumbnailFileInfo
                    )
                } else if alreadyHasReal && msg.eventId == realEventId && !msg.isDecrypted, let localSrc = localCopy {
                    msg.body = localSrc.body
                    msg.isDecrypted = true
                    msg.mediaKind = localSrc.mediaKind
                    msg.mediaUrl = localSrc.mediaUrl
                    msg.mediaMimeType = localSrc.mediaMimeType
                    msg.mediaFileInfo = localSrc.mediaFileInfo
                    msg.mediaDurationMs = localSrc.mediaDurationMs
                    msg.mediaFileName = localSrc.mediaFileName
                    msg.mediaThumbnailUrl = localSrc.mediaThumbnailUrl
                    msg.mediaThumbnailFileInfo = localSrc.mediaThumbnailFileInfo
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
                       let parsed = buildMatrixMessage(
                           eventId: msg.eventId,
                           roomId: roomId,
                           sender: msg.sender,
                           senderName: msg.senderDisplayName,
                           ts: msg.timestampMs,
                           isEncrypted: true,
                           isOutgoing: msg.isOutgoing,
                           rawEvent: rawEvent,
                           content: content
                       ) {
                        msg = parsed
                    }
                }
            }
            updatedMessages.append(msg)
        }
        room.messages = updatedMessages
        if let lastMsg = updatedMessages.last {
            room.lastMessagePreview = previewText(for: lastMsg)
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

    private func parseMxcComponents(_ mxcUrl: String) -> (server: String, mediaId: String)? {
        guard mxcUrl.hasPrefix("mxc://") else {
            return nil
        }
        let withoutScheme = String(mxcUrl.dropFirst("mxc://".count))
        guard let slashIdx = withoutScheme.firstIndex(of: "/") else {
            return nil
        }
        let server = String(withoutScheme[..<slashIdx])
        let mediaId = String(withoutScheme[withoutScheme.index(after: slashIdx)...])
        if server.isEmpty || mediaId.isEmpty {
            return nil
        }
        return (server, mediaId)
    }

    func downloadAndDecryptMedia(
        mxcUrl: String,
        encryptedFileInfo: [String: Any]?,
        completion: @escaping (Data?) -> Void
    ) {
        if let cached = mediaDataCache.object(forKey: mxcUrl as NSString) {
            completion(cached as Data)
            return
        }
        guard let activeSession = self.session,
              let parsed = parseMxcComponents(mxcUrl) else {
            completion(nil)
            return
        }
        let baseHS = SafeURL.normalizeHomeserver(activeSession.homeserver)
        let encServer = SafeURL.encodePathComponent(parsed.server)
        let encMedia = SafeURL.encodePathComponent(parsed.mediaId)
        let token = activeSession.accessToken

        let primaryUrl = "\(baseHS)/_matrix/client/v1/media/download/\(encServer)/\(encMedia)"
        let fallbackUrl = "\(baseHS)/_matrix/media/v3/download/\(encServer)/\(encMedia)"

        workQueue.async { [weak self] in
            autoreleasepool {
                let fetchBytes: (String) -> Data? = { urlStr -> Data? in
                    var response = CurlHttpResponse(http_status: 0, curl_code: 0, body: nil, body_len: 0, error_msg: nil)
                    let ok: Int32 = "GET".withCString { methodPtr -> Int32 in
                        urlStr.withCString { urlPtr -> Int32 in
                            token.withCString { tokPtr -> Int32 in
                                return curl_http_request(methodPtr, urlPtr, tokPtr, nil, 60, &response)
                            }
                        }
                    }
                    var outData: Data? = nil
                    if ok == 1 && response.curl_code == 0 && response.http_status >= 200 && response.http_status < 300,
                       let rawPtr = response.body, response.body_len > 0 {
                        outData = Data(bytes: rawPtr, count: response.body_len)
                    }
                    curl_http_response_free(&response)
                    return outData
                }

                guard let rawBytes = fetchBytes(primaryUrl) ?? fetchBytes(fallbackUrl) else {
                    DispatchQueue.main.async { completion(nil) }
                    return
                }

                let finalData: Data?
                if let encInfo = encryptedFileInfo {
                    finalData = E2EEManager.shared.decryptAttachmentData(rawBytes, fileInfo: encInfo)
                } else {
                    finalData = rawBytes
                }

                if let validData = finalData, validData.count <= 3 * 1024 * 1024 {
                    self?.mediaDataCache.setObject(validData as NSData, forKey: mxcUrl as NSString, cost: validData.count)
                }
                DispatchQueue.main.async {
                    completion(finalData)
                }
            }
        }
    }

    func uploadMediaData(
        _ data: Data,
        mimeType: String,
        fileName: String,
        isEncrypted: Bool,
        completion: @escaping (Result<(mxcUrl: String, encryptedFile: [String: Any]?), MatrixClientError>) -> Void
    ) {
        guard let activeSession = self.session else {
            completion(.failure(.notAuthenticated))
            return
        }
        let baseHS = SafeURL.normalizeHomeserver(activeSession.homeserver)
        let token = activeSession.accessToken

        workQueue.async {
            autoreleasepool {
                var uploadData = data
                var uploadContentType = mimeType
                var fileDict: [String: Any]? = nil

                if isEncrypted {
                    guard let encrypted = E2EEManager.shared.encryptAttachmentData(data) else {
                        DispatchQueue.main.async {
                            completion(.failure(.crypto(message: "Failed to encrypt media attachment.")))
                        }
                        return
                    }
                    uploadData = encrypted.ciphertext
                    uploadContentType = "application/octet-stream"
                    fileDict = encrypted.fileDict
                }

                let encName = SafeURL.encodePathComponent(isEncrypted ? "attachment.bin" : fileName)
                let uploadUrl = "\(baseHS)/_matrix/media/v3/upload?filename=\(encName)"

                var response = CurlHttpResponse(http_status: 0, curl_code: 0, body: nil, body_len: 0, error_msg: nil)
                let ok: Int32 = uploadUrl.withCString { urlPtr in
                    token.withCString { tokPtr in
                        uploadContentType.withCString { ctPtr in
                            uploadData.withUnsafeBytes { rawBuf -> Int32 in
                                guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else {
                                    return 0
                                }
                                return curl_http_upload_bytes(urlPtr, tokPtr, ctPtr, base, uploadData.count, 90, &response)
                            }
                        }
                    }
                }

                let status = response.http_status
                let curlCode = response.curl_code
                let bodyStr = response.body.map { String(cString: $0) } ?? ""
                let errStr = response.error_msg.map { String(cString: $0) } ?? "Media upload failed"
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
                guard let parsed = SafeJSON.parseObject(bodyStr),
                      let mxcUrl = parsed["content_uri"] as? String,
                      !mxcUrl.isEmpty else {
                    DispatchQueue.main.async {
                        completion(.failure(.invalidJSON))
                    }
                    return
                }

                if var validFileDict = fileDict {
                    validFileDict["url"] = mxcUrl
                    fileDict = validFileDict
                }
                let finalFileDict = fileDict
                DispatchQueue.main.async {
                    completion(.success((mxcUrl: mxcUrl, encryptedFile: finalFileDict)))
                }
            }
        }
    }

    private func previewText(for message: MatrixMessage) -> String {
        switch message.mediaKind {
        case .image: return "📷 Photo"
        case .video: return "🎬 Video"
        case .audio: return "🎤 Voice message"
        case .file: return "📎 \(message.mediaFileName ?? "File")"
        case .text: return message.body
        }
    }

    private func buildMatrixMessage(
        eventId: String,
        roomId: String,
        sender: String,
        senderName: String,
        ts: Int64,
        isEncrypted: Bool,
        isOutgoing: Bool,
        rawEvent: [String: Any],
        content: [String: Any]
    ) -> MatrixMessage? {
        let msgtype = (content["msgtype"] as? String) ?? "m.text"
        let rawBody = (content["body"] as? String) ?? ""
        let fileObj = content["file"] as? [String: Any]
        let mediaUrl = (fileObj?["url"] as? String) ?? (content["url"] as? String)
        let info = content["info"] as? [String: Any]
        let mimeType = (info?["mimetype"] as? String) ?? (fileObj?["mimetype"] as? String)
        let durationMs = (info?["duration"] as? NSNumber)?.intValue ?? 0
        let thumbFileObj = info?["thumbnail_file"] as? [String: Any]
        let thumbUrl = (thumbFileObj?["url"] as? String) ?? (info?["thumbnail_url"] as? String)

        let mediaKind: MessageMediaKind
        let displayBody: String
        switch msgtype {
        case "m.image":
            mediaKind = .image
            displayBody = rawBody.isEmpty ? "📷 Photo" : rawBody
        case "m.video":
            mediaKind = .video
            displayBody = rawBody.isEmpty ? "🎬 Video" : rawBody
        case "m.audio":
            mediaKind = .audio
            displayBody = rawBody.isEmpty ? "🎤 Voice message" : rawBody
        case "m.file":
            mediaKind = .file
            displayBody = rawBody.isEmpty ? "📎 Attachment" : rawBody
        default:
            if rawBody.isEmpty {
                return nil
            }
            mediaKind = .text
            displayBody = rawBody
        }

        // Drop rawEvent once decrypted to save megabytes of RAM on 512MB iPads
        return MatrixMessage(
            eventId: eventId,
            roomId: roomId,
            sender: sender,
            senderDisplayName: senderName,
            timestampMs: ts,
            body: displayBody,
            isEncrypted: isEncrypted,
            isDecrypted: true,
            decryptionError: nil,
            isOutgoing: isOutgoing,
            sendState: .sent,
            rawEvent: nil,
            mediaKind: mediaKind,
            mediaUrl: mediaUrl,
            mediaMimeType: mimeType,
            mediaFileInfo: fileObj,
            mediaDurationMs: durationMs,
            mediaFileName: rawBody.isEmpty ? nil : rawBody,
            mediaThumbnailUrl: thumbUrl,
            mediaThumbnailFileInfo: thumbFileObj
        )
    }

    @discardableResult
    private func applyTimelineEvents(_ events: [[String: Any]], to room: inout MatrixRoom, myUserId: String) -> [MatrixMessage] {
        var addedMessages = [MatrixMessage]()
        var indexById = [String: Int]()
        for (i, m) in room.messages.enumerated() {
            indexById[m.eventId] = i
        }

        for ev in events {
            let type = (ev["type"] as? String) ?? ""
            let eventId = (ev["event_id"] as? String) ?? ""
            if eventId.isEmpty {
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

            if let existingIdx = indexById[eventId] {
                if ts > 0 && room.messages[existingIdx].timestampMs != ts {
                    room.messages[existingIdx].timestampMs = ts
                }
                if type == "m.room.encrypted" && !room.messages[existingIdx].isDecrypted {
                    if let decrypted = E2EEManager.shared.decryptMegolmEvent(roomId: room.roomId, event: ev),
                       let content = decrypted["content"] as? [String: Any],
                       let parsed = buildMatrixMessage(
                           eventId: eventId,
                           roomId: room.roomId,
                           sender: sender,
                           senderName: senderName,
                           ts: ts,
                           isEncrypted: true,
                           isOutgoing: isOutgoing,
                           rawEvent: ev,
                           content: content
                       ) {
                        room.messages[existingIdx] = parsed
                    }
                }
                continue
            }

            if type == "m.room.message" {
                guard let content = ev["content"] as? [String: Any],
                      let msg = buildMatrixMessage(
                          eventId: eventId,
                          roomId: room.roomId,
                          sender: sender,
                          senderName: senderName,
                          ts: ts,
                          isEncrypted: false,
                          isOutgoing: isOutgoing,
                          rawEvent: ev,
                          content: content
                      ) else {
                    continue
                }
                indexById[eventId] = room.messages.count
                room.messages.append(msg)
                addedMessages.append(msg)
            } else if type == "m.room.encrypted" {
                room.isEncrypted = true
                if let decrypted = E2EEManager.shared.decryptMegolmEvent(roomId: room.roomId, event: ev) {
                    let decryptedType = (decrypted["type"] as? String) ?? ""
                    if decryptedType == "m.room.message",
                       let content = decrypted["content"] as? [String: Any],
                       let msg = buildMatrixMessage(
                           eventId: eventId,
                           roomId: room.roomId,
                           sender: sender,
                           senderName: senderName,
                           ts: ts,
                           isEncrypted: true,
                           isOutgoing: isOutgoing,
                           rawEvent: ev,
                           content: content
                       ) {
                        indexById[eventId] = room.messages.count
                        room.messages.append(msg)
                        addedMessages.append(msg)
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
                    rawEvent: ev,
                    mediaKind: .text,
                    mediaUrl: nil,
                    mediaMimeType: nil,
                    mediaFileInfo: nil,
                    mediaDurationMs: 0,
                    mediaFileName: nil,
                    mediaThumbnailUrl: nil,
                    mediaThumbnailFileInfo: nil
                )
                indexById[eventId] = room.messages.count
                room.messages.append(msg)
                addedMessages.append(msg)
            } else if type == "com.beeper.message_send_status" {
                if let content = ev["content"] as? [String: Any] {
                    applyMessageSendStatus(content: content, to: &room)
                }
            }
        }

        let indexed = room.messages.enumerated().map { ($0.offset, $0.element) }
        room.messages = indexed.sorted { lhs, rhs in
            if lhs.1.timestampMs != rhs.1.timestampMs {
                return lhs.1.timestampMs < rhs.1.timestampMs
            }
            return lhs.0 < rhs.0
        }.map { $0.1 }

        if let latest = room.messages.last, latest.timestampMs > 0 {
            room.lastTimestampMs = latest.timestampMs
            room.lastMessagePreview = latest.isDecrypted ? previewText(for: latest) : "Encrypted message"
        }
        return addedMessages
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
        let content: [String: Any] = [
            "msgtype": "m.text",
            "body": body
        ]
        sendEventContent(roomId: roomId, content: content, isEncrypted: isEncrypted, completion: completion)
    }

    func sendMediaMessage(
        roomId: String,
        msgtype: String,
        body: String,
        mxcUrl: String,
        encryptedFile: [String: Any]?,
        info: [String: Any],
        isEncrypted: Bool,
        extraContent: [String: Any]? = nil,
        completion: @escaping (Result<String, MatrixClientError>) -> Void
    ) {
        var content: [String: Any] = [
            "msgtype": msgtype,
            "body": body,
            "info": info
        ]
        if let encFile = encryptedFile {
            content["file"] = encFile
        } else {
            content["url"] = mxcUrl
        }
        if let extras = extraContent {
            for (k, v) in extras {
                content[k] = v
            }
        }
        sendEventContent(roomId: roomId, content: content, isEncrypted: isEncrypted, completion: completion)
    }

    private func sendEventContent(
        roomId: String,
        content: [String: Any],
        isEncrypted: Bool,
        completion: @escaping (Result<String, MatrixClientError>) -> Void
    ) {
        let txnId = SessionStore.shared.nextTransactionId(prefix: "msg")
        let encodedRoomId = SafeURL.encodePathComponent(roomId)

        if !isEncrypted {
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
        E2EEManager.shared.prepareAndEncryptContent(roomId: roomId, eventType: "m.room.message", content: content) { [weak self] cryptoResult in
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

    func extractMetaRecipientId(from room: MatrixRoom) -> String? {
        let myId = session?.userId ?? ""
        var candidates = room.heroIds.filter { $0 != myId && !isBridgeBotUserId($0) }
        if candidates.isEmpty {
            candidates = room.memberNames.keys.filter { $0 != myId && !isBridgeBotUserId($0) }.sorted()
        }
        guard candidates.count == 1, let target = candidates.first else {
            return nil
        }
        var localPart = target
        if localPart.hasPrefix("@") {
            localPart = String(localPart.dropFirst())
        }
        if let colonIdx = localPart.firstIndex(of: ":") {
            localPart = String(localPart[..<colonIdx])
        }
        let prefixes = ["meta_", "facebook_", "messenger_"]
        for prefix in prefixes {
            if localPart.hasPrefix(prefix) {
                let rawUid = String(localPart.dropFirst(prefix.count))
                if !rawUid.isEmpty && rawUid.allSatisfy({ $0 >= "0" && $0 <= "9" }) {
                    return rawUid
                }
            }
        }
        return nil
    }

    func triggerPCCallBridge(
        rawHost: String,
        recipientUid: String?,
        roomName: String,
        isVideo: Bool,
        isPingOnly: Bool = false,
        completion: @escaping (Result<Void, MatrixClientError>) -> Void
    ) {
        guard let baseURL = SessionStore.shared.normalizePCCallBridgeBaseURL(rawHost) else {
            completion(.failure(.apiError(code: "NO_HOST", message: "No PC IP configured")))
            return
        }
        let path = isPingOnly ? "/ping" : "/call"
        var query: [String: String] = ["mode": isVideo ? "video" : "audio"]
        if let uid = recipientUid, !uid.isEmpty {
            query["uid"] = uid
        }
        if !roomName.isEmpty {
            query["name"] = roomName
        }
        performRequest(
            homeserver: baseURL,
            method: "GET",
            path: path,
            query: query,
            bodyJSON: nil,
            accessTokenOverride: "",
            timeoutSeconds: 5,
            useSyncQueue: false
        ) { result in
            switch result {
            case .failure(let err):
                completion(.failure(err))
            case .success:
                completion(.success(()))
            }
        }
    }

    // MARK: - Cloud Browser Helpers (OpenSSL 3 / libcurl)
    private static let cloudReadmeB64 = "LS0tCnRpdGxlOiBNZXNzZW5nZXIgQ2xvdWQgQnJvd3NlciBDYWxsIEJyaWRnZQplbW9qaTog8J+Tngpjb2xvckZyb206IGJsdWUKY29sb3JUbzogcHVycGxlCnNkazogZG9ja2VyCmFwcF9wb3J0OiA3ODYwCnBpbm5lZDogZmFsc2UKLS0tCgojIE1lc3NlbmdlciBDbG91ZCBCcm93c2VyICYgVHdvLVdheSBBdWRpbyBCcmlkZ2UgKEZyZWUgZm9yIGlPUyA5LjMuNSkKClJ1biByZWFsIEZhY2Vib29rIE1lc3NlbmdlciBXZWJSVEMgY2FsbHMgKGBodHRwczovL3d3dy5tZXNzZW5nZXIuY29tYCkgaW5zaWRlIGEgZnJlZSBjbG91ZCBDaHJvbWl1bSBjb250YWluZXIgKEh1Z2dpbmcgRmFjZSBTcGFjZXM6IDIgdkNQVSwgMTYgR0IgUkFNLCB6ZXJvIGNyZWRpdCBjYXJkIHJlcXVpcmVkKSB3aXRoIHR3by13YXkgbGl2ZSBtaWNyb3Bob25lICYgc3BlYWtlciBzdHJlYW1pbmcgb3ZlciBUTFMvSFRUUFMgKHBvcnQgNDQzLzc4NjApIGRpcmVjdGx5IGludG8gdGhlIGlQYWQgaU9TIDkuMy41IE1lc3NlbmdlciBhcHAuCgojIyBGcmVlIDMtU3RlcCBTZXR1cCAoWmVybyBQQyBOZWVkZWQpCjEuIFNpZ24gdXAgZnJlZSBhdCAqKmh1Z2dpbmdmYWNlLmNvKiogKG5vIGNyZWRpdCBjYXJkIG5lZWRlZCkgLT4gKipDcmVhdGUgTmV3IFNwYWNlKiogLT4gY2hvb3NlICoqRG9ja2VyIChCbGFuaykqKi4KMi4gVXBsb2FkIHRoZSAzIGZpbGVzIGZyb20gYENsb3VkQnJvd3Nlci9gIChgUkVBRE1FLm1kYCwgYERvY2tlcmZpbGVgLCBgc2VydmVyLm1qc2ApLiAoT3B0aW9uYWw6IGFkZCBTcGFjZSBTZWNyZXQgYEJSSURHRV9UT0tFTmAgZm9yIHBhc3N3b3JkIHByb3RlY3Rpb24uKQozLiBDb3B5IHlvdXIgU3BhY2UgVVJMIChgaHR0cHM6Ly95b3VybmFtZS1zcGFjZW5hbWUuaGYuc3BhY2VgKSBpbnRvICoqU2V0dGluZ3MgLT4gQ2xvdWQgQnJvd3NlciAoTWVzc2VuZ2VyIENhbGxzKSoqIGluc2lkZSB0aGUgaVBhZCBhcHAsIGxvZyBpbnRvIGBtZXNzZW5nZXIuY29tYCBvbmNlIG9uIHRoZSBzY3JlZW4sIGFuZCBjYWxsIGFueSBNZXNzZW5nZXIgZnJpZW5kIQo="
    private static let cloudDockerfileB64 = "RlJPTSBkZWJpYW46Ym9va3dvcm0tc2xpbQoKRU5WIERFQklBTl9GUk9OVEVORD1ub25pbnRlcmFjdGl2ZSBcCiAgICBESVNQTEFZPTo5OSBcCiAgICBIT01FPS9ob21lL2FwcHVzZXIgXAogICAgUFVMU0VfUlVOVElNRV9QQVRIPS90bXAvcHVsc2UgXAogICAgWERHX1JVTlRJTUVfRElSPS90bXAvcHVsc2UKClJVTiBhcHQtZ2V0IHVwZGF0ZSAmJiBhcHQtZ2V0IGluc3RhbGwgLXkgLS1uby1pbnN0YWxsLXJlY29tbWVuZHMgXAogICAgY2EtY2VydGlmaWNhdGVzIFwKICAgIGN1cmwgXAogICAgZ251cGcgXAogICAgY2hyb21pdW0gXAogICAgeHZmYiBcCiAgICBvcGVuYm94IFwKICAgIHhkb3Rvb2wgXAogICAgcHVsc2VhdWRpbyBcCiAgICBwdWxzZWF1ZGlvLXV0aWxzIFwKICAgIGZmbXBlZyBcCiAgICBmb250cy1saWJlcmF0aW9uIFwKICAgIGZvbnRzLW5vdG8tY29sb3ItZW1vamkgXAogICAgZm9udHMtZGVqYXZ1LWNvcmUgXAogICAgcHJvY3BzIFwKICAgICYmIHJtIC1yZiAvdmFyL2xpYi9hcHQvbGlzdHMvKgoKIyBJbnN0YWxsIE5vZGUuanMgMjAgTFRTClJVTiBjdXJsIC1mc1NMIGh0dHBzOi8vZGViLm5vZGVzb3VyY2UuY29tL3NldHVwXzIwLnggfCBiYXNoIC0gXAogICAgJiYgYXB0LWdldCBpbnN0YWxsIC15IC0tbm8taW5zdGFsbC1yZWNvbW1lbmRzIG5vZGVqcyBcCiAgICAmJiBybSAtcmYgL3Zhci9saWIvYXB0L2xpc3RzLyoKClJVTiB1c2VyYWRkIC1tIC11IDEwMDAgYXBwdXNlciBcCiAgICAmJiBta2RpciAtcCAvYXBwIC90bXAvcHVsc2UgL2hvbWUvYXBwdXNlci9jaHJvbWUtcHJvZmlsZSBcCiAgICAmJiBjaG93biAtUiAxMDAwOjEwMDAgL2FwcCAvdG1wL3B1bHNlIC9ob21lL2FwcHVzZXIKClVTRVIgMTAwMApXT1JLRElSIC9hcHAKCkNPUFkgLS1jaG93bj0xMDAwOjEwMDAgc2VydmVyLm1qcyAvYXBwL3NlcnZlci5tanMKCkVYUE9TRSA3ODYwCgpDTUQgWyJub2RlIiwgIi9hcHAvc2VydmVyLm1qcyJdCg=="
    private static let cloudServerB64 = [
        "aW1wb3J0IGh0dHAgZnJvbSAnbm9kZTpodHRwJzsKaW1wb3J0IG5ldCBmcm9tICdub2RlOm5ldCc7CmltcG9ydCBjcnlwdG8gZnJv",
        "bSAnbm9kZTpjcnlwdG8nOwppbXBvcnQgZnMgZnJvbSAnbm9kZTpmcyc7CmltcG9ydCB7IHNwYXduLCBleGVjRmlsZSB9IGZyb20g",
        "J25vZGU6Y2hpbGRfcHJvY2Vzcyc7Cgpjb25zdCBQT1JUID0gcGFyc2VJbnQocHJvY2Vzcy5lbnYuUE9SVCB8fCAnNzg2MCcsIDEw",
        "KTsKY29uc3QgQlJJREdFX1RPS0VOID0gKHByb2Nlc3MuZW52LkJSSURHRV9UT0tFTiB8fCAnJykudHJpbSgpOwpjb25zdCBTQ1JF",
        "RU5fVyA9IDEwMjQ7CmNvbnN0IFNDUkVFTl9IID0gNzAwOwpjb25zdCBGSUZPX1BBVEggPSAnL3RtcC92aXJ0bWljLmZpZm8nOwpj",
        "b25zdCBDRFBfUE9SVCA9IDkyMjI7CgpsZXQgY2hyb21lUHJvYyA9IG51bGw7CmxldCBwYXJlY1Byb2MgPSBudWxsOwpsZXQgbWlj",
        "RmQgPSBudWxsOwpsZXQgc2lsZW5jZVRpbWVyID0gbnVsbDsKbGV0IGxhc3RNaWNXcml0ZUF0ID0gMDsKbGV0IGxhc3RKcGVnID0g",
        "bnVsbDsKbGV0IGxhc3RKcGVnQXQgPSAwOwpsZXQgY2FwdHVyZUluRmxpZ2h0ID0gZmFsc2U7CmxldCBhdXRvRGlhbEdlbiA9IDA7",
        "CmxldCBhdXRvRGlhbFN0YXRlID0gJ2lkbGUnOyAvLyBpZGxlIHwgZGlhbGluZyB8IGNsaWNrZWQgfCBuZWVkc19sb2dpbiB8IHRp",
        "bWVvdXQKY29uc3QgYXVkaW9DbGllbnRzID0gbmV3IFNldCgpOwoKZnVuY3Rpb24gcnVuQ21kKGJpbiwgYXJncywgZW52RXh0cmEg",
        "PSB7fSkgewogIHJldHVybiBuZXcgUHJvbWlzZSgocmVzb2x2ZSkgPT4gewogICAgZXhlY0ZpbGUoYmluLCBhcmdzLCB7IGVudjog",
        "eyAuLi5wcm9jZXNzLmVudiwgRElTUExBWTogJzo5OScsIC4uLmVudkV4dHJhIH0sIHRpbWVvdXQ6IDEwMDAwIH0sIChlcnIsIHN0",
        "ZG91dCwgc3RkZXJyKSA9PiB7CiAgICAgIHJlc29sdmUoeyBvazogIWVyciwgc3Rkb3V0OiBTdHJpbmcoc3Rkb3V0IHx8ICcnKSwg",
        "c3RkZXJyOiBTdHJpbmcoc3RkZXJyIHx8ICcnKSB9KTsKICAgIH0pOwogIH0pOwp9CgpmdW5jdGlvbiBzbGVlcChtcykgewogIHJl",
        "dHVybiBuZXcgUHJvbWlzZSgocikgPT4gc2V0VGltZW91dChyLCBtcykpOwp9Cgphc3luYyBmdW5jdGlvbiBzZXR1cFZpcnR1YWxE",
        "aXNwbGF5QW5kQXVkaW8oKSB7CiAgZnMubWtkaXJTeW5jKCcvdG1wL3B1bHNlJywgeyByZWN1cnNpdmU6IHRydWUgfSk7CiAgZnMu",
        "bWtkaXJTeW5jKCcvaG9tZS9hcHB1c2VyL2Nocm9tZS1wcm9maWxlJywgeyByZWN1cnNpdmU6IHRydWUgfSk7CgogIGNvbnN0IHh2",
        "ZmIgPSBzcGF3bignWHZmYicsIFsnOjk5JywgJy1zY3JlZW4nLCAnMCcsIGAke1NDUkVFTl9XfXgke1NDUkVFTl9IfXgyNGAsICct",
        "YWMnLCAnK2V4dGVuc2lvbicsICdHTFgnXSwgewogICAgc3RkaW86ICdpZ25vcmUnLAogICAgZGV0YWNoZWQ6IGZhbHNlLAogIH0p",
        "OwogIHh2ZmIub24oJ2Vycm9yJywgKGUpID0+IGNvbnNvbGUuZXJyb3IoJ1h2ZmIgZXJyb3I6JywgZSkpOwogIGF3YWl0IHNsZWVw",
        "KDEwMDApOwoKICBzcGF3bignb3BlbmJveCcsIFtdLCB7CiAgICBlbnY6IHsgLi4ucHJvY2Vzcy5lbnYsIERJU1BMQVk6ICc6OTkn",
        "IH0sCiAgICBzdGRpbzogJ2lnbm9yZScsCiAgfSk7CgogIHRyeSB7IGZzLnVubGlua1N5bmMoRklGT19QQVRIKTsgfSBjYXRjaCB7",
        "fQogIGF3YWl0IHJ1bkNtZCgnbWtmaWZvJywgW0ZJRk9fUEFUSF0pOwoKICBjb25zdCBwYSA9IHNwYXduKCdwdWxzZWF1ZGlvJywg",
        "WwogICAgJy0tZGFlbW9uaXplPW5vJywKICAgICctLWV4aXQtaWRsZS10aW1lPS0xJywKICAgICctLWRpc2FsbG93LWV4aXQnLAog",
        "ICAgJy1uJywKICAgICctLWxvYWQ9bW9kdWxlLW5hdGl2ZS1wcm90b2NvbC11bml4JywKICAgICctLWxvYWQ9bW9kdWxlLW51bGwt",
        "c2luayBzaW5rX25hbWU9bWVzc2VuZ2VyX3NwayBzaW5rX3Byb3BlcnRpZXM9ZGV2aWNlLmRlc2NyaXB0aW9uPU1lc3NlbmdlclNw",
        "ZWFrZXInLAogICAgYC0tbG9hZD1tb2R1bGUtcGlwZS1zb3VyY2Ugc291cmNlX25hbWU9bWVzc2VuZ2VyX21pYyBmaWxlPSR7RklG",
        "T19QQVRIfSBmb3JtYXQ9czE2bGUgcmF0ZT04MDAwIGNoYW5uZWxzPTFgLAogIF0sIHsKICAgIGVudjogeyAuLi5wcm9jZXNzLmVu",
        "diwgUFVMU0VfUlVOVElNRV9QQVRIOiAnL3RtcC9wdWxzZScsIFhER19SVU5USU1FX0RJUjogJy90bXAvcHVsc2UnIH0sCiAgICBz",
        "dGRpbzogWydpZ25vcmUnLCAncGlwZScsICdwaXBlJ10sCiAgfSk7CiAgcGEuc3RkZXJyLm9uKCdkYXRhJywgKGQpID0+IHsKICAg",
        "IGNvbnN0IHMgPSBkLnRvU3RyaW5nKCkudHJpbSgpOwogICAgaWYgKHMpIGNvbnNvbGUubG9nKCdbcHVsc2VdJywgcyk7CiAgfSk7",
        "CgogIGF3YWl0IHNsZWVwKDE1MDApOwogIGF3YWl0IHJ1bkNtZCgncGFjdGwnLCBbJ3NldC1kZWZhdWx0LXNpbmsnLCAnbWVzc2Vu",
        "Z2VyX3NwayddKTsKICBhd2FpdCBydW5DbWQoJ3BhY3RsJywgWydzZXQtZGVmYXVsdC1zb3VyY2UnLCAnbWVzc2VuZ2VyX21pYydd",
        "KTsKCiAgbWljRmQgPSBmcy5vcGVuU3luYyhGSUZPX1BBVEgsIGZzLmNvbnN0YW50cy5PX1JEV1IgfCBmcy5jb25zdGFudHMuT19O",
        "T05CTE9DSyk7CiAgY29uc3QgemVyb0ZyYW1lID0gQnVmZmVyLmFsbG9jKDMyMCwgMCk7CiAgc2lsZW5jZVRpbWVyID0gc2V0SW50",
        "ZXJ2YWwoKCkgPT4gewogICAgaWYgKCFtaWNGZCkgcmV0dXJuOwogICAgaWYgKERhdGUubm93KCkgLSBsYXN0TWljV3JpdGVBdCA+",
        "IDgwKSB7CiAgICAgIHRyeSB7IGZzLndyaXRlU3luYyhtaWNGZCwgemVyb0ZyYW1lKTsgfSBjYXRjaCB7fQogICAgfQogIH0sIDIw",
        "KTsKCiAgc3RhcnRQYXJlY0xvb3AoKTsKICBzdGFydENocm9taXVtKCdodHRwczovL3d3dy5tZXNzZW5nZXIuY29tJyk7Cn0KCmZ1",
        "bmN0aW9uIHN0YXJ0UGFyZWNMb29wKCkgewogIGlmIChwYXJlY1Byb2MpIHsKICAgIHRyeSB7IHBhcmVjUHJvYy5raWxsKCk7IH0g",
        "Y2F0Y2gge30KICB9CiAgcGFyZWNQcm9jID0gc3Bhd24oJ3BhcmVjJywgWwogICAgJy0tcmF3JywKICAgICctLWZvcm1hdD1zMTZs",
        "ZScsCiAgICAnLS1yYXRlPTgwMDAnLAogICAgJy0tY2hhbm5lbHM9MScsCiAgICAnLWQnLAogICAgJ21lc3Nlbmdlcl9zcGsubW9u",
        "aXRvcicsCiAgICAnLS1sYXRlbmN5LW1zZWM9NDAnLAogIF0sIHsKICAgIGVudjogeyAuLi5wcm9jZXNzLmVudiwgUFVMU0VfUlVO",
        "VElNRV9QQVRIOiAnL3RtcC9wdWxzZScsIFhER19SVU5USU1FX0RJUjogJy90bXAvcHVsc2UnIH0sCiAgICBzdGRpbzogWydpZ25v",
        "cmUnLCAncGlwZScsICdwaXBlJ10sCiAgfSk7CgogIGxldCByeEJ1ZiA9IEJ1ZmZlci5hbGxvYygwKTsKICBwYXJlY1Byb2Muc3Rk",
        "b3V0Lm9uKCdkYXRhJywgKGNodW5rKSA9PiB7CiAgICBpZiAoYXVkaW9DbGllbnRzLnNpemUgPT09IDApIHsKICAgICAgcnhCdWYg",
        "PSBCdWZmZXIuYWxsb2MoMCk7CiAgICAgIHJldHVybjsKICAgIH0KICAgIHJ4QnVmID0gQnVmZmVyLmNvbmNhdChbcnhCdWYsIGNo",
        "dW5rXSk7CiAgICB3aGlsZSAocnhCdWYubGVuZ3RoID49IDMyMCkgewogICAgICBjb25zdCBmcmFtZSA9IHJ4QnVmLnN1YmFycmF5",
        "KDAsIDMyMCk7CiAgICAgIHJ4QnVmID0gcnhCdWYuc3ViYXJyYXkoMzIwKTsKICAgICAgYnJvYWRjYXN0QXVkaW9GcmFtZShmcmFt",
        "ZSk7CiAgICB9CiAgfSk7CiAgcGFyZWNQcm9jLm9uKCdleGl0JywgKCkgPT4gewogICAgc2V0VGltZW91dChzdGFydFBhcmVjTG9v",
        "cCwgMTUwMCk7CiAgfSk7Cn0KCmZ1bmN0aW9uIHN0YXJ0Q2hyb21pdW0oaW5pdGlhbFVybCkgewogIGNvbnN0IGFyZ3MgPSBbCiAg",
        "ICAnLS1uby1zYW5kYm94JywKICAgICctLWRpc2FibGUtc2V0dWlkLXNhbmRib3gnLAogICAgJy0tZGlzYWJsZS1kZXYtc2htLXVz",
        "YWdlJywKICAgICctLWRpc2FibGUtZ3B1JywKICAgICctLW5vLWZpcnN0LXJ1bicsCiAgICAnLS1uby1kZWZhdWx0LWJyb3dzZXIt",
        "Y2hlY2snLAogICAgJy0tZGlzYWJsZS1pbmZvYmFycycsCiAgICAnLS11c2UtZmFrZS11aS1mb3ItbWVkaWEtc3RyZWFtJywKICAg",
        "ICctLWF1dG9wbGF5LXBvbGljeT1uby11c2VyLWdlc3R1cmUtcmVxdWlyZWQnLAogICAgYC0tcmVtb3RlLWRlYnVnZ2luZy1wb3J0",
        "PSR7Q0RQX1BPUlR9YCwKICAgIGAtLXdpbmRvdy1zaXplPSR7U0NSRUVOX1d9LCR7U0NSRUVOX0h9YCwKICAgICctLXdpbmRvdy1w",
        "b3NpdGlvbj0wLDAnLAogICAgJy0tdXNlci1kYXRhLWRpcj0vaG9tZS9hcHB1c2VyL2Nocm9tZS1wcm9maWxlJywKICAgICctLXVz",
        "ZXItYWdlbnQ9TW96aWxsYS81LjAgKFgxMTsgTGludXggeDg2XzY0KSBBcHBsZVdlYktpdC81MzcuMzYgKEtIVE1MLCBsaWtlIEdl",
        "Y2tvKSBDaHJvbWUvMTI2LjAuMC4wIFNhZmFyaS81MzcuMzYnLAogICAgaW5pdGlhbFVybCwKICBdOwogIGNocm9tZVByb2MgPSBz",
        "cGF3bignY2hyb21pdW0nLCBhcmdzLCB7CiAgICBlbnY6IHsKICAgICAgLi4ucHJvY2Vzcy5lbnYsCiAgICAgIERJU1BMQVk6ICc6",
        "OTknLAogICAgICBQVUxTRV9SVU5USU1FX1BBVEg6ICcvdG1wL3B1bHNlJywKICAgICAgWERHX1JVTlRJTUVfRElSOiAnL3RtcC9w",
        "dWxzZScsCiAgICAgIFBVTFNFX1NJTks6ICdtZXNzZW5nZXJfc3BrJywKICAgICAgUFVMU0VfU09VUkNFOiAnbWVzc2VuZ2VyX21p",
        "YycsCiAgICB9LAogICAgc3RkaW86ICdpZ25vcmUnLAogIH0pOwogIGNocm9tZVByb2Mub24oJ2V4aXQnLCAoKSA9PiB7CiAgICBz",
        "ZXRUaW1lb3V0KCgpID0+IHN0YXJ0Q2hyb21pdW0oJ2h0dHBzOi8vd3d3Lm1lc3Nlbmdlci5jb20nKSwgMjAwMCk7CiAgfSk7Cn0K",
        "Ci8qIC0tLS0gTGlnaHR3ZWlnaHQgQ2hyb21lIERldlRvb2xzIFByb3RvY29sIChDRFApIENsaWVudCBvdmVyIExvY2FsIFRDUCAt",
        "LS0tICovCmZ1bmN0aW9uIG1ha2VXc0NsaWVudFRleHRGcmFtZSh0ZXh0KSB7CiAgY29uc3QgcGF5bG9hZCA9IEJ1ZmZlci5mcm9t",
        "KHRleHQsICd1dGY4Jyk7CiAgY29uc3QgbWFzayA9IGNyeXB0by5yYW5kb21CeXRlcyg0KTsKICBjb25zdCBsZW4gPSBwYXlsb2Fk",
        "Lmxlbmd0aDsKICBsZXQgaGVhZGVyOwogIGlmIChsZW4gPCAxMjYpIHsKICAgIGhlYWRlciA9IEJ1ZmZlci5hbGxvY1Vuc2FmZSgy",
        "ICsgNCk7CiAgICBoZWFkZXJbMF0gPSAweDgxOwogICAgaGVhZGVyWzFdID0gMHg4MCB8IGxlbjsKICAgIG1hc2suY29weShoZWFk",
        "ZXIsIDIpOwogIH0gZWxzZSBpZiAobGVuIDwgNjU1MzYpIHsKICAgIGhlYWRlciA9IEJ1ZmZlci5hbGxvY1Vuc2FmZSg0ICsgNCk7",
        "CiAgICBoZWFkZXJbMF0gPSAweDgxOwogICAgaGVhZGVyWzFdID0gMHg4MCB8IDEyNjsKICAgIGhlYWRlci53cml0ZVVJbnQxNkJF",
        "KGxlbiwgMik7CiAgICBtYXNrLmNvcHkoaGVhZGVyLCA0KTsKICB9IGVsc2UgewogICAgaGVhZGVyID0gQnVmZmVyLmFsbG9jVW5z",
        "YWZlKDEwICsgNCk7CiAgICBoZWFkZXJbMF0gPSAweDgxOwogICAgaGVhZGVyWzFdID0gMHg4MCB8IDEyNzsKICAgIGhlYWRlci53",
        "cml0ZUJpZ1VJbnQ2NEJFKEJpZ0ludChsZW4pLCAyKTsKICAgIG1hc2suY29weShoZWFkZXIsIDEwKTsKICB9CiAgY29uc3QgbWFz",
        "a2VkID0gQnVmZmVyLmFsbG9jVW5zYWZlKGxlbik7CiAgZm9yIChsZXQgaSA9IDA7IGkgPCBsZW47IGkrKykgewogICAgbWFza2Vk",
        "W2ldID0gcGF5bG9hZFtpXSBeIG1hc2tbaSAmIDNdOwogIH0KICByZXR1cm4gQnVmZmVyLmNvbmNhdChbaGVhZGVyLCBtYXNrZWRd",
        "KTsKfQoKYXN5bmMgZnVuY3Rpb24gbGlzdENkcFRhYnMoKSB7CiAgdHJ5IHsKICAgIGNvbnN0IHJlcyA9IGF3YWl0IGZldGNoKGBo",
        "dHRwOi8vMTI3LjAuMC4xOiR7Q0RQX1BPUlR9L2pzb24vbGlzdGApOwogICAgY29uc3QgdGFicyA9IGF3YWl0IHJlcy5qc29uKCk7",
        "CiAgICByZXR1cm4gQXJyYXkuaXNBcnJheSh0YWJzKSA/IHRhYnMuZmlsdGVyKCh0KSA9PiB0LnR5cGUgPT09ICdwYWdlJyAmJiB0",
        "LndlYlNvY2tldERlYnVnZ2VyVXJsKSA6IFtdOwogIH0gY2F0Y2ggewogICAgcmV0dXJuIFtdOwogIH0KfQoKZnVuY3Rpb24gcGlj",
        "a0Jlc3RUYWIodGFicywgcHJlZmVyQ2FsbFRhYiA9IHRydWUpIHsKICBpZiAoIXRhYnMubGVuZ3RoKSByZXR1cm4gbnVsbDsKICBp",
        "ZiAocHJlZmVyQ2FsbFRhYikgewogICAgY29uc3QgY2FsbFRhYiA9IHRhYnMuZmluZCgodCkgPT4gKHQudXJsIHx8ICcnKS5pbmNs",
        "dWRlcygnZ3JvdXBjYWxsJykgfHwgKHQudXJsIHx8ICcnKS5pbmNsdWRlcygnY2FsbCcpKTsKICAgIGlmIChjYWxsVGFiKSByZXR1",
        "cm4gY2FsbFRhYjsKICB9CiAgY29uc3QgbXNnclRhYiA9IHRhYnMuZmluZCgodCkgPT4gKHQudXJsIHx8ICcnKS5pbmNsdWRlcygn",
        "bWVzc2VuZ2VyLmNvbScpIHx8ICh0LnVybCB8fCAnJykuaW5jbHVkZXMoJ2ZhY2Vib29rLmNvbScpKTsKICByZXR1cm4gbXNnclRh",
        "YiB8fCB0YWJzWzBdOwp9CgpmdW5jdGlvbiBjZHBTZW5kVG9UYWIodGFiLCBtZXRob2QsIHBhcmFtcyA9IHt9KSB7CiAgcmV0dXJu",
        "IG5ldyBQcm9taXNlKChyZXNvbHZlKSA9PiB7CiAgICBpZiAoIXRhYiB8fCAhdGFiLmlkKSB7CiAgICAgIHJlc29sdmUobnVsbCk7",
        "CiAgICAgIHJldHVybjsKICAgIH0KICAgIGNvbnN0IHNvY2sgPSBuZXQuY29ubmVjdChDRFBfUE9SVCwgJzEyNy4wLjAuMScpOwog",
        "ICAgbGV0IHNldHRsZWQgPSBmYWxzZTsKICAgIGxldCB1cGdyYWRlZCA9IGZhbHNlOwogICAgbGV0IHJhd0J1ZiA9IEJ1ZmZlci5h",
        "bGxvYygwKTsKICAgIGxldCBmcmFnQ2h1bmtzID0gW107CgogICAgY29uc3QgZmluaXNoID0gKHZhbCkgPT4gewogICAgICBpZiAo",
        "c2V0dGxlZCkgcmV0dXJuOwogICAgICBzZXR0bGVkID0gdHJ1ZTsKICAgICAgY2xlYXJUaW1lb3V0KHRpbWVyKTsKICAgICAgdHJ5",
        "IHsgc29jay5kZXN0cm95KCk7IH0gY2F0Y2gge30KICAgICAgcmVzb2x2ZSh2YWwpOwogICAgfTsKCiAgICBjb25zdCB0aW1lciA9",
        "IHNldFRpbWVvdXQoKCkgPT4gZmluaXNoKG51bGwpLCA1MDAwKTsKCiAgICBzb2NrLm9uKCdlcnJvcicsICgpID0+IGZpbmlzaChu",
        "dWxsKSk7CiAgICBzb2NrLm9uKCdjb25uZWN0JywgKCkgPT4gewogICAgICBjb25zdCB3c0tleSA9IGNyeXB0by5yYW5kb21CeXRl",
        "cygxNikudG9TdHJpbmcoJ2Jhc2U2NCcpOwogICAgICBzb2NrLndyaXRlKAogICAgICAgIGBHRVQgL2RldnRvb2xzL3BhZ2UvJHt0",
        "YWIuaWR9IEhUVFAvMS4xXHJcbmAgKwogICAgICAgIGBIb3N0OiAxMjcuMC4wLjE6JHtDRFBfUE9SVH1cclxuYCArCiAgICAgICAg",
        "YFVwZ3JhZGU6IHdlYnNvY2tldFxyXG5gICsKICAgICAgICBgQ29ubmVjdGlvbjogVXBncmFkZVxyXG5gICsKICAgICAgICBgU2Vj",
        "LVdlYlNvY2tldC1LZXk6ICR7d3NLZXl9XHJcbmAgKwogICAgICAgIGBTZWMtV2ViU29ja2V0LVZlcnNpb246IDEzXHJcblxyXG5g",
        "CiAgICAgICk7CiAgICB9KTsKCiAgICBzb2NrLm9uKCdkYXRhJywgKGNodW5rKSA9PiB7CiAgICAgIHJhd0J1ZiA9IEJ1ZmZlci5j",
        "b25jYXQoW3Jhd0J1ZiwgY2h1bmtdKTsKICAgICAgaWYgKCF1cGdyYWRlZCkgewogICAgICAgIGNvbnN0IGhkckVuZCA9IHJhd0J1",
        "Zi5pbmRleE9mKCdcclxuXHJcbicpOwogICAgICAgIGlmIChoZHJFbmQgPCAwKSByZXR1cm47CiAgICAgICAgY29uc3QgaGRyU3Ry",
        "ID0gcmF3QnVmLnN1YmFycmF5KDAsIGhkckVuZCkudG9TdHJpbmcoJ3V0ZjgnKTsKICAgICAgICBpZiAoIWhkclN0ci5pbmNsdWRl",
        "cygnMTAxJykpIHsKICAgICAgICAgIGZpbmlzaChudWxsKTsKICAgICAgICAgIHJldHVybjsKICAgICAgICB9CiAgICAgICAgdXBn",
        "cmFkZWQgPSB0cnVlOwogICAgICAgIHJhd0J1ZiA9IHJhd0J1Zi5zdWJhcnJheShoZHJFbmQgKyA0KTsKICAgICAgICBzb2NrLndy",
        "aXRlKG1ha2VXc0NsaWVudFRleHRGcmFtZShKU09OLnN0cmluZ2lmeSh7IGlkOiAxLCBtZXRob2QsIHBhcmFtcyB9KSkpOwogICAg",
        "ICB9CgogICAgICB3aGlsZSAocmF3QnVmLmxlbmd0aCA+PSAyKSB7CiAgICAgICAgY29uc3QgYjAgPSByYXdCdWZbMF07CiAgICAg",
        "ICAgY29uc3QgYjEgPSByYXdCdWZbMV07CiAgICAgICAgY29uc3QgZmluID0gKGIwICYgMHg4MCkgIT09IDA7CiAgICAgICAgY29u",
        "c3Qgb3Bjb2RlID0gYjAgJiAweDBmOwogICAgICAgIGNvbnN0IG1hc2tlZCA9IChiMSAmIDB4ODApICE9PSAwOwogICAgICAgIGxl",
        "dCBwbGVuID0gYjEgJiAweDdmOwogICAgICAgIGxldCBvZmZzZXQgPSAyOwoKICAgICAgICBpZiAocGxlbiA9PT0gMTI2KSB7CiAg",
        "ICAgICAgICBpZiAocmF3QnVmLmxlbmd0aCA8IDQpIHJldHVybjsKICAgICAgICAgIHBsZW4gPSByYXdCdWYucmVhZFVJbnQxNkJF",
        "KDIpOwogICAgICAgICAgb2Zmc2V0ID0gNDsKICAgICAgICB9IGVsc2UgaWYgKHBsZW4gPT09IDEyNykgewogICAgICAgICAgaWYg",
        "KHJhd0J1Zi5sZW5ndGggPCAxMCkgcmV0dXJuOwogICAgICAgICAgcGxlbiA9IE51bWJlcihyYXdCdWYucmVhZEJpZ1VJbnQ2NEJF",
        "KDIpKTsKICAgICAgICAgIG9mZnNldCA9IDEwOwogICAgICAgIH0KCiAgICAgICAgY29uc3QgbWFza0xlbiA9IG1hc2tlZCA/IDQg",
        "OiAwOwogICAgICAgIGlmIChyYXdCdWYubGVuZ3RoIDwgb2Zmc2V0ICsgbWFza0xlbiArIHBsZW4pIHJldHVybjsKICAgICAgICBj",
        "b25zdCBwYXlsb2FkID0gcmF3QnVmLnN1YmFycmF5KG9mZnNldCArIG1hc2tMZW4sIG9mZnNldCArIG1hc2tMZW4gKyBwbGVuKTsK",
        "ICAgICAgICByYXdCdWYgPSByYXdCdWYuc3ViYXJyYXkob2Zmc2V0ICsgbWFza0xlbiArIHBsZW4pOwoKICAgICAgICBpZiAob3Bj",
        "b2RlID09PSAweDA4KSB7CiAgICAgICAgICBmaW5pc2gobnVsbCk7CiAgICAgICAgICByZXR1cm47CiAgICAgICAgfQogICAgICAg",
        "IGlmIChvcGNvZGUgPT09IDB4MDEgfHwgb3Bjb2RlID09PSAweDAwKSB7CiAgICAgICAgICBmcmFnQ2h1bmtzLnB1c2gocGF5bG9h",
        "ZCk7CiAgICAgICAgICBpZiAoZmluKSB7CiAgICAgICAgICAgIGNvbnN0IGZ1bGxUZXh0ID0gQnVmZmVyLmNvbmNhdChmcmFnQ2h1",
        "bmtzKS50b1N0cmluZygndXRmOCcpOwogICAgICAgICAgICBmcmFnQ2h1bmtzID0gW107CiAgICAgICAgICAgIHRyeSB7CiAgICAg",
        "ICAgICAgICAgY29uc3QgbXNnID0gSlNPTi5wYXJzZShmdWxsVGV4dCk7CiAgICAgICAgICAgICAgaWYgKG1zZy5pZCA9PT0gMSkg",
        "ewogICAgICAgICAgICAgICAgZmluaXNoKG1zZy5yZXN1bHQgfHwgbnVsbCk7CiAgICAgICAgICAgICAgICByZXR1cm47CiAgICAg",
        "ICAgICAgICAgfQogICAgICAgICAgICB9IGNhdGNoIHt9CiAgICAgICAgICB9CiAgICAgICAgfQogICAgICB9CiAgICB9KTsKICB9",
        "KTsKfQoKYXN5bmMgZnVuY3Rpb24gY2RwRXZhbE9uVGFiKHRhYiwgZXhwcmVzc2lvbikgewogIGNvbnN0IHJlcyA9IGF3YWl0IGNk",
        "cFNlbmRUb1RhYih0YWIsICdSdW50aW1lLmV2YWx1YXRlJywgewogICAgZXhwcmVzc2lvbiwKICAgIHJldHVybkJ5VmFsdWU6IHRy",
        "dWUsCiAgICBhd2FpdFByb21pc2U6IHRydWUsCiAgfSk7CiAgaWYgKHJlcyAmJiByZXMucmVzdWx0ICYmIE9iamVjdC5wcm90b3R5",
        "cGUuaGFzT3duUHJvcGVydHkuY2FsbChyZXMucmVzdWx0LCAndmFsdWUnKSkgewogICAgcmV0dXJuIHJlcy5yZXN1bHQudmFsdWU7",
        "CiAgfQogIHJldHVybiBudWxsOwp9Cgphc3luYyBmdW5jdGlvbiBjZHBFdmFsKGV4cHJlc3Npb24sIHByZWZlckNhbGxUYWIgPSB0",
        "cnVlKSB7CiAgY29uc3QgdGFicyA9IGF3YWl0IGxpc3RDZHBUYWJzKCk7CiAgY29uc3QgdGFiID0gcGlja0Jlc3RUYWIodGFicywg",
        "cHJlZmVyQ2FsbFRhYik7CiAgaWYgKCF0YWIpIHJldHVybiBudWxsOwogIHJldHVybiBhd2FpdCBjZHBFdmFsT25UYWIodGFiLCBl",
        "eHByZXNzaW9uKTsKfQoKYXN5bmMgZnVuY3Rpb24gbmF2aWdhdGVDaHJvbWl1bSh0YXJnZXRVcmwpIHsKICBjb25zdCB0YWJzID0g",
        "YXdhaXQgbGlzdENkcFRhYnMoKTsKICBjb25zdCBtYWluVGFiID0gcGlja0Jlc3RUYWIodGFicywgZmFsc2UpOwogIGlmIChtYWlu",
        "VGFiKSB7CiAgICBhd2FpdCBmZXRjaChgaHR0cDovLzEyNy4wLjAuMToke0NEUF9QT1JUfS9qc29uL2FjdGl2YXRlLyR7bWFpblRh",
        "Yi5pZH1gKS5jYXRjaCgoKSA9PiB7fSk7CiAgICBjb25zdCBuYXZSZXMgPSBhd2FpdCBjZHBTZW5kVG9UYWIobWFpblRhYiwgJ1Bh",
        "Z2UubmF2aWdhdGUnLCB7IHVybDogdGFyZ2V0VXJsIH0pOwogICAgaWYgKG5hdlJlcykgcmV0dXJuIHRydWU7CiAgfQogIGF3YWl0",
        "IHJ1bkNtZCgneGRvdG9vbCcsIFsna2V5JywgJ2N0cmwrbCddKTsKICBhd2FpdCBzbGVlcCg4MCk7CiAgYXdhaXQgcnVuQ21kKCd4",
        "ZG90b29sJywgWyd0eXBlJywgJy0tZGVsYXknLCAnNScsIHRhcmdldFVybF0pOwogIGF3YWl0IHNsZWVwKDUwKTsKICBhd2FpdCBy",
        "dW5DbWQoJ3hkb3Rvb2wnLCBbJ2tleScsICdSZXR1cm4nXSk7CiAgcmV0dXJuIHRydWU7Cn0KCmFzeW5jIGZ1bmN0aW9uIGluc3Bl",
        "Y3RQYWdlU3RhdGUoKSB7CiAgY29uc3QgdGFicyA9IGF3YWl0IGxpc3RDZHBUYWJzKCk7CiAgY29uc3Qgb3JkZXJlZCA9IFtdOwog",
        "IGNvbnN0IGNhbGxUYWIgPSBwaWNrQmVzdFRhYih0YWJzLCB0cnVlKTsKICBpZiAoY2FsbFRhYikgb3JkZXJlZC5wdXNoKGNhbGxU",
        "YWIpOwogIGZvciAoY29uc3QgdCBvZiB0YWJzKSB7CiAgICBpZiAoIWNhbGxUYWIgfHwgdC5pZCAhPT0gY2FsbFRhYi5pZCkgb3Jk",
        "ZXJlZC5wdXNoKHQpOwogIH0KICBpZiAoIW9yZGVyZWQubGVuZ3RoKSB7CiAgICByZXR1cm4geyBvazogdHJ1ZSwgc3RhdHVzOiAn",
        "c3RhcnRpbmcnLCBjYWxsZXJOYW1lOiAnJywgaGFzQ2FsbEJ1dHRvbnM6IGZhbHNlLCB1cmw6ICcnLCBhdWRpb0NsaWVudHM6IGF1",
        "ZGlvQ2xpZW50cy5zaXplIH07CiAgfQoKICBjb25zdCBleHByID0gYCgoKSA9PiB7CiAgICBjb25zdCB1cmwgPSBsb2NhdGlvbi5o",
        "cmVmIHx8ICcnOwogICAgY29uc3QgYm9keVRleHQgPSAoZG9jdW1lbnQuYm9keSAmJiBkb2N1bWVudC5ib2R5LmlubmVyVGV4dCkg",
        "PyBkb2N1bWVudC5ib2R5LmlubmVyVGV4dC5zbGljZSgwLCAyNTAwKSA6ICcnOwogICAgY29uc3QgaGFzUGFzcyA9ICEhZG9jdW1l",
        "bnQucXVlcnlTZWxlY3RvcignaW5wdXRbdHlwZT0icGFzc3dvcmQiXSwgaW5wdXRbbmFtZT0icGFzcyJdJyk7CiAgICBjb25zdCBo",
        "YXNFbWFpbCA9ICEhZG9jdW1lbnQucXVlcnlTZWxlY3RvcignaW5wdXRbbmFtZT0iZW1haWwiXSwgaW5wdXRbaWQ9ImVtYWlsIl0n",
        "KTsKICAgIGlmICh1cmwuaW5jbHVkZXMoJ3R3b19zdGVwX3ZlcmlmaWNhdGlvbicpIHx8IHVybC5pbmNsdWRlcygnY2hlY2twb2lu",
        "dCcpKSB7CiAgICAgIHJldHVybiB7IHN0YXR1czogJ25lZWRzXzJmYScsIGNhbGxlck5hbWU6ICcnLCBoYXNDYWxsQnV0dG9uczog",
        "ZmFsc2UsIHVybCB9OwogICAgfQogICAgaWYgKGhhc1Bhc3MgJiYgKGhhc0VtYWlsIHx8IHVybC5pbmNsdWRlcygnbG9naW4nKSkp",
        "IHsKICAgICAgcmV0dXJuIHsgc3RhdHVzOiAnbmVlZHNfbG9naW4nLCBjYWxsZXJOYW1lOiAnJywgaGFzQ2FsbEJ1dHRvbnM6IGZh",
        "bHNlLCB1cmwgfTsKICAgIH0KICAgIGNvbnN0IGlzTWF0Y2ggPSAoZWwsIHRlcm1zKSA9PiB7CiAgICAgIGlmICghZWwpIHJldHVy",
        "biBmYWxzZTsKICAgICAgY29uc3QgciA9IGVsLmdldEJvdW5kaW5nQ2xpZW50UmVjdCgpOwogICAgICBpZiAoci53aWR0aCA8PSAw",
        "IHx8IHIuaGVpZ2h0IDw9IDApIHJldHVybiBmYWxzZTsKICAgICAgY29uc3QgYXJpYSA9IChlbC5nZXRBdHRyaWJ1dGUoJ2FyaWEt",
        "bGFiZWwnKSB8fCAnJykudG9Mb3dlckNhc2UoKTsKICAgICAgY29uc3QgdHh0ID0gKGVsLmlubmVyVGV4dCB8fCAnJykudG9Mb3dl",
        "ckNhc2UoKTsKICAgICAgY29uc3QgdGl0bGUgPSAoZWwuZ2V0QXR0cmlidXRlKCd0aXRsZScpIHx8ICcnKS50b0xvd2VyQ2FzZSgp",
        "OwogICAgICBjb25zdCBoYXkgPSBhcmlhICsgJyAnICsgdHh0ICsgJyAnICsgdGl0bGU7CiAgICAgIHJldHVybiB0ZXJtcy5zb21l",
        "KCh0KSA9PiBoYXkuaW5jbHVkZXModCkpOwogICAgfTsKICAgIGNvbnN0IGJ1dHRvbnMgPSBBcnJheS5mcm9tKGRvY3VtZW50LnF1",
        "ZXJ5U2VsZWN0b3JBbGwoJ1tyb2xlPSJidXR0b24iXSwgYnV0dG9uLCBhW3JvbGU9ImJ1dHRvbiJdJykpOwogICAgY29uc3QgYW5z",
        "d2VyQnRuID0gYnV0dG9ucy5maW5kKChiKSA9PiBpc01hdGNoKGIsIFsnYW5zd2VyJywgJ2FjY2VwdCBjYWxsJywgJ2FjY2VwdCcs",
        "ICfYsdivJywgJ9mC2KjZiNmEJywgJ9in2YTYsdivJ10pKTsKICAgIGNvbnN0IGRlY2xpbmVCdG4gPSBidXR0b25zLmZpbmQoKGIp",
        "ID0+IGlzTWF0Y2goYiwgWydkZWNsaW5lJywgJ2lnbm9yZSBjYWxsJywgJ9ix2YHYticsICfYqtis2KfZh9mEJ10pKTsKICAgIGNv",
        "bnN0IGVuZEJ0biA9IGJ1dHRvbnMuZmluZCgoYikgPT4gaXNNYXRjaChiLCBbJ2xlYXZlIGNhbGwnLCAnZW5kIGNhbGwnLCAnaGFu",
        "ZyB1cCcsICfYpdmG2YfYp9ihINin2YTZhdmD2KfZhNmF2KknLCAn2YXYutin2K/YsdipINin2YTZhdmD2KfZhNmF2KknLCAn2KXZ",
        "htmH2KfYoSddKSk7CiAgICBjb25zdCBsb3dlciA9IGJvZHlUZXh0LnRvTG93ZXJDYXNlKCk7CiAgICBpZiAoYW5zd2VyQnRuICYm",
        "IChkZWNsaW5lQnRuIHx8IGxvd2VyLmluY2x1ZGVzKCdpbmNvbWluZycpIHx8IGxvd2VyLmluY2x1ZGVzKCdjYWxsaW5nIHlvdScp",
        "IHx8IGJvZHlUZXh0LmluY2x1ZGVzKCfZitiq2LXZhCDYqNmDJykgfHwgYm9keVRleHQuaW5jbHVkZXMoJ9mF2YPYp9mE2YXYqSDZ",
        "iNin2LHYr9ipJykpKSB7CiAgICAgIGNvbnN0IGggPSBkb2N1bWVudC5xdWVyeVNlbGVjdG9yKCdbcm9sZT0iZGlhbG9nIl0gaDEs",
        "IFtyb2xlPSJkaWFsb2ciXSBoMiwgW3JvbGU9ImRpYWxvZyJdIHNwYW5bZGlyPSJhdXRvIl0sIGgxLCBoMicpOwogICAgICBjb25z",
        "dCBjYWxsZXJOYW1lID0gaCA/IChoLmlubmVyVGV4dCB8fCAnJykudHJpbSgpLnNsaWNlKDAsIDYwKSA6ICcnOwogICAgICByZXR1",
        "cm4geyBzdGF0dXM6ICdpbmNvbWluZ19jYWxsJywgY2FsbGVyTmFtZSwgaGFzQ2FsbEJ1dHRvbnM6IGZhbHNlLCB1cmwgfTsKICAg",
        "IH0KICAgIGlmIChlbmRCdG4gfHwgdXJsLmluY2x1ZGVzKCdncm91cGNhbGwnKSkgewogICAgICBjb25zdCBpc1JpbmdpbmcgPSBs",
        "b3dlci5pbmNsdWRlcygnY2FsbGluZy4uLicpIHx8IGxvd2VyLmluY2x1ZGVzKCdyaW5naW5nJykgfHwgYm9keVRleHQuaW5jbHVk",
        "ZXMoJ9is2KfYsdmKINin2YTYp9iq2LXYp9mEJykgfHwgYm9keVRleHQuaW5jbHVkZXMoJ9mK2LHZhicpOwogICAgICByZXR1cm4g",
        "eyBzdGF0dXM6IGlzUmluZ2luZyA/ICdyaW5naW5nJyA6ICdpbl9jYWxsJywgY2FsbGVyTmFtZTogJycsIGhhc0NhbGxCdXR0b25z",
        "OiBmYWxzZSwgdXJsIH07CiAgICB9CiAgICBjb25zdCBhdWRpb0NhbGxCdG4gPSBidXR0b25zLmZpbmQoKGIpID0+IGlzTWF0Y2go",
        "YiwgWydzdGFydCBhIHZvaWNlIGNhbGwnLCAnc3RhcnQgYW4gYXVkaW8gY2FsbCcsICd2b2ljZSBjYWxsJywgJ2F1ZGlvIGNhbGwn",
        "LCAn2KjYr9ihINmF2YPYp9mE2YXYqSDYtdmI2KrZitipJywgJ9mF2YPYp9mE2YXYqSDYtdmI2KrZitipJ10pKTsKICAgIGNvbnN0",
        "IHZpZGVvQ2FsbEJ0biA9IGJ1dHRvbnMuZmluZCgoYikgPT4gaXNNYXRjaChiLCBbJ3N0YXJ0IGEgdmlkZW8gY2FsbCcsICd2aWRl",
        "byBjYWxsJywgJ9io2K/YoSDZhdmD2KfZhNmF2Kkg2YHZitiv2YrZiCcsICfZhdmD2KfZhNmF2Kkg2YHZitiv2YrZiCddKSk7CiAg",
        "ICByZXR1cm4geyBzdGF0dXM6ICdyZWFkeScsIGNhbGxlck5hbWU6ICcnLCBoYXNDYWxsQnV0dG9uczogISEoYXVkaW9DYWxsQnRu",
        "IHx8IHZpZGVvQ2FsbEJ0biksIHVybCB9OwogIH0pKClgOwoKICBmb3IgKGNvbnN0IHRhYiBvZiBvcmRlcmVkKSB7CiAgICBjb25z",
        "dCByZXMgPSBhd2FpdCBjZHBFdmFsT25UYWIodGFiLCBleHByKTsKICAgIGlmIChyZXMgJiYgKHJlcy5zdGF0dXMgPT09ICdpbmNv",
        "bWluZ19jYWxsJyB8fCByZXMuc3RhdHVzID09PSAnaW5fY2FsbCcgfHwgcmVzLnN0YXR1cyA9PT0gJ3JpbmdpbmcnKSkgewogICAg",
        "ICBhd2FpdCBmZXRjaChgaHR0cDovLzEyNy4wLjAuMToke0NEUF9QT1JUfS9qc29uL2FjdGl2YXRlLyR7dGFiLmlkfWApLmNhdGNo",
        "KCgpID0+IHt9KTsKICAgICAgcmV0dXJuIHsgb2s6IHRydWUsIC4uLnJlcywgYXV0b0RpYWxTdGF0ZSwgYXVkaW9DbGllbnRzOiBh",
        "dWRpb0NsaWVudHMuc2l6ZSB9OwogICAgfQogIH0KCiAgY29uc3QgcHJpbWFyeSA9IGF3YWl0IGNkcEV2YWxPblRhYihvcmRlcmVk",
        "WzBdLCBleHByKTsKICBpZiAocHJpbWFyeSkgewogICAgcmV0dXJuIHsgb2s6IHRydWUsIC4uLnByaW1hcnksIGF1dG9EaWFsU3Rh",
        "dGUsIGF1ZGlvQ2xpZW50czogYXVkaW9DbGllbnRzLnNpemUgfTsKICB9CiAgcmV0dXJuIHsgb2s6IHRydWUsIHN0YXR1czogJ2xv",
        "YWRpbmcnLCBjYWxsZXJOYW1lOiAnJywgaGFzQ2FsbEJ1dHRvbnM6IGZhbHNlLCB1cmw6IG9yZGVyZWRbMF0udXJsIHx8ICcnLCBh",
        "dXRvRGlhbFN0YXRlLCBhdWRpb0NsaWVudHM6IGF1ZGlvQ2xpZW50cy5zaXplIH07Cn0KCmFzeW5jIGZ1bmN0aW9uIGRpc21pc3ND",
        "b29raWVCYW5uZXJJZlByZXNlbnQodGFiKSB7CiAgYXdhaXQgY2RwRXZhbE9uVGFiKHRhYiwgYCgoKSA9PiB7CiAgICBjb25zdCBi",
        "dG5zID0gQXJyYXkuZnJvbShkb2N1bWVudC5xdWVyeVNlbGVjdG9yQWxsKCdbcm9sZT0iYnV0dG9uIl0sIGJ1dHRvbicpKTsKICAg",
        "IGNvbnN0IGIgPSBidG5zLmZpbmQoKGVsKSA9PiB7CiAgICAgIGNvbnN0IHQgPSAoKGVsLmdldEF0dHJpYnV0ZSgnYXJpYS1sYWJl",
        "bCcpIHx8ICcnKSArICcgJyArIChlbC5pbm5lclRleHQgfHwgJycpKS50b0xvd2VyQ2FzZSgpOwogICAgICByZXR1cm4gdC5pbmNs",
        "dWRlcygnYWxsb3cgYWxsIGNvb2tpZXMnKSB8fCB0LmluY2x1ZGVzKCdkZWNsaW5lIG9wdGlvbmFsIGNvb2tpZXMnKSB8fCB0Lmlu",
        "Y2x1ZGVzKCfYp9mE2LPZhdin2K0g2KjZhdmE2YHYp9iqINiq2LnYsdmK2YEg2KfZhNin2LHYqtio2KfYtycpOwogICAgfSk7CiAg",
        "ICBpZiAoYikgeyBiLmNsaWNrKCk7IHJldHVybiB0cnVlOyB9CiAgICByZXR1cm4gZmFsc2U7CiAgfSkoKWApOwp9Cgphc3luYyBm",
        "dW5jdGlvbiBjbGlja0VsZW1lbnRWaWFYZG90b29sQW5kRG9tKHRhYiwgbWF0Y2hUZXJtcykgewogIGNvbnN0IHRlcm1zSnNvbiA9",
        "IEpTT04uc3RyaW5naWZ5KG1hdGNoVGVybXMpOwogIGNvbnN0IHBvcyA9IGF3YWl0IGNkcEV2YWxPblRhYih0YWIsIGAoKCkgPT4g",
        "ewogICAgY29uc3QgdGVybXMgPSAke3Rlcm1zSnNvbn07CiAgICBjb25zdCBidG5zID0gQXJyYXkuZnJvbShkb2N1bWVudC5xdWVy",
        "eVNlbGVjdG9yQWxsKCdbcm9sZT0iYnV0dG9uIl0sIGJ1dHRvbiwgYVtyb2xlPSJidXR0b24iXScpKTsKICAgIGZvciAoY29uc3Qg",
        "ZWwgb2YgYnRucykgewogICAgICBjb25zdCByID0gZWwuZ2V0Qm91bmRpbmdDbGllbnRSZWN0KCk7CiAgICAgIGlmIChyLndpZHRo",
        "IDw9IDAgfHwgci5oZWlnaHQgPD0gMCkgY29udGludWU7CiAgICAgIGNvbnN0IGhheSA9ICgoZWwuZ2V0QXR0cmlidXRlKCdhcmlh",
        "LWxhYmVsJykgfHwgJycpICsgJyAnICsgKGVsLmlubmVyVGV4dCB8fCAnJykgKyAnICcgKyAoZWwuZ2V0QXR0cmlidXRlKCd0aXRs",
        "ZScpIHx8ICcnKSkudG9Mb3dlckNhc2UoKTsKICAgICAgaWYgKHRlcm1zLnNvbWUoKHQpID0+IGhheS5pbmNsdWRlcyh0KSkpIHsK",
        "ICAgICAgICBlbC5zY3JvbGxJbnRvVmlldyh7IGJsb2NrOiAnY2VudGVyJywgaW5saW5lOiAnY2VudGVyJyB9KTsKICAgICAgICBj",
        "b25zdCByMiA9IGVsLmdldEJvdW5kaW5nQ2xpZW50UmVjdCgpOwogICAgICAgIHJldHVybiB7IHg6IE1hdGgucm91bmQocjIubGVm",
        "dCArIHIyLndpZHRoIC8gMiksIHk6IE1hdGgucm91bmQocjIudG9wICsgcjIuaGVpZ2h0IC8gMikgfTsKICAgICAgfQogICAgfQog",
        "ICAgcmV0dXJuIG51bGw7CiAgfSkoKWApOwogIGlmICghcG9zKSByZXR1cm4gZmFsc2U7CiAgYXdhaXQgZmV0Y2goYGh0dHA6Ly8x",
        "MjcuMC4wLjE6JHtDRFBfUE9SVH0vanNvbi9hY3RpdmF0ZS8ke3RhYi5pZH1gKS5jYXRjaCgoKSA9PiB7fSk7CiAgYXdhaXQgc2xl",
        "ZXAoMTIwKTsKICAvLyBSZWFsIFgxMSBoYXJkd2FyZSBjbGljayBzYXRpc2ZpZXMgV2ViUlRDIHVzZXItZ2VzdHVyZSBjaGVja3Mg",
        "cmVsaWFibHkKICBhd2FpdCBydW5DbWQoJ3hkb3Rvb2wnLCBbJ21vdXNlbW92ZScsICctLXN5bmMnLCBTdHJpbmcocG9zLngpLCBT",
        "dHJpbmcocG9zLnkpLCAnY2xpY2snLCAnMSddKTsKICByZXR1cm4gdHJ1ZTsKfQoKYXN5bmMgZnVuY3Rpb24gYXV0b0RpYWxUaHJl",
        "YWQodWlkLCBtb2RlLCBnZW4pIHsKICBhdXRvRGlhbFN0YXRlID0gJ2RpYWxpbmcnOwogIGNvbnN0IHRhcmdldFRlcm1zID0gbW9k",
        "ZSA9PT0gJ3ZpZGVvJwogICAgPyBbJ3N0YXJ0IGEgdmlkZW8gY2FsbCcsICd2aWRlbyBjYWxsJywgJ9io2K/YoSDZhdmD2KfZhNmF",
        "2Kkg2YHZitiv2YrZiCcsICfZhdmD2KfZhNmF2Kkg2YHZitiv2YrZiCddCiAgICA6IFsnc3RhcnQgYSB2b2ljZSBjYWxsJywgJ3N0",
        "YXJ0IGFuIGF1ZGlvIGNhbGwnLCAndm9pY2UgY2FsbCcsICdhdWRpbyBjYWxsJywgJ9io2K/YoSDZhdmD2KfZhNmF2Kkg2LXZiNiq",
        "2YrYqScsICfZhdmD2KfZhNmF2Kkg2LXZiNiq2YrYqSddOwoKICBmb3IgKGxldCBpID0gMDsgaSA8IDI0OyBpKyspIHsKICAgIGlm",
        "IChnZW4gIT09IGF1dG9EaWFsR2VuKSByZXR1cm47CiAgICBhd2FpdCBzbGVlcCg2NTApOwogICAgaWYgKGdlbiAhPT0gYXV0b0Rp",
        "YWxHZW4pIHJldHVybjsKCiAgICBjb25zdCB0YWJzID0gYXdhaXQgbGlzdENkcFRhYnMoKTsKICAgIGNvbnN0IHRhYiA9IHBpY2tC",
        "ZXN0VGFiKHRhYnMsIGZhbHNlKTsKICAgIGlmICghdGFiKSBjb250aW51ZTsKCiAgICBhd2FpdCBkaXNtaXNzQ29va2llQmFubmVy",
        "SWZQcmVzZW50KHRhYik7CgogICAgY29uc3Qgc3RhdGUgPSBhd2FpdCBjZHBFdmFsT25UYWIodGFiLCBgKCgpID0+IHsKICAgICAg",
        "Y29uc3QgdXJsID0gbG9jYXRpb24uaHJlZiB8fCAnJzsKICAgICAgY29uc3QgaGFzUGFzcyA9ICEhZG9jdW1lbnQucXVlcnlTZWxl",
        "Y3RvcignaW5wdXRbdHlwZT0icGFzc3dvcmQiXSwgaW5wdXRbbmFtZT0icGFzcyJdJyk7CiAgICAgIGlmIChoYXNQYXNzKSByZXR1",
        "cm4gJ25lZWRzX2xvZ2luJzsKICAgICAgaWYgKHVybC5pbmNsdWRlcygndHdvX3N0ZXBfdmVyaWZpY2F0aW9uJykgfHwgdXJsLmlu",
        "Y2x1ZGVzKCdjaGVja3BvaW50JykpIHJldHVybiAnbmVlZHNfMmZhJzsKICAgICAgcmV0dXJuIHVybDsKICAgIH0pKClgKTsKCiAg",
        "ICBpZiAoc3RhdGUgPT09ICduZWVkc19sb2dpbicgfHwgc3RhdGUgPT09ICduZWVkc18yZmEnKSB7CiAgICAgIGF1dG9EaWFsU3Rh",
        "dGUgPSAnbmVlZHNfbG9naW4nOwogICAgICByZXR1cm47CiAgICB9CgogICAgaWYgKHVpZCAmJiB0eXBlb2Ygc3RhdGUgPT09ICdz",
        "dHJpbmcnICYmICFzdGF0ZS5pbmNsdWRlcyh1aWQpICYmIGkgPCA2KSB7CiAgICAgIGNvbnRpbnVlOwogICAgfQoKICAgIGNvbnN0",
        "IGNsaWNrZWQgPSBhd2FpdCBjbGlja0VsZW1lbnRWaWFYZG90b29sQW5kRG9tKHRhYiwgdGFyZ2V0VGVybXMpOwogICAgaWYgKGNs",
        "aWNrZWQpIHsKICAgICAgYXV0b0RpYWxTdGF0ZSA9ICdjbGlja2VkJzsKICAgICAgcmV0dXJuOwogICAgfQogIH0KICBpZiAoZ2Vu",
        "ID09PSBhdXRvRGlhbEdlbikgewogICAgYXV0b0RpYWxTdGF0ZSA9ICd0aW1lb3V0JzsKICB9Cn0KCmFzeW5jIGZ1bmN0aW9uIHBl",
        "cmZvcm1BdXRvTG9naW4oZW1haWwsIHBhc3N3b3JkKSB7CiAgY29uc3QgdGFicyA9IGF3YWl0IGxpc3RDZHBUYWJzKCk7CiAgY29u",
        "c3QgdGFiID0gcGlja0Jlc3RUYWIodGFicywgZmFsc2UpOwogIGlmICghdGFiKSByZXR1cm4gZmFsc2U7CiAgYXdhaXQgZmV0Y2go",
        "YGh0dHA6Ly8xMjcuMC4wLjE6JHtDRFBfUE9SVH0vanNvbi9hY3RpdmF0ZS8ke3RhYi5pZH1gKS5jYXRjaCgoKSA9PiB7fSk7CiAg",
        "YXdhaXQgZGlzbWlzc0Nvb2tpZUJhbm5lcklmUHJlc2VudCh0YWIpOwoKICBjb25zdCBvayA9IGF3YWl0IGNkcEV2YWxPblRhYih0",
        "YWIsIGAoKGVtYWlsLCBwYXNzd29yZCkgPT4gewogICAgY29uc3QgZW1haWxFbCA9IGRvY3VtZW50LnF1ZXJ5U2VsZWN0b3IoJ2lu",
        "cHV0W25hbWU9ImVtYWlsIl0sIGlucHV0I2VtYWlsLCBpbnB1dFt0eXBlPSJlbWFpbCJdJyk7CiAgICBjb25zdCBwYXNzRWwgPSBk",
        "b2N1bWVudC5xdWVyeVNlbGVjdG9yKCdpbnB1dFtuYW1lPSJwYXNzIl0sIGlucHV0I3Bhc3MsIGlucHV0W3R5cGU9InBhc3N3b3Jk",
        "Il0nKTsKICAgIGlmICghcGFzc0VsKSByZXR1cm4gZmFsc2U7CiAgICBjb25zdCBzZXR0ZXIgPSBPYmplY3QuZ2V0T3duUHJvcGVy",
        "dHlEZXNjcmlwdG9yKHdpbmRvdy5IVE1MSW5wdXRFbGVtZW50LnByb3RvdHlwZSwgJ3ZhbHVlJykuc2V0OwogICAgaWYgKGVtYWls",
        "RWwgJiYgZW1haWwpIHsKICAgICAgZW1haWxFbC5mb2N1cygpOwogICAgICBzZXR0ZXIuY2FsbChlbWFpbEVsLCBlbWFpbCk7CiAg",
        "ICAgIGVtYWlsRWwuZGlzcGF0Y2hFdmVudChuZXcgRXZlbnQoJ2lucHV0JywgeyBidWJibGVzOiB0cnVlIH0pKTsKICAgICAgZW1h",
        "aWxFbC5kaXNwYXRjaEV2ZW50KG5ldyBFdmVudCgnY2hhbmdlJywgeyBidWJibGVzOiB0cnVlIH0pKTsKICAgIH0KICAgIHBhc3NF",
        "bC5mb2N1cygpOwogICAgc2V0dGVyLmNhbGwocGFzc0VsLCBwYXNzd29yZCk7CiAgICBwYXNzRWwuZGlzcGF0Y2hFdmVudChuZXcg",
        "RXZlbnQoJ2lucHV0JywgeyBidWJibGVzOiB0cnVlIH0pKTsKICAgIHBhc3NFbC5kaXNwYXRjaEV2ZW50KG5ldyBFdmVudCgnY2hh",
        "bmdlJywgeyBidWJibGVzOiB0cnVlIH0pKTsKICAgIGNvbnN0IGJ0biA9IGRvY3VtZW50LnF1ZXJ5U2VsZWN0b3IoJ2J1dHRvbltu",
        "YW1lPSJsb2dpbiJdLCBidXR0b24jbG9naW5idXR0b24sIGJ1dHRvblt0eXBlPSJzdWJtaXQiXSwgW3JvbGU9ImJ1dHRvbiJdW3Rh",
        "YmluZGV4PSIwIl0nKTsKICAgIGlmIChidG4pIHsKICAgICAgYnRuLmNsaWNrKCk7CiAgICB9IGVsc2UgaWYgKHBhc3NFbC5mb3Jt",
        "KSB7CiAgICAgIHBhc3NFbC5mb3JtLnN1Ym1pdCgpOwogICAgfQogICAgcmV0dXJuIHRydWU7CiAgfSkoJHtKU09OLnN0cmluZ2lm",
        "eShlbWFpbCl9LCAke0pTT04uc3RyaW5naWZ5KHBhc3N3b3JkKX0pYCk7CgogIGlmIChvaykgewogICAgYXdhaXQgc2xlZXAoMzAw",
        "KTsKICAgIGF3YWl0IHJ1bkNtZCgneGRvdG9vbCcsIFsna2V5JywgJ1JldHVybiddKTsKICB9CiAgcmV0dXJuICEhb2s7Cn0KCmFz",
        "eW5jIGZ1bmN0aW9uIGNsaWNrQWNyb3NzQWxsVGFicyhtYXRjaFRlcm1zLCBjbG9zZVBvcHVwQWZ0ZXIgPSBmYWxzZSkgewogIGNv",
        "bnN0IHRhYnMgPSBhd2FpdCBsaXN0Q2RwVGFicygpOwogIGNvbnN0IG9yZGVyZWQgPSBbXTsKICBjb25zdCBjYWxsVGFiID0gcGlj",
        "a0Jlc3RUYWIodGFicywgdHJ1ZSk7CiAgaWYgKGNhbGxUYWIpIG9yZGVyZWQucHVzaChjYWxsVGFiKTsKICBmb3IgKGNvbnN0IHQg",
        "b2YgdGFicykgewogICAgaWYgKCFjYWxsVGFiIHx8IHQuaWQgIT09IGNhbGxUYWIuaWQpIG9yZGVyZWQucHVzaCh0KTsKICB9CiAg",
        "bGV0IGFueUNsaWNrZWQgPSBmYWxzZTsKICBmb3IgKGNvbnN0IHRhYiBvZiBvcmRlcmVkKSB7CiAgICBjb25zdCBjbGlja2VkID0g",
        "YXdhaXQgY2xpY2tFbGVtZW50VmlhWGRvdG9vbEFuZERvbSh0YWIsIG1hdGNoVGVybXMpOwogICAgaWYgKGNsaWNrZWQpIHsKICAg",
        "ICAgYW55Q2xpY2tlZCA9IHRydWU7CiAgICAgIGlmIChjbG9zZVBvcHVwQWZ0ZXIgJiYgKHRhYi51cmwgfHwgJycpLmluY2x1ZGVz",
        "KCdncm91cGNhbGwnKSkgewogICAgICAgIGF3YWl0IHNsZWVwKDUwMCk7CiAgICAgICAgYXdhaXQgZmV0Y2goYGh0dHA6Ly8xMjcu",
        "MC4wLjE6JHtDRFBfUE9SVH0vanNvbi9jbG9zZS8ke3RhYi5pZH1gKS5jYXRjaCgoKSA9PiB7fSk7CiAgICAgIH0KICAgICAgYnJl",
        "YWs7CiAgICB9CiAgfQogIHJldHVybiBhbnlDbGlja2VkOwp9CgpmdW5jdGlvbiBjYXB0dXJlU2NyZWVuSnBlZygpIHsKICByZXR1",
        "cm4gbmV3IFByb21pc2UoKHJlc29sdmUpID0+IHsKICAgIGNvbnN0IG5vdyA9IERhdGUubm93KCk7CiAgICBpZiAobGFzdEpwZWcg",
        "JiYgbm93IC0gbGFzdEpwZWdBdCA8IDExMCkgewogICAgICByZXNvbHZlKGxhc3RKcGVnKTsKICAgICAgcmV0dXJuOwogICAgfQog",
        "ICAgaWYgKGNhcHR1cmVJbkZsaWdodCkgewogICAgICByZXNvbHZlKGxhc3RKcGVnKTsKICAgICAgcmV0dXJuOwogICAgfQogICAg",
        "Y2FwdHVyZUluRmxpZ2h0ID0gdHJ1ZTsKICAgIGNvbnN0IGZmID0gc3Bhd24oJ2ZmbXBlZycsIFsKICAgICAgJy1sb2dsZXZlbCcs",
        "ICdlcnJvcicsCiAgICAgICctZicsICd4MTFncmFiJywKICAgICAgJy12aWRlb19zaXplJywgYCR7U0NSRUVOX1d9eCR7U0NSRUVO",
        "X0h9YCwKICAgICAgJy1pJywgJzo5OS4wJywKICAgICAgJy12ZnJhbWVzJywgJzEnLAogICAgICAnLXE6dicsICc2JywKICAgICAg",
        "Jy1mJywgJ2ltYWdlMicsCiAgICAgICctdmNvZGVjJywgJ21qcGVnJywKICAgICAgJ3BpcGU6MScsCiAgICBdKTsKICAgIGNvbnN0",
        "IGNodW5rcyA9IFtdOwogICAgZmYuc3Rkb3V0Lm9uKCdkYXRhJywgKGQpID0+IGNodW5rcy5wdXNoKGQpKTsKICAgIGZmLm9uKCdj",
        "bG9zZScsICgpID0+IHsKICAgICAgY2FwdHVyZUluRmxpZ2h0ID0gZmFsc2U7CiAgICAgIGlmIChjaHVua3MubGVuZ3RoID4gMCkg",
        "ewogICAgICAgIGxhc3RKcGVnID0gQnVmZmVyLmNvbmNhdChjaHVua3MpOwogICAgICAgIGxhc3RKcGVnQXQgPSBEYXRlLm5vdygp",
        "OwogICAgICB9CiAgICAgIHJlc29sdmUobGFzdEpwZWcpOwogICAgfSk7CiAgICBmZi5vbignZXJyb3InLCAoKSA9PiB7CiAgICAg",
        "IGNhcHR1cmVJbkZsaWdodCA9IGZhbHNlOwogICAgICByZXNvbHZlKGxhc3RKcGVnKTsKICAgIH0pOwogIH0pOwp9CgpmdW5jdGlv",
        "biBjaGVja1Rva2VuKHJlcVVybCwgaGVhZGVycykgewogIGlmICghQlJJREdFX1RPS0VOKSByZXR1cm4gdHJ1ZTsKICBjb25zdCBh",
        "dXRoID0gaGVhZGVycy5hdXRob3JpemF0aW9uIHx8ICcnOwogIGlmIChhdXRoID09PSBgQmVhcmVyICR7QlJJREdFX1RPS0VOfWAp",
        "IHJldHVybiB0cnVlOwogIGNvbnN0IHFUb2tlbiA9IHJlcVVybC5zZWFyY2hQYXJhbXMuZ2V0KCd0b2tlbicpIHx8ICcnOwogIHJl",
        "dHVybiBxVG9rZW4gPT09IEJSSURHRV9UT0tFTjsKfQoKZnVuY3Rpb24gcmVhZEpzb25Cb2R5KHJlcSkgewogIHJldHVybiBuZXcg",
        "UHJvbWlzZSgocmVzb2x2ZSkgPT4gewogICAgY29uc3QgYm9keUNodW5rcyA9IFtdOwogICAgcmVxLm9uKCdkYXRhJywgKGMpID0+",
        "IGJvZHlDaHVua3MucHVzaChjKSk7CiAgICByZXEub24oJ2VuZCcsICgpID0+IHsKICAgICAgdHJ5IHsKICAgICAgICByZXNvbHZl",
        "KEpTT04ucGFyc2UoQnVmZmVyLmNvbmNhdChib2R5Q2h1bmtzKS50b1N0cmluZygndXRmOCcpIHx8ICd7fScpKTsKICAgICAgfSBj",
        "YXRjaCB7CiAgICAgICAgcmVzb2x2ZSh7fSk7CiAgICAgIH0KICAgIH0pOwogIH0pOwp9CgovKiAtLS0tIE1pbmltYWwgUkZDIDY0",
        "NTUgV2ViU29ja2V0IEJpbmFyeSBGcmFtZSBFbmNvZGVyL0RlY29kZXIgLS0tLSAqLwpmdW5jdGlvbiBtYWtlV3NCaW5hcnlGcmFt",
        "ZShwYXlsb2FkKSB7CiAgY29uc3QgbGVuID0gcGF5bG9hZC5sZW5ndGg7CiAgaWYgKGxlbiA8IDEyNikgewogICAgY29uc3Qgb3V0",
        "ID0gQnVmZmVyLmFsbG9jVW5zYWZlKDIgKyBsZW4pOwogICAgb3V0WzBdID0gMHg4MjsKICAgIG91dFsxXSA9IGxlbjsKICAgIHBh",
        "eWxvYWQuY29weShvdXQsIDIpOwogICAgcmV0dXJuIG91dDsKICB9CiAgY29uc3Qgb3V0ID0gQnVmZmVyLmFsbG9jVW5zYWZlKDQg",
        "KyBsZW4pOwogIG91dFswXSA9IDB4ODI7CiAgb3V0WzFdID0gMTI2OwogIG91dC53cml0ZVVJbnQxNkJFKGxlbiwgMik7CiAgcGF5",
        "bG9hZC5jb3B5KG91dCwgNCk7CiAgcmV0dXJuIG91dDsKfQoKZnVuY3Rpb24gYnJvYWRjYXN0QXVkaW9GcmFtZShwY20zMjApIHsK",
        "ICBjb25zdCBmcmFtZSA9IG1ha2VXc0JpbmFyeUZyYW1lKHBjbTMyMCk7CiAgZm9yIChjb25zdCBzb2NrIG9mIGF1ZGlvQ2xpZW50",
        "cykgewogICAgaWYgKCFzb2NrLmRlc3Ryb3llZCAmJiBzb2NrLndyaXRhYmxlKSB7CiAgICAgIHNvY2sud3JpdGUoZnJhbWUpOwog",
        "ICAgfSBlbHNlIHsKICAgICAgYXVkaW9DbGllbnRzLmRlbGV0ZShzb2NrKTsKICAgIH0KICB9Cn0KCmZ1bmN0aW9uIGF0dGFjaFdz",
        "QXVkaW9Tb2NrZXQoc29ja2V0KSB7CiAgYXVkaW9DbGllbnRzLmFkZChzb2NrZXQpOwogIGxldCBidWYgPSBCdWZmZXIuYWxsb2Mo",
        "MCk7CgogIHNvY2tldC5vbignZGF0YScsIChjaHVuaykgPT4gewogICAgYnVmID0gQnVmZmVyLmNvbmNhdChbYnVmLCBjaHVua10p",
        "OwogICAgd2hpbGUgKGJ1Zi5sZW5ndGggPj0gMikgewogICAgICBjb25zdCBiMCA9IGJ1ZlswXTsKICAgICAgY29uc3QgYjEgPSBi",
        "dWZbMV07CiAgICAgIGNvbnN0IG9wY29kZSA9IGIwICYgMHgwZjsKICAgICAgY29uc3QgbWFza2VkID0gKGIxICYgMHg4MCkgIT09",
        "IDA7CiAgICAgIGxldCBwbGVuID0gYjEgJiAweDdmOwogICAgICBsZXQgb2Zmc2V0ID0gMjsKCiAgICAgIGlmIChwbGVuID09PSAx",
        "MjYpIHsKICAgICAgICBpZiAoYnVmLmxlbmd0aCA8IDQpIHJldHVybjsKICAgICAgICBwbGVuID0gYnVmLnJlYWRVSW50MTZCRSgy",
        "KTsKICAgICAgICBvZmZzZXQgPSA0OwogICAgICB9IGVsc2UgaWYgKHBsZW4gPT09IDEyNykgewogICAgICAgIGlmIChidWYubGVu",
        "Z3RoIDwgMTApIHJldHVybjsKICAgICAgICBwbGVuID0gTnVtYmVyKGJ1Zi5yZWFkQmlnVUludDY0QkUoMikpOwogICAgICAgIG9m",
        "ZnNldCA9IDEwOwogICAgICB9CgogICAgICBjb25zdCBtYXNrTGVuID0gbWFza2VkID8gNCA6IDA7CiAgICAgIGlmIChidWYubGVu",
        "Z3RoIDwgb2Zmc2V0ICsgbWFza0xlbiArIHBsZW4pIHJldHVybjsKCiAgICAgIGxldCBwYXlsb2FkID0gYnVmLnN1YmFycmF5KG9m",
        "ZnNldCArIG1hc2tMZW4sIG9mZnNldCArIG1hc2tMZW4gKyBwbGVuKTsKICAgICAgaWYgKG1hc2tlZCkgewogICAgICAgIGNvbnN0",
        "IG1hc2sgPSBidWYuc3ViYXJyYXkob2Zmc2V0LCBvZmZzZXQgKyA0KTsKICAgICAgICBjb25zdCB1bm1hc2tlZCA9IEJ1ZmZlci5h",
        "bGxvY1Vuc2FmZShwbGVuKTsKICAgICAgICBmb3IgKGxldCBpID0gMDsgaSA8IHBsZW47IGkrKykgewogICAgICAgICAgdW5tYXNr",
        "ZWRbaV0gPSBwYXlsb2FkW2ldIF4gbWFza1tpICYgM107CiAgICAgICAgfQogICAgICAgIHBheWxvYWQgPSB1bm1hc2tlZDsKICAg",
        "ICAgfQogICAgICBidWYgPSBidWYuc3ViYXJyYXkob2Zmc2V0ICsgbWFza0xlbiArIHBsZW4pOwoKICAgICAgaWYgKG9wY29kZSA9",
        "PT0gMHgwOCkgewogICAgICAgIHNvY2tldC5lbmQoKTsKICAgICAgICBhdWRpb0NsaWVudHMuZGVsZXRlKHNvY2tldCk7CiAgICAg",
        "ICAgcmV0dXJuOwogICAgICB9CiAgICAgIGlmIChvcGNvZGUgPT09IDB4MDkpIHsKICAgICAgICBjb25zdCBwb25nID0gQnVmZmVy",
        "LmFsbG9jVW5zYWZlKDIgKyBwYXlsb2FkLmxlbmd0aCk7CiAgICAgICAgcG9uZ1swXSA9IDB4OGE7CiAgICAgICAgcG9uZ1sxXSA9",
        "IE1hdGgubWluKDEyNSwgcGF5bG9hZC5sZW5ndGgpOwogICAgICAgIHBheWxvYWQuY29weShwb25nLCAyLCAwLCBNYXRoLm1pbigx",
        "MjUsIHBheWxvYWQubGVuZ3RoKSk7CiAgICAgICAgc29ja2V0LndyaXRlKHBvbmcpOwogICAgICAgIGNvbnRpbnVlOwogICAgICB9",
        "CiAgICAgIGlmIChvcGNvZGUgPT09IDB4MDIgJiYgcGF5bG9hZC5sZW5ndGggPiAwICYmIG1pY0ZkKSB7CiAgICAgICAgbGFzdE1p",
        "Y1dyaXRlQXQgPSBEYXRlLm5vdygpOwogICAgICAgIHRyeSB7IGZzLndyaXRlU3luYyhtaWNGZCwgcGF5bG9hZCk7IH0gY2F0Y2gg",
        "e30KICAgICAgfQogICAgfQogIH0pOwoKICBzb2NrZXQub24oJ2Nsb3NlJywgKCkgPT4gYXVkaW9DbGllbnRzLmRlbGV0ZShzb2Nr",
        "ZXQpKTsKICBzb2NrZXQub24oJ2Vycm9yJywgKCkgPT4gYXVkaW9DbGllbnRzLmRlbGV0ZShzb2NrZXQpKTsKfQoKY29uc3Qgc2Vy",
        "dmVyID0gaHR0cC5jcmVhdGVTZXJ2ZXIoYXN5bmMgKHJlcSwgcmVzKSA9PiB7CiAgY29uc3QgcmVxVXJsID0gbmV3IFVSTChyZXEu",
        "dXJsIHx8ICcvJywgYGh0dHA6Ly8ke3JlcS5oZWFkZXJzLmhvc3QgfHwgJ2xvY2FsaG9zdCd9YCk7CgogIGlmIChyZXFVcmwucGF0",
        "aG5hbWUgPT09ICcvaGVhbHRoJykgewogICAgcmVzLndyaXRlSGVhZCgyMDAsIHsgJ0NvbnRlbnQtVHlwZSc6ICdhcHBsaWNhdGlv",
        "bi9qc29uJyB9KTsKICAgIHJlcy5lbmQoSlNPTi5zdHJpbmdpZnkoeyBvazogdHJ1ZSwgYXVkaW9DbGllbnRzOiBhdWRpb0NsaWVu",
        "dHMuc2l6ZSwgd2lkdGg6IFNDUkVFTl9XLCBoZWlnaHQ6IFNDUkVFTl9IIH0pKTsKICAgIHJldHVybjsKICB9CgogIGlmICghY2hl",
        "Y2tUb2tlbihyZXFVcmwsIHJlcS5oZWFkZXJzKSkgewogICAgcmVzLndyaXRlSGVhZCg0MDEsIHsgJ0NvbnRlbnQtVHlwZSc6ICdh",
        "cHBsaWNhdGlvbi9qc29uJyB9KTsKICAgIHJlcy5lbmQoSlNPTi5zdHJpbmdpZnkoeyBlcnJvcjogJ1VuYXV0aG9yaXplZCcgfSkp",
        "OwogICAgcmV0dXJuOwogIH0KCiAgaWYgKHJlcVVybC5wYXRobmFtZSA9PT0gJy9zdGF0dXMnKSB7CiAgICBjb25zdCBzdCA9IGF3",
        "YWl0IGluc3BlY3RQYWdlU3RhdGUoKTsKICAgIHJlcy53cml0ZUhlYWQoMjAwLCB7ICdDb250ZW50LVR5cGUnOiAnYXBwbGljYXRp",
        "b24vanNvbicgfSk7CiAgICByZXMuZW5kKEpTT04uc3RyaW5naWZ5KHN0KSk7CiAgICByZXR1cm47CiAgfQoKICBpZiAocmVxVXJs",
        "LnBhdGhuYW1lID09PSAnL3NjcmVlbi5qcGcnKSB7CiAgICBjb25zdCBpbWcgPSBhd2FpdCBjYXB0dXJlU2NyZWVuSnBlZygpOwog",
        "ICAgaWYgKCFpbWcpIHsKICAgICAgcmVzLndyaXRlSGVhZCg1MDMsIHsgJ0NvbnRlbnQtVHlwZSc6ICd0ZXh0L3BsYWluJyB9KTsK",
        "ICAgICAgcmVzLmVuZCgnQ2FwdHVyaW5nIHNjcmVlbi4uLicpOwogICAgICByZXR1cm47CiAgICB9CiAgICByZXMud3JpdGVIZWFk",
        "KDIwMCwgewogICAgICAnQ29udGVudC1UeXBlJzogJ2ltYWdlL2pwZWcnLAogICAgICAnQ2FjaGUtQ29udHJvbCc6ICduby1zdG9y",
        "ZScsCiAgICAgICdDb250ZW50LUxlbmd0aCc6IGltZy5sZW5ndGgsCiAgICB9KTsKICAgIHJlcy5lbmQoaW1nKTsKICAgIHJldHVy",
        "bjsKICB9CgogIGlmIChyZXFVcmwucGF0aG5hbWUgPT09ICcvY2FsbCcpIHsKICAgIGNvbnN0IHVpZCA9IChyZXFVcmwuc2VhcmNo",
        "UGFyYW1zLmdldCgndWlkJykgfHwgJycpLnJlcGxhY2UoL1teMC05XS9nLCAnJyk7CiAgICBjb25zdCBtb2RlID0gcmVxVXJsLnNl",
        "YXJjaFBhcmFtcy5nZXQoJ21vZGUnKSA9PT0gJ3ZpZGVvJyA/ICd2aWRlbycgOiAnYXVkaW8nOwogICAgY29uc3QgYXV0b0RpYWwg",
        "PSByZXFVcmwuc2VhcmNoUGFyYW1zLmdldCgnYXV0bycpICE9PSAnMCc7CiAgICBjb25zdCB0YXJnZXRVcmwgPSB1aWQgPyBgaHR0",
        "cHM6Ly93d3cubWVzc2VuZ2VyLmNvbS90LyR7dWlkfWAgOiAnaHR0cHM6Ly93d3cubWVzc2VuZ2VyLmNvbS8nOwogICAgYXV0b0Rp",
        "YWxHZW4rKzsKICAgIGNvbnN0IGdlbiA9IGF1dG9EaWFsR2VuOwogICAgYXdhaXQgbmF2aWdhdGVDaHJvbWl1bSh0YXJnZXRVcmwp",
        "OwogICAgaWYgKHVpZCAmJiBhdXRvRGlhbCkgewogICAgICBhdXRvRGlhbFRocmVhZCh1aWQsIG1vZGUsIGdlbikuY2F0Y2goKCkg",
        "PT4ge30pOwogICAgfSBlbHNlIHsKICAgICAgYXV0b0RpYWxTdGF0ZSA9ICdpZGxlJzsKICAgIH0KICAgIHJlcy53cml0ZUhlYWQo",
        "MjAwLCB7ICdDb250ZW50LVR5cGUnOiAnYXBwbGljYXRpb24vanNvbicgfSk7CiAgICByZXMuZW5kKEpTT04uc3RyaW5naWZ5KHsg",
        "b2s6IHRydWUsIHVybDogdGFyZ2V0VXJsLCBtb2RlLCBhdXRvRGlhbDogISEodWlkICYmIGF1dG9EaWFsKSB9KSk7CiAgICByZXR1",
        "cm47CiAgfQoKICBpZiAocmVxVXJsLnBhdGhuYW1lID09PSAnL2xvZ2luJyAmJiByZXEubWV0aG9kID09PSAnUE9TVCcpIHsKICAg",
        "IGNvbnN0IGJvZHkgPSBhd2FpdCByZWFkSnNvbkJvZHkocmVxKTsKICAgIGNvbnN0IG9rID0gYXdhaXQgcGVyZm9ybUF1dG9Mb2dp",
        "bihTdHJpbmcoYm9keS5lbWFpbCB8fCAnJyksIFN0cmluZyhib2R5LnBhc3N3b3JkIHx8ICcnKSk7CiAgICBhd2FpdCBzbGVlcCgx",
        "MjAwKTsKICAgIGNvbnN0IHN0ID0gYXdhaXQgaW5zcGVjdFBhZ2VTdGF0ZSgpOwogICAgcmVzLndyaXRlSGVhZCgyMDAsIHsgJ0Nv",
        "bnRlbnQtVHlwZSc6ICdhcHBsaWNhdGlvbi9qc29uJyB9KTsKICAgIHJlcy5lbmQoSlNPTi5zdHJpbmdpZnkoeyBvaywgLi4uc3Qg",
        "fSkpOwogICAgcmV0dXJuOwogIH0KCiAgaWYgKHJlcVVybC5wYXRobmFtZSA9PT0gJy9hbnN3ZXInICYmIHJlcS5tZXRob2QgPT09",
        "ICdQT1NUJykgewogICAgY29uc3Qgb2sgPSBhd2FpdCBjbGlja0Fjcm9zc0FsbFRhYnMoWydhbnN3ZXInLCAnYWNjZXB0IGNhbGwn",
        "LCAnYWNjZXB0JywgJ9ix2K8nLCAn2YLYqNmI2YQnLCAn2KfZhNix2K8nXSwgZmFsc2UpOwogICAgcmVzLndyaXRlSGVhZCgyMDAs",
        "IHsgJ0NvbnRlbnQtVHlwZSc6ICdhcHBsaWNhdGlvbi9qc29uJyB9KTsKICAgIHJlcy5lbmQoSlNPTi5zdHJpbmdpZnkoeyBvayB9",
        "KSk7CiAgICByZXR1cm47CiAgfQoKICBpZiAocmVxVXJsLnBhdGhuYW1lID09PSAnL2hhbmd1cCcgJiYgcmVxLm1ldGhvZCA9PT0g",
        "J1BPU1QnKSB7CiAgICBhdXRvRGlhbEdlbisrOwogICAgYXV0b0RpYWxTdGF0ZSA9ICdpZGxlJzsKICAgIGNvbnN0IG9rID0gYXdh",
        "aXQgY2xpY2tBY3Jvc3NBbGxUYWJzKFsnbGVhdmUgY2FsbCcsICdlbmQgY2FsbCcsICdoYW5nIHVwJywgJ2RlY2xpbmUnLCAnaWdu",
        "b3JlIGNhbGwnLCAn2KXZhtmH2KfYoSDYp9mE2YXZg9in2YTZhdipJywgJ9mF2LrYp9iv2LHYqSDYp9mE2YXZg9in2YTZhdipJywg",
        "J9il2YbZh9in2KEnLCAn2LHZgdi2J10sIHRydWUpOwogICAgcmVzLndyaXRlSGVhZCgyMDAsIHsgJ0NvbnRlbnQtVHlwZSc6ICdh",
        "cHBsaWNhdGlvbi9qc29uJyB9KTsKICAgIHJlcy5lbmQoSlNPTi5zdHJpbmdpZnkoeyBvayB9KSk7CiAgICByZXR1cm47CiAgfQoK",
        "ICBpZiAocmVxVXJsLnBhdGhuYW1lID09PSAnL2lucHV0JyAmJiByZXEubWV0aG9kID09PSAnUE9TVCcpIHsKICAgIHRyeSB7CiAg",
        "ICAgIGNvbnN0IGJvZHkgPSBhd2FpdCByZWFkSnNvbkJvZHkocmVxKTsKICAgICAgaWYgKGJvZHkuYWN0aW9uID09PSAnY2xpY2sn",
        "KSB7CiAgICAgICAgY29uc3QgeCA9IE1hdGgubWF4KDAsIE1hdGgubWluKFNDUkVFTl9XIC0gMSwgTWF0aC5yb3VuZChOdW1iZXIo",
        "Ym9keS54KSB8fCAwKSkpOwogICAgICAgIGNvbnN0IHkgPSBNYXRoLm1heCgwLCBNYXRoLm1pbihTQ1JFRU5fSCAtIDEsIE1hdGgu",
        "cm91bmQoTnVtYmVyKGJvZHkueSkgfHwgMCkpKTsKICAgICAgICBhd2FpdCBydW5DbWQoJ3hkb3Rvb2wnLCBbJ21vdXNlbW92ZScs",
        "ICctLXN5bmMnLCBTdHJpbmcoeCksIFN0cmluZyh5KSwgJ2NsaWNrJywgJzEnXSk7CiAgICAgIH0gZWxzZSBpZiAoYm9keS5hY3Rp",
        "b24gPT09ICd0eXBlJykgewogICAgICAgIGNvbnN0IHRleHQgPSBTdHJpbmcoYm9keS50ZXh0IHx8ICcnKTsKICAgICAgICBpZiAo",
        "dGV4dCkgewogICAgICAgICAgYXdhaXQgcnVuQ21kKCd4ZG90b29sJywgWyd0eXBlJywgJy0tZGVsYXknLCAnMTInLCB0ZXh0XSk7",
        "CiAgICAgICAgfQogICAgICAgIGlmIChib2R5LnN1Ym1pdCkgewogICAgICAgICAgYXdhaXQgcnVuQ21kKCd4ZG90b29sJywgWydr",
        "ZXknLCAnUmV0dXJuJ10pOwogICAgICAgIH0KICAgICAgfSBlbHNlIGlmIChib2R5LmFjdGlvbiA9PT0gJ2tleScpIHsKICAgICAg",
        "ICBjb25zdCBrZXkgPSBTdHJpbmcoYm9keS5rZXkgfHwgJ1JldHVybicpLnJlcGxhY2UoL1teYS16QS1aMC05XytdL2csICcnKTsK",
        "ICAgICAgICBpZiAoa2V5KSBhd2FpdCBydW5DbWQoJ3hkb3Rvb2wnLCBbJ2tleScsIGtleV0pOwogICAgICB9IGVsc2UgaWYgKGJv",
        "ZHkuYWN0aW9uID09PSAnc2Nyb2xsJykgewogICAgICAgIGNvbnN0IGR5ID0gTnVtYmVyKGJvZHkuZHkpIHx8IDA7CiAgICAgICAg",
        "Y29uc3QgYnRuID0gZHkgPCAwID8gJzQnIDogJzUnOwogICAgICAgIGF3YWl0IHJ1bkNtZCgneGRvdG9vbCcsIFsnY2xpY2snLCAn",
        "LS1yZXBlYXQnLCAnMycsIGJ0bl0pOwogICAgICB9IGVsc2UgaWYgKGJvZHkuYWN0aW9uID09PSAnb3BlbicgJiYgYm9keS51cmwp",
        "IHsKICAgICAgICBhd2FpdCBuYXZpZ2F0ZUNocm9taXVtKFN0cmluZyhib2R5LnVybCkpOwogICAgICB9CiAgICAgIHJlcy53cml0",
        "ZUhlYWQoMjAwLCB7ICdDb250ZW50LVR5cGUnOiAnYXBwbGljYXRpb24vanNvbicgfSk7CiAgICAgIHJlcy5lbmQoSlNPTi5zdHJp",
        "bmdpZnkoeyBvazogdHJ1ZSB9KSk7CiAgICB9IGNhdGNoIChlKSB7CiAgICAgIHJlcy53cml0ZUhlYWQoNDAwLCB7ICdDb250ZW50",
        "LVR5cGUnOiAnYXBwbGljYXRpb24vanNvbicgfSk7CiAgICAgIHJlcy5lbmQoSlNPTi5zdHJpbmdpZnkoeyBlcnJvcjogU3RyaW5n",
        "KGUpIH0pKTsKICAgIH0KICAgIHJldHVybjsKICB9CgogIHJlcy53cml0ZUhlYWQoMjAwLCB7ICdDb250ZW50LVR5cGUnOiAndGV4",
        "dC9odG1sOyBjaGFyc2V0PXV0Zi04JyB9KTsKICByZXMuZW5kKGA8IWRvY3R5cGUgaHRtbD48aHRtbD48aGVhZD48bWV0YSBuYW1l",
        "PSJ2aWV3cG9ydCIgY29udGVudD0id2lkdGg9ZGV2aWNlLXdpZHRoLGluaXRpYWwtc2NhbGU9MSI+PHRpdGxlPkNsb3VkIE1lc3Nl",
        "bmdlcjwvdGl0bGU+PC9oZWFkPgo8Ym9keSBzdHlsZT0ibWFyZ2luOjA7YmFja2dyb3VuZDojMTExO2NvbG9yOiNmZmY7Zm9udC1m",
        "YW1pbHk6c2Fucy1zZXJpZjt0ZXh0LWFsaWduOmNlbnRlcjsiPgo8ZGl2IHN0eWxlPSJwYWRkaW5nOjhweDtiYWNrZ3JvdW5kOiMx",
        "ZjI5MzciPk1lc3NlbmdlciBDbG91ZCBCcm93c2VyIFJlYWR5ICgke1NDUkVFTl9XfXgke1NDUkVFTl9IfSkgJm1pZGRvdDsgT3Bl",
        "biBpbnNpZGUgdGhlIGlQYWQgYXBwIGZvciAyLXdheSB2b2ljZTwvZGl2Pgo8aW1nIGlkPSJzY3IiIHNyYz0iL3NjcmVlbi5qcGci",
        "IHN0eWxlPSJtYXgtd2lkdGg6MTAwJTtoZWlnaHQ6YXV0bztjdXJzb3I6cG9pbnRlciIvPgo8c2NyaXB0Pgp2YXIgaW1nPWRvY3Vt",
        "ZW50LmdldEVsZW1lbnRCeUlkKCdzY3InKTsKc2V0SW50ZXJ2YWwoZnVuY3Rpb24oKXtpbWcuc3JjPScvc2NyZWVuLmpwZz90PScr",
        "RGF0ZS5ub3coKTt9LDYwMCk7CmltZy5vbmNsaWNrPWZ1bmN0aW9uKGUpewogIHZhciByPWltZy5nZXRCb3VuZGluZ0NsaWVudFJl",
        "Y3QoKTsKICB2YXIgeD0oZS5jbGllbnRYLXIubGVmdCkqKCR7U0NSRUVOX1d9L3Iud2lkdGgpOwogIHZhciB5PShlLmNsaWVudFkt",
        "ci50b3ApKigke1NDUkVFTl9IfS9yLmhlaWdodCk7CiAgdmFyIHhoPW5ldyBYTUxIdHRwUmVxdWVzdCgpO3hoLm9wZW4oJ1BPU1Qn",
        "LCcvaW5wdXQnLHRydWUpO3hoLnNldFJlcXVlc3RIZWFkZXIoJ0NvbnRlbnQtVHlwZScsJ2FwcGxpY2F0aW9uL2pzb24nKTsKICB4",
        "aC5zZW5kKEpTT04uc3RyaW5naWZ5KHthY3Rpb246J2NsaWNrJyx4OngseTp5fSkpOwp9Owo8L3NjcmlwdD48L2JvZHk+PC9odG1s",
        "PmApOwp9KTsKCnNlcnZlci5vbigndXBncmFkZScsIChyZXEsIHNvY2tldCkgPT4gewogIGNvbnN0IHJlcVVybCA9IG5ldyBVUkwo",
        "cmVxLnVybCB8fCAnLycsIGBodHRwOi8vJHtyZXEuaGVhZGVycy5ob3N0IHx8ICdsb2NhbGhvc3QnfWApOwogIGlmIChyZXFVcmwu",
        "cGF0aG5hbWUgIT09ICcvYXVkaW8nIHx8ICFjaGVja1Rva2VuKHJlcVVybCwgcmVxLmhlYWRlcnMpKSB7CiAgICBzb2NrZXQud3Jp",
        "dGUoJ0hUVFAvMS4xIDQwMSBVbmF1dGhvcml6ZWRcclxuXHJcbicpOwogICAgc29ja2V0LmRlc3Ryb3koKTsKICAgIHJldHVybjsK",
        "ICB9CiAgY29uc3Qga2V5ID0gcmVxLmhlYWRlcnNbJ3NlYy13ZWJzb2NrZXQta2V5J107CiAgaWYgKCFrZXkpIHsKICAgIHNvY2tl",
        "dC5kZXN0cm95KCk7CiAgICByZXR1cm47CiAgfQogIGNvbnN0IGFjY2VwdCA9IGNyeXB0bwogICAgLmNyZWF0ZUhhc2goJ3NoYTEn",
        "KQogICAgLnVwZGF0ZShTdHJpbmcoa2V5KS50cmltKCkgKyAnMjU4RUFGQTUtRTkxNC00N0RBLTk1Q0EtQzVBQjBEQzg1QjExJykK",
        "ICAgIC5kaWdlc3QoJ2Jhc2U2NCcpOwoKICBzb2NrZXQud3JpdGUoCiAgICAnSFRUUC8xLjEgMTAxIFN3aXRjaGluZyBQcm90b2Nv",
        "bHNcclxuJyArCiAgICAnVXBncmFkZTogd2Vic29ja2V0XHJcbicgKwogICAgJ0Nvbm5lY3Rpb246IFVwZ3JhZGVcclxuJyArCiAg",
        "ICBgU2VjLVdlYlNvY2tldC1BY2NlcHQ6ICR7YWNjZXB0fVxyXG5cclxuYAogICk7CiAgc29ja2V0LnNldE5vRGVsYXkodHJ1ZSk7",
        "CiAgYXR0YWNoV3NBdWRpb1NvY2tldChzb2NrZXQpOwp9KTsKCnNldHVwVmlydHVhbERpc3BsYXlBbmRBdWRpbygpLnRoZW4oKCkg",
        "PT4gewogIHNlcnZlci5saXN0ZW4oUE9SVCwgJzAuMC4wLjAnLCAoKSA9PiB7CiAgICBjb25zb2xlLmxvZyhgQ2xvdWRCcm93c2Vy",
        "IENhbGwgQnJpZGdlIGxpc3RlbmluZyBvbiA6JHtQT1JUfWApOwogIH0pOwp9KTsK"
    ].joined()

    func checkCloudBrowserHealth(baseURL: String, token: String, completion: @escaping (Bool, String) -> Void) {
        cloudQueue.async {
            let cleanBase = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
            let url = cleanBase + "/health"
            var resp = CurlHttpResponse()
            let ok = curl_http_request("GET", url, token.isEmpty ? nil : token, nil, 8, &resp)
            defer { curl_http_response_free(&resp) }
            let code = resp.http_status
            var errMsg = ""
            if let ep = resp.error_msg {
                errMsg = String(cString: ep)
            }
            DispatchQueue.main.async {
                if ok == 1 && code >= 200 && code < 300 {
                    completion(true, "HTTP \(code)")
                } else {
                    completion(false, errMsg.isEmpty ? "HTTP \(code)" : errMsg)
                }
            }
        }
    }

    func fetchCloudBrowserStatus(
        baseURL: String,
        token: String,
        completion: @escaping (_ ok: Bool, _ status: String, _ callerName: String, _ autoDialState: String) -> Void
    ) {
        cloudQueue.async {
            let cleanBase = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
            let url = cleanBase + "/status"
            var resp = CurlHttpResponse()
            let ok = curl_http_request("GET", url, token.isEmpty ? nil : token, nil, 6, &resp)
            let code = resp.http_status
            let bodyStr = resp.body.map { String(cString: $0) } ?? ""
            curl_http_response_free(&resp)

            if ok == 1 && code >= 200 && code < 300,
               let parsed = SafeJSON.parseObject(bodyStr) {
                let st = (parsed["status"] as? String) ?? "ready"
                let caller = (parsed["callerName"] as? String) ?? ""
                let dialSt = (parsed["autoDialState"] as? String) ?? "idle"
                DispatchQueue.main.async {
                    completion(true, st, caller, dialSt)
                }
            } else {
                DispatchQueue.main.async {
                    completion(false, code == 401 ? "unauthorized" : "starting", "", "idle")
                }
            }
        }
    }

    func triggerCloudBrowserCall(
        baseURL: String,
        token: String,
        recipientUid: String?,
        mode: String = "audio",
        autoDial: Bool = true,
        completion: @escaping (Bool) -> Void
    ) {
        cloudQueue.async {
            let cleanBase = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
            let cleanMode = (mode == "video") ? "video" : "audio"
            var url = "\(cleanBase)/call?mode=\(cleanMode)&auto=\(autoDial ? "1" : "0")"
            if let uid = recipientUid, !uid.isEmpty {
                url += "&uid=\(uid)"
            }
            var resp = CurlHttpResponse()
            let ok = curl_http_request("GET", url, token.isEmpty ? nil : token, nil, 8, &resp)
            let code = resp.http_status
            curl_http_response_free(&resp)
            DispatchQueue.main.async {
                completion(ok == 1 && code >= 200 && code < 400)
            }
        }
    }

    func sendCloudBrowserLogin(
        baseURL: String,
        token: String,
        email: String,
        password: String,
        completion: @escaping (_ ok: Bool, _ status: String) -> Void
    ) {
        cloudQueue.async {
            let cleanBase = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
            let url = cleanBase + "/login"
            let bodyStr = SafeJSON.encode(["email": email, "password": password])
            var resp = CurlHttpResponse()
            let ok = curl_http_request("POST", url, token.isEmpty ? nil : token, bodyStr, 15, &resp)
            let code = resp.http_status
            let respBody = resp.body.map { String(cString: $0) } ?? ""
            curl_http_response_free(&resp)
            let parsed = SafeJSON.parseObject(respBody)
            let st = (parsed?["status"] as? String) ?? ""
            let reqOk = (ok == 1 && code >= 200 && code < 300)
            DispatchQueue.main.async {
                completion(reqOk, st)
            }
        }
    }

    func sendCloudBrowserAnswer(baseURL: String, token: String, completion: ((Bool) -> Void)? = nil) {
        cloudQueue.async {
            let cleanBase = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
            let url = cleanBase + "/answer"
            var resp = CurlHttpResponse()
            let ok = curl_http_request("POST", url, token.isEmpty ? nil : token, "{}", 8, &resp)
            let code = resp.http_status
            curl_http_response_free(&resp)
            DispatchQueue.main.async {
                completion?(ok == 1 && code >= 200 && code < 300)
            }
        }
    }

    func sendCloudBrowserHangup(baseURL: String, token: String, completion: ((Bool) -> Void)? = nil) {
        cloudQueue.async {
            let cleanBase = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
            let url = cleanBase + "/hangup"
            var resp = CurlHttpResponse()
            let ok = curl_http_request("POST", url, token.isEmpty ? nil : token, "{}", 6, &resp)
            let code = resp.http_status
            curl_http_response_free(&resp)
            DispatchQueue.main.async {
                completion?(ok == 1 && code >= 200 && code < 300)
            }
        }
    }

    func fetchCloudBrowserScreen(baseURL: String, token: String, completion: @escaping (Data?) -> Void) {
        cloudQueue.async {
            let cleanBase = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
            let ts = Int64(Date().timeIntervalSince1970 * 1000.0)
            var url = "\(cleanBase)/screen.jpg?t=\(ts)"
            if !token.isEmpty,
               let esc = token.addingPercentEncoding(withAllowedCharacters: CharacterSet.urlQueryAllowed) {
                url += "&token=\(esc)"
            }
            var resp = CurlHttpResponse()
            let ok = curl_http_request("GET", url, token.isEmpty ? nil : token, nil, 6, &resp)
            var outData: Data? = nil
            if ok == 1 && resp.http_status >= 200 && resp.http_status < 300,
               let ptr = resp.body,
               resp.body_len > 0 {
                outData = Data(bytes: ptr, count: Int(resp.body_len))
            }
            curl_http_response_free(&resp)
            DispatchQueue.main.async {
                completion(outData)
            }
        }
    }

    func sendCloudBrowserInput(baseURL: String, token: String, payload: [String: Any], completion: ((Bool) -> Void)? = nil) {
        cloudQueue.async {
            let cleanBase = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
            let url = cleanBase + "/input"
            var bodyStr: String? = nil
            if let data = try? JSONSerialization.data(withJSONObject: payload, options: []) {
                bodyStr = String(data: data, encoding: .utf8)
            }
            var resp = CurlHttpResponse()
            let ok = curl_http_request("POST", url, token.isEmpty ? nil : token, bodyStr, 6, &resp)
            let code = resp.http_status
            curl_http_response_free(&resp)
            DispatchQueue.main.async {
                completion?(ok == 1 && code >= 200 && code < 300)
            }
        }
    }

    func autoDeployHuggingFaceSpace(
        hfToken: String,
        spaceName: String = "messenger-cloud-call",
        completion: @escaping (Result<(spaceUrl: String, bridgeToken: String), MatrixClientError>) -> Void
    ) {
        let cleanToken = hfToken.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        guard !cleanToken.isEmpty else {
            DispatchQueue.main.async {
                completion(.failure(.apiError(code: "HF_TOKEN", message: "Hugging Face token is required.")))
            }
            return
        }

        cloudQueue.async {
            autoreleasepool {
                func hfJsonRequest(_ method: String, _ url: String, _ body: String?, _ timeout: Int32) -> (ok: Int32, status: Int32, body: String, err: String) {
                    var resp = CurlHttpResponse()
                    let ok: Int32 = method.withCString { mPtr -> Int32 in
                        return url.withCString { uPtr -> Int32 in
                            return cleanToken.withCString { tPtr -> Int32 in
                                if let b = body {
                                    return b.withCString { bPtr -> Int32 in
                                        return curl_http_request(mPtr, uPtr, tPtr, bPtr, timeout, &resp)
                                    }
                                } else {
                                    return curl_http_request(mPtr, uPtr, tPtr, nil, timeout, &resp)
                                }
                            }
                        }
                    }
                    let status = resp.http_status
                    let bodyStr = resp.body.map { String(cString: $0) } ?? ""
                    let errStr = resp.error_msg.map { String(cString: $0) } ?? ""
                    curl_http_response_free(&resp)
                    return (ok, status, bodyStr, errStr)
                }

                // 1. Identify HF username
                let who = hfJsonRequest("GET", "https://huggingface.co/api/whoami-v2", nil, 20)
                guard who.ok == 1 && who.status >= 200 && who.status < 300,
                      let whoJson = SafeJSON.parseObject(who.body),
                      let username = whoJson["name"] as? String,
                      !username.isEmpty else {
                    let msg = who.err.isEmpty ? "HTTP \(who.status): \(who.body)" : who.err
                    DispatchQueue.main.async {
                        completion(.failure(.apiError(code: "HF_AUTH", message: msg)))
                    }
                    return
                }

                // 2. Create Docker Space (409 = already exists, reuse cleanly)
                let createPayload: [String: Any] = [
                    "name": spaceName,
                    "type": "space",
                    "sdk": "docker",
                    "private": false
                ]
                let createBody = SafeJSON.encode(createPayload)
                let createRes = hfJsonRequest("POST", "https://huggingface.co/api/repos/create", createBody, 25)
                if createRes.ok != 1 || (createRes.status != 200 && createRes.status != 201 && createRes.status != 409) {
                    let msg = createRes.err.isEmpty ? "HTTP \(createRes.status): \(createRes.body)" : createRes.err
                    DispatchQueue.main.async {
                        completion(.failure(.apiError(code: "HF_CREATE", message: msg)))
                    }
                    return
                }

                // 3. Provision BRIDGE_TOKEN secret so the Cloud Browser is private to this iPad
                var bridgeToken = SessionStore.shared.loadCloudBrowserToken()
                if bridgeToken.count < 12 {
                    bridgeToken = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(24))
                }
                let secretPayload: [String: Any] = ["key": "BRIDGE_TOKEN", "value": bridgeToken]
                let secretBody = SafeJSON.encode(secretPayload)
                let secretUrl = "https://huggingface.co/api/spaces/\(username)/\(spaceName)/secrets"
                let secRes = hfJsonRequest("POST", secretUrl, secretBody, 15)
                if secRes.ok != 1 || secRes.status < 200 || secRes.status >= 300 {
                    bridgeToken = ""
                }

                // 4. Commit README.md + Dockerfile + server.mjs in one NDJSON batch
                let headerObj: [String: Any] = [
                    "key": "header",
                    "value": ["summary": "Auto-deploy Messenger Cloud Browser", "description": ""]
                ]
                let readmeObj: [String: Any] = [
                    "key": "file",
                    "value": ["path": "README.md", "encoding": "base64", "content": MatrixClient.cloudReadmeB64]
                ]
                let dockerObj: [String: Any] = [
                    "key": "file",
                    "value": ["path": "Dockerfile", "encoding": "base64", "content": MatrixClient.cloudDockerfileB64]
                ]
                let serverObj: [String: Any] = [
                    "key": "file",
                    "value": ["path": "server.mjs", "encoding": "base64", "content": MatrixClient.cloudServerB64]
                ]
                let ndjsonLines: [String] = [
                    SafeJSON.encode(headerObj) ?? "",
                    SafeJSON.encode(readmeObj) ?? "",
                    SafeJSON.encode(dockerObj) ?? "",
                    SafeJSON.encode(serverObj) ?? ""
                ]
                let ndjsonStr = ndjsonLines.joined(separator: "\n") + "\n"
                guard let ndjsonData = ndjsonStr.data(using: .utf8) else {
                    DispatchQueue.main.async {
                        completion(.failure(.invalidJSON))
                    }
                    return
                }

                let commitUrl = "https://huggingface.co/api/spaces/\(username)/\(spaceName)/commit/main"
                var upResp = CurlHttpResponse()
                let upOk: Int32 = commitUrl.withCString { uPtr -> Int32 in
                    return cleanToken.withCString { tPtr -> Int32 in
                        return "application/x-ndjson".withCString { ctPtr -> Int32 in
                            return ndjsonData.withUnsafeBytes { rawBuf -> Int32 in
                                guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else {
                                    return 0
                                }
                                return curl_http_upload_bytes(uPtr, tPtr, ctPtr, base, ndjsonData.count, 60, &upResp)
                            }
                        }
                    }
                }
                let upStatus = upResp.http_status
                let upBody = upResp.body.map { String(cString: $0) } ?? ""
                let upErr = upResp.error_msg.map { String(cString: $0) } ?? ""
                curl_http_response_free(&upResp)

                guard upOk == 1 && upStatus >= 200 && upStatus < 300 else {
                    let msg = upErr.isEmpty ? "HTTP \(upStatus): \(upBody)" : upErr
                    DispatchQueue.main.async {
                        completion(.failure(.apiError(code: "HF_COMMIT", message: msg)))
                    }
                    return
                }

                // 5. Resolve canonical .hf.space URL
                let spaceInfo = hfJsonRequest("GET", "https://huggingface.co/api/spaces/\(username)/\(spaceName)", nil, 15)
                var finalUrl = ""
                if spaceInfo.ok == 1 && spaceInfo.status >= 200 && spaceInfo.status < 300,
                   let infoJson = SafeJSON.parseObject(spaceInfo.body),
                   let sub = infoJson["subdomain"] as? String,
                   !sub.isEmpty {
                    finalUrl = "https://\(sub).hf.space"
                } else {
                    let cleanSub = "\(username)-\(spaceName)"
                        .lowercased()
                        .replacingOccurrences(of: "_", with: "-")
                        .replacingOccurrences(of: ".", with: "-")
                    finalUrl = "https://\(cleanSub).hf.space"
                }

                SessionStore.shared.saveCloudBrowserURL(finalUrl, token: bridgeToken)
                DispatchQueue.main.async {
                    completion(.success((spaceUrl: finalUrl, bridgeToken: bridgeToken)))
                }
            }
        }
    }
}


