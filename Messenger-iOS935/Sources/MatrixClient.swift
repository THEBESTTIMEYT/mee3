import Foundation

// All network traffic flows exclusively through curl_bridge (OpenSSL 3.x + libcurl).
// URLSession is intentionally NOT used because iOS 9.3.5 CFNetwork lacks TLS 1.3
// and modern Cloudflare cipher suites required by https://matrix.beeper.com.
final class MatrixClient {
    static let shared = MatrixClient()

    private let workQueue = DispatchQueue(label: "com.messenger.ios9.matrix_http", qos: .userInitiated)
    private var session: MatrixSession?
    private var roomCache: [String: MatrixRoom] = [:]
    private let cacheLock = NSLock()

    private init() {}

    var currentSession: MatrixSession? {
        return session
    }

    func configure(with newSession: MatrixSession) {
        self.session = newSession
        SessionStore.shared.saveSession(newSession)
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
        timeoutSeconds: Int32 = 35,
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

        workQueue.async {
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

            DispatchQueue.main.async {
                if ok == 0 || curlCode != 0 {
                    completion(.failure(.network(code: curlCode, message: errStr)))
                    return
                }
                if status < 200 || status >= 300 {
                    completion(.failure(.http(status: status, body: bodyStr)))
                    return
                }
                if bodyStr.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines).isEmpty {
                    completion(.success([:]))
                    return
                }
                guard let parsed = SafeJSON.parseObject(bodyStr) else {
                    completion(.failure(.invalidJSON))
                    return
                }
                if let errCode = parsed["errcode"] as? String {
                    let errMsg = (parsed["error"] as? String) ?? errCode
                    completion(.failure(.apiError(code: errCode, message: errMsg)))
                    return
                }
                completion(.success(parsed))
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
                let deviceId = (json["device_id"] as? String) ?? "MESSENGER_IOS9_\(Int(Date().timeIntervalSince1970))"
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

    // MARK: - Sync Loop
    func sync(
        timeoutMs: Int = 15000,
        completion: @escaping (Result<SyncBatchResult, MatrixClientError>) -> Void
    ) {
        var query: [String: String] = [
            "timeout": "\(timeoutMs)"
        ]
        if let since = SessionStore.shared.loadNextBatch(), !since.isEmpty {
            query["since"] = since
        } else {
            let initialFilter: [String: Any] = [
                "room": [
                    "timeline": ["limit": 30],
                    "state": ["lazy_load_members": true]
                ]
            ]
            if let filterStr = SafeJSON.encode(initialFilter) {
                query["filter"] = filterStr
            }
        }

        let curlTimeout = Int32((timeoutMs / 1000) + 25)
        performRequest(
            method: "GET",
            path: "/_matrix/client/v3/sync",
            query: query,
            timeoutSeconds: curlTimeout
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
                        lastMessagePreview: "",
                        lastTimestampMs: 0,
                        unreadCount: 0,
                        isEncrypted: false,
                        encryptionAlgorithm: nil,
                        bridgeLabel: strongSelf.detectBridgeLabel(roomId: roomId, roomDict: roomDict),
                        messages: [],
                        memberNames: [:]
                    )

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
                        strongSelf.applyTimelineEvents(timelineEvents, to: &room, myUserId: myUserId)
                    }

                    strongSelf.roomCache[roomId] = room
                }

                let sortedRooms = strongSelf.roomCache.values.sorted { lhs, rhs in
                    return lhs.lastTimestampMs > rhs.lastTimestampMs
                }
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
        let sorted = roomCache.values.sorted { lhs, rhs in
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

    private func applyStateEvents(_ events: [[String: Any]], to room: inout MatrixRoom) {
        for ev in events {
            let type = (ev["type"] as? String) ?? ""
            let content = (ev["content"] as? [String: Any]) ?? [:]
            if type == "m.room.name" {
                if let name = content["name"] as? String, !name.isEmpty {
                    room.displayName = name
                }
            } else if type == "m.room.encryption" {
                room.isEncrypted = true
                room.encryptionAlgorithm = content["algorithm"] as? String
            } else if type == "m.room.member" {
                let stateKey = (ev["state_key"] as? String) ?? ""
                if let displayName = content["displayname"] as? String, !displayName.isEmpty {
                    room.memberNames[stateKey] = displayName
                    if room.displayName == room.roomId && stateKey != (self.session?.userId ?? "") {
                        room.displayName = displayName
                    }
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
            }
        }

        room.messages.sort { lhs, rhs in
            return lhs.timestampMs < rhs.timestampMs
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

    func queryDeviceKeys(userIds: [String], completion: @escaping (Result<[DeviceKeyInfo], MatrixClientError>) -> Void) {
        var deviceKeysReq = [String: Any]()
        for uid in userIds {
            deviceKeysReq[uid] = [String]()
        }
        let payload: [String: Any] = [
            "device_keys": deviceKeysReq
        ]
        guard let body = SafeJSON.encode(payload) else {
            completion(.failure(.invalidJSON))
            return
        }
        performRequest(method: "POST", path: "/_matrix/client/v3/keys/query", bodyJSON: body) { result in
            switch result {
            case .failure(let err):
                completion(.failure(err))
            case .success(let json):
                var devices = [DeviceKeyInfo]()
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
                        }
                    }
                }
                completion(.success(devices))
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
            "one_time_keys": claimMap
        ]
        guard let body = SafeJSON.encode(payload) else {
            completion(.failure(.invalidJSON))
            return
        }
        performRequest(method: "POST", path: "/_matrix/client/v3/keys/claim", bodyJSON: body) { result in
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
            completion: completion
        )
    }
}
