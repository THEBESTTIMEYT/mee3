import Foundation

// Full inbound AND outbound E2EE engine backed by C bridges:
// - olm_bridge.c (libolm v3.2.15)
// - crypto_4s.c (OpenSSL 3.x HKDF-SHA256 + Base58 + AES-256-CTR + Curve25519 backup decrypt)
final class E2EEManager {
    static let shared = E2EEManager()

    private let defaults = UserDefaults.standard
    private let accountPickleKey = "com.messenger.ios9.olm_account_pickle"
    private let picklePassphrase = "messenger_ios935_local_device_key"
    private let inboundSessionsKey = "com.messenger.ios9.megolm_inbound_sessions"
    private let sharedDevicesKey = "com.messenger.ios9.megolm_shared_devices"
    private let uploadedKeysFlag = "com.messenger.ios9.device_keys_uploaded"
    private let uploadedKeysIdentityKey = "com.messenger.ios9.uploaded_keys_identity"
    private let crossSignedIdentityKey = "com.messenger.ios9.cross_signed_identity"

    private var activeSession: MatrixSession?
    private var accountHandle: UnsafeMutableRawPointer?
    private var identityCurve25519: String = ""
    private var identityEd25519: String = ""

    // In-memory cache of inbound Megolm sessions keyed by "roomId|sessionId"
    private var inboundSessions: [String: String] = [:]
    // Outbound Megolm session pickles keyed by roomId
    private var outboundSessions: [String: UnsafeMutableRawPointer] = [:]
    // Track devices that already received the active outbound session for a room
    private var sharedDevicesByRoom: [String: Set<String>] = [:]
    // Track outbound 1:1 Olm session pickles keyed by recipient curve25519 key
    private var olmSessionsByCurve: [String: UnsafeMutableRawPointer] = [:]

    private let lock = NSLock()
    private var lastTrustStatus: String = "init"

    private init() {}

    func deviceTrustSummary() -> String {
        lock.lock()
        let devId = activeSession?.deviceId ?? "none"
        let shortDev = devId.count > 8 ? String(devId.prefix(8)) : devId
        let status = lastTrustStatus
        lock.unlock()
        return "E2EE · dev:\(shortDev) · \(status)"
    }

    private func setTrustStatus(_ status: String) {
        lock.lock()
        lastTrustStatus = status
        lock.unlock()
    }

    func bootstrap(for session: MatrixSession) {
        lock.lock()
        self.activeSession = session
        loadOrCreateAccount()
        loadInboundSessionsFromDisk()
        lock.unlock()

        uploadKeysIfNeeded(forceOneTimeKeys: false)
    }

    func resetAll() {
        lock.lock()
        if let acct = accountHandle {
            olm_bridge_account_free(acct)
            accountHandle = nil
        }
        for (_, sess) in outboundSessions {
            olm_bridge_outbound_group_free(sess)
        }
        outboundSessions.removeAll()
        for (_, olmSess) in olmSessionsByCurve {
            olm_bridge_olm_session_free(olmSess)
        }
        olmSessionsByCurve.removeAll()
        inboundSessions.removeAll()
        sharedDevicesByRoom.removeAll()
        activeSession = nil
        defaults.removeObject(forKey: accountPickleKey)
        defaults.removeObject(forKey: inboundSessionsKey)
        defaults.removeObject(forKey: sharedDevicesKey)
        defaults.removeObject(forKey: uploadedKeysFlag)
        defaults.removeObject(forKey: uploadedKeysIdentityKey)
        defaults.removeObject(forKey: crossSignedIdentityKey)
        defaults.synchronize()
        lock.unlock()
    }

    func saveState() {
        lock.lock()
        persistAccountLocked()
        defaults.set(inboundSessions, forKey: inboundSessionsKey)
        defaults.synchronize()
        lock.unlock()
    }

    private func loadOrCreateAccount() {
        if let savedPickle = defaults.string(forKey: accountPickleKey), !savedPickle.isEmpty {
            let restored = savedPickle.withCString { picklePtr in
                picklePassphrase.withCString { passPtr in
                    olm_bridge_account_unpickle(picklePtr, passPtr)
                }
            }
            if let validAcct = restored {
                accountHandle = validAcct
                readIdentityKeysLocked()
                return
            }
        }
        accountHandle = olm_bridge_account_create()
        readIdentityKeysLocked()
        persistAccountLocked()
    }

    private func readIdentityKeysLocked() {
        guard let acct = accountHandle else {
            return
        }
        if let keysCStr = olm_bridge_account_identity_keys(acct) {
            let keysJSON = String(cString: keysCStr)
            olm_bridge_free_string(keysCStr)
            if let dict = SafeJSON.parseObject(keysJSON) {
                identityCurve25519 = (dict["curve25519"] as? String) ?? ""
                identityEd25519 = (dict["ed25519"] as? String) ?? ""
            }
        }
    }

    private func persistAccountLocked() {
        guard let acct = accountHandle else {
            return
        }
        if let pickled = picklePassphrase.withCString({ passPtr in
            olm_bridge_account_pickle(acct, passPtr)
        }) {
            let pickleStr = String(cString: pickled)
            olm_bridge_free_string(pickled)
            defaults.set(pickleStr, forKey: accountPickleKey)
        }
    }

    private func loadInboundSessionsFromDisk() {
        if let saved = defaults.dictionary(forKey: inboundSessionsKey) as? [String: String] {
            inboundSessions = saved
        }
    }

    private func currentIdentityTagLocked(_ session: MatrixSession) -> String {
        return "\(session.userId)|\(session.deviceId)|\(identityEd25519)"
    }

    private func unsignedDeviceKeysLocked(session: MatrixSession) -> [String: Any] {
        return [
            "user_id": session.userId,
            "device_id": session.deviceId,
            "algorithms": ["m.olm.v1.curve25519-aes-sha2", "m.megolm.v1.aes-sha2"],
            "keys": [
                "curve25519:\(session.deviceId)": identityCurve25519,
                "ed25519:\(session.deviceId)": identityEd25519
            ]
        ]
    }

    private func resetOutboundSessionsLocked() {
        for (_, sess) in outboundSessions {
            olm_bridge_outbound_group_free(sess)
        }
        outboundSessions.removeAll()
        sharedDevicesByRoom.removeAll()
    }

    // MARK: - Device Identity & One-Time Key Upload
    func uploadKeysIfNeeded(
        forceOneTimeKeys: Bool,
        forceDeviceKeys: Bool = false,
        completion: ((Result<Void, MatrixClientError>) -> Void)? = nil
    ) {
        lock.lock()
        guard let session = activeSession,
              let _ = accountHandle,
              !identityCurve25519.isEmpty,
              !identityEd25519.isEmpty else {
            lock.unlock()
            completion?(.failure(.notAuthenticated))
            return
        }

        let identityTag = currentIdentityTagLocked(session)
        let savedTag = defaults.string(forKey: uploadedKeysIdentityKey) ?? ""
        let alreadyUploaded = defaults.bool(forKey: uploadedKeysFlag) && savedTag == identityTag
        let needDeviceKeys = !alreadyUploaded || forceDeviceKeys
        let needOTKs = needDeviceKeys || forceOneTimeKeys

        var deviceOnlyPayload: [String: Any]? = nil
        if needDeviceKeys {
            var deviceKeys = unsignedDeviceKeysLocked(session: session)
            let canonical = CanonicalJSON.stringify(deviceKeys)
            if let sig = signWithAccountLocked(canonical) {
                deviceKeys["signatures"] = [
                    session.userId: [
                        "ed25519:\(session.deviceId)": sig
                    ]
                ]
                deviceOnlyPayload = ["device_keys": deviceKeys]
            }
        }
        lock.unlock()

        let finalizeAfterUploads: () -> Void = { [weak self] in
            guard let strongSelf = self else {
                completion?(.failure(.notAuthenticated))
                return
            }
            if let savedRecovery = SessionStore.shared.loadRecoveryKey(),
               !savedRecovery.isEmpty,
               strongSelf.defaults.string(forKey: strongSelf.crossSignedIdentityKey) != identityTag {
                strongSelf.crossSignCurrentDevice(recoveryKeyInput: savedRecovery) { csRes in
                    switch csRes {
                    case .failure(let csErr):
                        completion?(.failure(csErr))
                    case .success:
                        completion?(.success(()))
                    }
                }
            } else {
                if strongSelf.defaults.string(forKey: strongSelf.crossSignedIdentityKey) == identityTag {
                    strongSelf.setTrustStatus("cross_signed")
                }
                completion?(.success(()))
            }
        }

        let uploadOTKsIfNeeded: () -> Void = { [weak self] in
            guard let strongSelf = self else {
                completion?(.failure(.notAuthenticated))
                return
            }
            if !needOTKs {
                finalizeAfterUploads()
                return
            }
            strongSelf.uploadOneTimeKeysWithRetry(attemptsRemaining: 2) { otkRes in
                // Even if OTK replenishment hits a transient collision, device_keys is already published.
                if case .failure(let err) = otkRes, strongSelf.defaults.string(forKey: strongSelf.crossSignedIdentityKey) != identityTag {
                    strongSelf.setTrustStatus("otk_warn: \(err.readableMessage)")
                }
                finalizeAfterUploads()
            }
        }

        if let devPayload = deviceOnlyPayload {
            MatrixClient.shared.uploadDeviceAndOneTimeKeys(payload: devPayload) { [weak self] result in
                guard let strongSelf = self else {
                    completion?(.failure(.notAuthenticated))
                    return
                }
                switch result {
                case .failure(let err):
                    strongSelf.setTrustStatus("key_upload_err: \(err.readableMessage)")
                    completion?(.failure(err))
                case .success:
                    strongSelf.lock.lock()
                    strongSelf.defaults.set(true, forKey: strongSelf.uploadedKeysFlag)
                    strongSelf.defaults.set(identityTag, forKey: strongSelf.uploadedKeysIdentityKey)
                    strongSelf.defaults.synchronize()
                    strongSelf.lastTrustStatus = "keys_uploaded"
                    strongSelf.resetOutboundSessionsLocked()
                    strongSelf.lock.unlock()
                    uploadOTKsIfNeeded()
                }
            }
        } else {
            uploadOTKsIfNeeded()
        }
    }

    private func buildSignedOneTimeKeysLocked(session: MatrixSession, count: Int32) -> [String: Any] {
        guard let acct = accountHandle else {
            return [:]
        }
        olm_bridge_account_generate_otks(acct, count)
        var signedOTKs = [String: Any]()
        if let otkCStr = olm_bridge_account_one_time_keys(acct) {
            let otkJSON = String(cString: otkCStr)
            olm_bridge_free_string(otkCStr)
            if let parsed = SafeJSON.parseObject(otkJSON),
               let curveMap = parsed["curve25519"] as? [String: String] {
                for (keyId, keyVal) in curveMap {
                    var entry: [String: Any] = ["key": keyVal]
                    let canonicalEntry = CanonicalJSON.stringify(entry)
                    if let sig = signWithAccountLocked(canonicalEntry) {
                        entry["signatures"] = [
                            session.userId: [
                                "ed25519:\(session.deviceId)": sig
                            ]
                        ]
                        signedOTKs["signed_curve25519:\(keyId)"] = entry
                    }
                }
            }
        }
        persistAccountLocked()
        return signedOTKs
    }

    private func uploadOneTimeKeysWithRetry(
        attemptsRemaining: Int,
        completion: @escaping (Result<Void, MatrixClientError>) -> Void
    ) {
        lock.lock()
        guard let session = activeSession, let acct = accountHandle else {
            lock.unlock()
            completion(.failure(.notAuthenticated))
            return
        }
        let signedOTKs = buildSignedOneTimeKeysLocked(session: session, count: 25)
        lock.unlock()

        if signedOTKs.isEmpty {
            completion(.success(()))
            return
        }

        MatrixClient.shared.uploadDeviceAndOneTimeKeys(payload: ["one_time_keys": signedOTKs]) { [weak self] result in
            guard let strongSelf = self else {
                completion(.failure(.notAuthenticated))
                return
            }
            switch result {
            case .success:
                strongSelf.lock.lock()
                if let activeAcct = strongSelf.accountHandle {
                    olm_bridge_account_mark_keys_published(activeAcct)
                    strongSelf.persistAccountLocked()
                }
                strongSelf.lock.unlock()
                completion(.success(()))
            case .failure(let err):
                // If an old install already published low OTK key IDs (e.g. AAAAAQ) for this device_id,
                // advance past them and retry once with higher key IDs.
                if attemptsRemaining > 1 {
                    strongSelf.lock.lock()
                    if let activeAcct = strongSelf.accountHandle {
                        olm_bridge_account_generate_otks(activeAcct, 50)
                        olm_bridge_account_mark_keys_published(activeAcct)
                        strongSelf.persistAccountLocked()
                    }
                    strongSelf.lock.unlock()
                    strongSelf.uploadOneTimeKeysWithRetry(attemptsRemaining: attemptsRemaining - 1, completion: completion)
                } else {
                    _ = acct
                    completion(.failure(err))
                }
            }
        }
    }

    // MARK: - Matrix Cross-Signing via 4S Recovery Key
    func crossSignCurrentDevice(
        recoveryKeyInput: String,
        completion: @escaping (Result<Bool, MatrixClientError>) -> Void
    ) {
        let cleaned = recoveryKeyInput.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            completion(.success(false))
            return
        }

        lock.lock()
        guard let session = activeSession,
              !identityCurve25519.isEmpty,
              !identityEd25519.isEmpty else {
            lock.unlock()
            completion(.failure(.notAuthenticated))
            return
        }
        let identityTag = currentIdentityTagLocked(session)
        lock.unlock()

        var raw4SKey = [UInt8](repeating: 0, count: 32)
        let decodeOK = cleaned.withCString { keyCStr in
            raw4SKey.withUnsafeMutableBufferPointer { bufPtr in
                crypto_4s_decode_recovery_key(keyCStr, bufPtr.baseAddress, 32)
            }
        }
        if decodeOK != 1 {
            setTrustStatus("cs_bad_4s")
            completion(.failure(.crypto(message: "Invalid Base58 Recovery Key.")))
            return
        }

        MatrixClient.shared.fetchAccountData(type: "m.cross_signing.self_signing") { [weak self] accountResult in
            guard let strongSelf = self else {
                completion(.failure(.notAuthenticated))
                return
            }
            switch accountResult {
            case .failure(let err):
                strongSelf.setTrustStatus("cs_fetch_err: \(err.readableMessage)")
                completion(.failure(err))
            case .success(let secretData):
                guard let encryptedMap = secretData["encrypted"] as? [String: Any], !encryptedMap.isEmpty else {
                    strongSelf.setTrustStatus("cs_no_secret")
                    completion(.success(false))
                    return
                }

                var decryptedSeed: String? = nil
                for (_, rawEntry) in encryptedMap {
                    guard let entryObj = rawEntry as? [String: Any],
                          let ivB64 = entryObj["iv"] as? String,
                          let ciphertextB64 = entryObj["ciphertext"] as? String,
                          let macB64 = entryObj["mac"] as? String else {
                        continue
                    }
                    let seedPtr: UnsafeMutablePointer<CChar>? = raw4SKey.withUnsafeBufferPointer { keyBuf -> UnsafeMutablePointer<CChar>? in
                        ivB64.withCString { ivPtr -> UnsafeMutablePointer<CChar>? in
                            ciphertextB64.withCString { ctPtr -> UnsafeMutablePointer<CChar>? in
                                macB64.withCString { macPtr -> UnsafeMutablePointer<CChar>? in
                                    return crypto_4s_decrypt_secret(
                                        keyBuf.baseAddress,
                                        "m.cross_signing.self_signing",
                                        ivPtr,
                                        ctPtr,
                                        macPtr
                                    )
                                }
                            }
                        }
                    }
                    if let validPtr = seedPtr {
                        decryptedSeed = String(cString: validPtr).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
                        crypto_4s_free_string(validPtr)
                        break
                    }
                }

                guard let selfSigningSeedB64 = decryptedSeed, !selfSigningSeedB64.isEmpty else {
                    strongSelf.setTrustStatus("cs_decrypt_fail")
                    completion(.failure(.crypto(message: "Could not decrypt m.cross_signing.self_signing with saved 4S key.")))
                    return
                }

                strongSelf.lock.lock()
                var deviceKeys = strongSelf.unsignedDeviceKeysLocked(session: session)
                let canonical = CanonicalJSON.stringify(deviceKeys)
                let selfSig = strongSelf.signWithAccountLocked(canonical)
                strongSelf.lock.unlock()

                var pubPtr: UnsafeMutablePointer<CChar>? = nil
                let crossSigPtr: UnsafeMutablePointer<CChar>? = selfSigningSeedB64.withCString { seedPtr in
                    canonical.withCString { msgPtr in
                        crypto_4s_ed25519_sign_b64(seedPtr, msgPtr, &pubPtr)
                    }
                }
                guard let validCrossSigPtr = crossSigPtr, let validPubPtr = pubPtr else {
                    if let p = pubPtr {
                        crypto_4s_free_string(p)
                    }
                    if let s = crossSigPtr {
                        crypto_4s_free_string(s)
                    }
                    strongSelf.setTrustStatus("cs_sign_fail")
                    completion(.failure(.crypto(message: "Failed to sign device with self-signing key (invalid Ed25519 seed).")))
                    return
                }
                let crossSig = String(cString: validCrossSigPtr)
                let selfSigningPub = String(cString: validPubPtr)
                crypto_4s_free_string(validCrossSigPtr)
                crypto_4s_free_string(validPubPtr)

                var sigMap = [String: String]()
                if let validSelfSig = selfSig {
                    sigMap["ed25519:\(session.deviceId)"] = validSelfSig
                }
                sigMap["ed25519:\(selfSigningPub)"] = crossSig
                deviceKeys["signatures"] = [session.userId: sigMap]

                let uploadPayload: [String: Any] = [
                    session.userId: [
                        session.deviceId: deviceKeys
                    ]
                ]
                MatrixClient.shared.uploadKeySignatures(payload: uploadPayload) { uploadResult in
                    switch uploadResult {
                    case .failure(let err):
                        strongSelf.setTrustStatus("cs_sig_err: \(err.readableMessage)")
                        completion(.failure(err))
                    case .success:
                        let expectedKeyId = "ed25519:\(selfSigningPub)"
                        MatrixClient.shared.queryDeviceKeysWithTrust(userIds: [session.userId]) { verifyRes in
                            switch verifyRes {
                            case .failure(let qErr):
                                strongSelf.setTrustStatus("cs_verify_err: \(qErr.readableMessage)")
                                completion(.failure(qErr))
                            case .success(let trust):
                                let sigs = trust.signatureKeysByDevice["\(session.userId)|\(session.deviceId)"] ?? []
                                if !trust.selfSigningKeyIds.isEmpty && !trust.selfSigningKeyIds.contains(expectedKeyId) {
                                    let srvShort = trust.selfSigningKeyIds.joined(separator: ",")
                                    strongSelf.setTrustStatus("cs_key_mismatch")
                                    completion(.failure(.crypto(message: "Self-signing key mismatch: derived \(expectedKeyId), server has \(srvShort)")))
                                    return
                                }
                                if !sigs.contains(expectedKeyId) {
                                    strongSelf.setTrustStatus("cs_not_stored")
                                    completion(.failure(.crypto(message: "Server did not store cross-signing signature \(expectedKeyId) for device \(session.deviceId) (sigs: \(sigs.joined(separator: ","))).")))
                                    return
                                }
                                strongSelf.lock.lock()
                                strongSelf.defaults.set(identityTag, forKey: strongSelf.crossSignedIdentityKey)
                                strongSelf.defaults.synchronize()
                                strongSelf.lastTrustStatus = "cross_signed"
                                strongSelf.resetOutboundSessionsLocked()
                                strongSelf.lock.unlock()
                                completion(.success(true))
                            }
                        }
                    }
                }
            }
        }
    }

    private func signWithAccountLocked(_ message: String) -> String? {
        guard let acct = accountHandle else {
            return nil
        }
        return message.withCString { msgPtr -> String? in
            guard let sigPtr = olm_bridge_account_sign(acct, msgPtr) else {
                return nil
            }
            let sig = String(cString: sigPtr)
            olm_bridge_free_string(sigPtr)
            return sig
        }
    }

    // MARK: - Inbound to_device Processing (m.room_key)
    func processToDeviceEvents(_ events: [[String: Any]]) {
        lock.lock()
        guard let acct = accountHandle else {
            lock.unlock()
            return
        }
        var imported = 0
        for ev in events {
            let type = (ev["type"] as? String) ?? ""
            if type != "m.room.encrypted" {
                continue
            }
            guard let content = ev["content"] as? [String: Any],
                  let algorithm = content["algorithm"] as? String,
                  algorithm == "m.olm.v1.curve25519-aes-sha2",
                  let senderKey = content["sender_key"] as? String,
                  let cipherMap = content["ciphertext"] as? [String: Any],
                  let myEntry = cipherMap[identityCurve25519] as? [String: Any],
                  let msgTypeNum = myEntry["type"] as? NSNumber,
                  let body = myEntry["body"] as? String else {
                continue
            }

            let plaintextPtr: UnsafeMutablePointer<CChar>? = senderKey.withCString { senderPtr in
                body.withCString { bodyPtr in
                    olm_bridge_decrypt_olm(acct, senderPtr, msgTypeNum.int32Value, bodyPtr)
                }
            }

            guard let validPtr = plaintextPtr else {
                continue
            }
            let decryptedStr = String(cString: validPtr)
            olm_bridge_free_string(validPtr)

            guard let decryptedObj = SafeJSON.parseObject(decryptedStr),
                  let innerType = decryptedObj["type"] as? String,
                  innerType == "m.room_key",
                  let innerContent = decryptedObj["content"] as? [String: Any],
                  let roomId = innerContent["room_id"] as? String,
                  let sessionId = innerContent["session_id"] as? String,
                  let sessionKey = innerContent["session_key"] as? String else {
                continue
            }

            let cacheKey = "\(roomId)|\(sessionId)"
            inboundSessions[cacheKey] = sessionKey
            imported += 1
        }
        if imported > 0 {
            persistAccountLocked()
            defaults.set(inboundSessions, forKey: inboundSessionsKey)
            defaults.synchronize()
        }
        lock.unlock()
    }

    // MARK: - Inbound Megolm Decryption
    func decryptMegolmEvent(roomId: String, event: [String: Any]) -> [String: Any]? {
        guard let content = event["content"] as? [String: Any],
              let algorithm = content["algorithm"] as? String,
              algorithm == "m.megolm.v1.aes-sha2",
              let sessionId = content["session_id"] as? String,
              let ciphertext = content["ciphertext"] as? String else {
            return nil
        }

        lock.lock()
        let sessionKey = inboundSessions["\(roomId)|\(sessionId)"]
        lock.unlock()

        guard let validKey = sessionKey else {
            return nil
        }

        let decryptedPtr: UnsafeMutablePointer<CChar>? = validKey.withCString { keyPtr in
            ciphertext.withCString { ctPtr in
                olm_bridge_decrypt_megolm(keyPtr, ctPtr)
            }
        }
        guard let validPtr = decryptedPtr else {
            return nil
        }
        let jsonStr = String(cString: validPtr)
        olm_bridge_free_string(validPtr)
        return SafeJSON.parseObject(jsonStr)
    }

    func cachedKeyCount() -> Int {
        lock.lock()
        let count = inboundSessions.count
        lock.unlock()
        return count
    }

    // MARK: - 4S Recovery Key Import & Megolm Backup Decryption
    func importRecoveryKey(
        _ recoveryKeyInput: String,
        completion: @escaping (Result<Int, MatrixClientError>) -> Void
    ) {
        let cleaned = recoveryKeyInput.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            completion(.failure(.crypto(message: "Recovery Key cannot be empty.")))
            return
        }

        // Persist immediately so reopening the 4S Key screen never loses what the user pasted.
        SessionStore.shared.saveRecoveryKey(cleaned)

        // Step 1: Decode Beeper's 48-char Base58 Recovery Key (EsTD ...) to 32-byte raw 4S key.
        var raw4SKey = [UInt8](repeating: 0, count: 32)
        let decodeOK = cleaned.withCString { keyCStr in
            raw4SKey.withUnsafeMutableBufferPointer { bufPtr in
                crypto_4s_decode_recovery_key(keyCStr, bufPtr.baseAddress, 32)
            }
        }
        if decodeOK != 1 {
            completion(.failure(.crypto(message: "Invalid Base58 Recovery Key (check EsTD prefix & checksum).")))
            return
        }

        // Step 2: Fetch m.megolm_backup.v1 encrypted secret from Matrix account_data.
        MatrixClient.shared.fetchAccountData(type: "m.megolm_backup.v1") { [weak self] accountResult in
            guard let strongSelf = self else {
                return
            }
            switch accountResult {
            case .failure(let err):
                completion(.failure(err))
            case .success(let secretData):
                guard let encryptedMap = secretData["encrypted"] as? [String: Any], !encryptedMap.isEmpty else {
                    completion(.failure(.crypto(message: "Missing m.megolm_backup.v1 secret in account data.")))
                    return
                }

                // Step 3: Decrypt m.megolm_backup.v1 private curve25519 key via OpenSSL HKDF-SHA256 + AES-256-CTR + HMAC-SHA256.
                // Try every key entry in encryptedMap in case the account holds older 4S key IDs.
                var decryptedPrivKey: String? = nil
                for (_, rawEntry) in encryptedMap {
                    guard let entryObj = rawEntry as? [String: Any],
                          let ivB64 = entryObj["iv"] as? String,
                          let ciphertextB64 = entryObj["ciphertext"] as? String,
                          let macB64 = entryObj["mac"] as? String else {
                        continue
                    }
                    let privKeyPtr: UnsafeMutablePointer<CChar>? = raw4SKey.withUnsafeBufferPointer { keyBuf -> UnsafeMutablePointer<CChar>? in
                        ivB64.withCString { ivPtr -> UnsafeMutablePointer<CChar>? in
                            ciphertextB64.withCString { ctPtr -> UnsafeMutablePointer<CChar>? in
                                macB64.withCString { macPtr -> UnsafeMutablePointer<CChar>? in
                                    return crypto_4s_decrypt_secret(
                                        keyBuf.baseAddress,
                                        "m.megolm_backup.v1",
                                        ivPtr,
                                        ctPtr,
                                        macPtr
                                    )
                                }
                            }
                        }
                    }
                    if let validPrivPtr = privKeyPtr {
                        decryptedPrivKey = String(cString: validPrivPtr).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
                        crypto_4s_free_string(validPrivPtr)
                        break
                    }
                }

                guard let backupPrivKeyB64 = decryptedPrivKey, !backupPrivKeyB64.isEmpty else {
                    completion(.failure(.crypto(message: "4S HMAC verification failed. Wrong Recovery Key.")))
                    return
                }

                // Step 4: Fetch latest room_keys backup version & encrypted Megolm sessions.
                MatrixClient.shared.fetchRoomKeyBackupVersion { versionResult in
                    switch versionResult {
                    case .failure(let err):
                        completion(.failure(err))
                    case .success(let versionObj):
                        guard let version = versionObj["version"] as? String else {
                            completion(.failure(.crypto(message: "No Megolm backup version found.")))
                            return
                        }
                        let backupAlg = (versionObj["algorithm"] as? String) ?? "unknown"
                        MatrixClient.shared.fetchRoomKeys(version: version) { keysResult in
                            switch keysResult {
                            case .failure(let err):
                                completion(.failure(err))
                            case .success(let keysObj):
                                let summary = strongSelf.decryptAndStoreBackupKeys(
                                    backupPrivKeyB64: backupPrivKeyB64,
                                    backupResponse: keysObj
                                )
                                // Ensure device keys are published and cross-signed with m.cross_signing.self_signing.
                                strongSelf.uploadKeysIfNeeded(forceOneTimeKeys: false, forceDeviceKeys: false) { trustRes in
                                    if summary.imported == 0 && summary.total > 0 {
                                        completion(.failure(.crypto(message: "Found \(summary.total) backed-up keys but could not decrypt them (\(backupAlg), err: \(summary.firstError)).")))
                                    } else if case .failure(let trustErr) = trustRes {
                                        completion(.failure(.crypto(message: "Imported \(summary.imported) room keys, but device cross-signing failed: \(trustErr.readableMessage)")))
                                    } else {
                                        completion(.success(summary.imported))
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func describeBackupStage(_ code: Int32) -> String {
        switch code {
        case 1: return "null_arg"
        case 2: return "priv_b64"
        case 3: return "eph_b64"
        case 4: return "ct_b64"
        case 5: return "mac_b64"
        case 6: return "x25519_key"
        case 7: return "x25519_derive"
        case 8: return "hkdf"
        case 9: return "params"
        case 10: return "mac_mismatch"
        case 11: return "aes_cbc"
        default: return "stage_\(code)"
        }
    }

    private func decryptAndStoreBackupKeys(backupPrivKeyB64: String, backupResponse: [String: Any]) -> (imported: Int, total: Int, firstError: String) {
        guard let roomsMap = backupResponse["rooms"] as? [String: Any] else {
            return (0, 0, "no_rooms")
        }
        var imported = 0
        var total = 0
        var firstError = "none"
        lock.lock()
        for (roomId, rawRoom) in roomsMap {
            guard let roomObj = rawRoom as? [String: Any],
                  let sessionsMap = roomObj["sessions"] as? [String: Any] else {
                continue
            }
            for (sessionId, rawSess) in sessionsMap {
                total += 1
                guard let sessObj = rawSess as? [String: Any],
                      let sessionData = sessObj["session_data"] as? [String: Any],
                      let ephemeral = sessionData["ephemeral"] as? String,
                      let ciphertext = sessionData["ciphertext"] as? String,
                      let mac = sessionData["mac"] as? String else {
                    if firstError == "none" {
                        firstError = "missing_fields"
                    }
                    continue
                }

                var stageErr: Int32 = 0
                let plainPtr: UnsafeMutablePointer<CChar>? = backupPrivKeyB64.withCString { privPtr -> UnsafeMutablePointer<CChar>? in
                    ephemeral.withCString { ephPtr -> UnsafeMutablePointer<CChar>? in
                        ciphertext.withCString { ctPtr -> UnsafeMutablePointer<CChar>? in
                            mac.withCString { macPtr -> UnsafeMutablePointer<CChar>? in
                                return crypto_4s_decrypt_backup_session_diag(privPtr, ephPtr, ctPtr, macPtr, &stageErr)
                            }
                        }
                    }
                }
                guard let validPlain = plainPtr else {
                    if firstError == "none" {
                        firstError = describeBackupStage(stageErr)
                    }
                    continue
                }
                let plainStr = String(cString: validPlain)
                crypto_4s_free_string(validPlain)

                guard let parsed = SafeJSON.parseObject(plainStr),
                      let sessionKey = parsed["session_key"] as? String,
                      !sessionKey.isEmpty else {
                    if firstError == "none" {
                        firstError = "json_parse"
                    }
                    continue
                }
                inboundSessions["\(roomId)|\(sessionId)"] = sessionKey
                imported += 1
            }
        }
        defaults.set(inboundSessions, forKey: inboundSessionsKey)
        defaults.synchronize()
        lock.unlock()
        return (imported, total, firstError)
    }

    // MARK: - Matrix Encrypted Media Attachments (AES-256-CTR v2)
    func encryptAttachmentData(_ plaintext: Data) -> (ciphertext: Data, fileDict: [String: Any])? {
        guard !plaintext.isEmpty else {
            return nil
        }
        var ctPtr: UnsafeMutablePointer<UInt8>? = nil
        var ctLen: Int = 0
        var keyPtr: UnsafeMutablePointer<CChar>? = nil
        var ivPtr: UnsafeMutablePointer<CChar>? = nil
        var shaPtr: UnsafeMutablePointer<CChar>? = nil

        let ok: Int32 = plaintext.withUnsafeBytes { rawBuf -> Int32 in
            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else {
                return 0
            }
            return crypto_4s_encrypt_attachment(
                base,
                plaintext.count,
                &ctPtr,
                &ctLen,
                &keyPtr,
                &ivPtr,
                &shaPtr
            )
        }
        guard ok == 1,
              let validCt = ctPtr,
              let validKey = keyPtr,
              let validIv = ivPtr,
              let validSha = shaPtr else {
            if let p = ctPtr { crypto_4s_free_bytes(p) }
            if let k = keyPtr { crypto_4s_free_string(k) }
            if let i = ivPtr { crypto_4s_free_string(i) }
            if let s = shaPtr { crypto_4s_free_string(s) }
            return nil
        }

        let cipherData = Data(bytes: validCt, count: ctLen)
        let keyStr = String(cString: validKey)
        let ivStr = String(cString: validIv)
        let shaStr = String(cString: validSha)
        crypto_4s_free_bytes(validCt)
        crypto_4s_free_string(validKey)
        crypto_4s_free_string(validIv)
        crypto_4s_free_string(validSha)

        let fileDict: [String: Any] = [
            "v": "v2",
            "key": [
                "kty": "oct",
                "key_ops": ["encrypt", "decrypt"],
                "alg": "A256CTR",
                "k": keyStr,
                "ext": true
            ],
            "iv": ivStr,
            "hashes": [
                "sha256": shaStr
            ]
        ]
        return (cipherData, fileDict)
    }

    func decryptAttachmentData(_ ciphertext: Data, fileInfo: [String: Any]) -> Data? {
        guard let keyObj = fileInfo["key"] as? [String: Any],
              let keyB64Url = keyObj["k"] as? String,
              let ivB64 = fileInfo["iv"] as? String else {
            return nil
        }
        let hashes = fileInfo["hashes"] as? [String: Any]
        let expectedSha = (hashes?["sha256"] as? String) ?? ""

        var ptPtr: UnsafeMutablePointer<UInt8>? = nil
        var ptLen: Int = 0
        let ok: Int32 = ciphertext.withUnsafeBytes { rawBuf -> Int32 in
            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else {
                return 0
            }
            return keyB64Url.withCString { kPtr in
                ivB64.withCString { iPtr in
                    expectedSha.withCString { sPtr in
                        return crypto_4s_decrypt_attachment(
                            base,
                            ciphertext.count,
                            kPtr,
                            iPtr,
                            expectedSha.isEmpty ? nil : sPtr,
                            &ptPtr,
                            &ptLen
                        )
                    }
                }
            }
        }
        guard ok == 1, let validPt = ptPtr else {
            if let p = ptPtr { crypto_4s_free_bytes(p) }
            return nil
        }
        let plainData = Data(bytes: validPt, count: ptLen)
        crypto_4s_free_bytes(validPt)
        return plainData
    }

    // MARK: - Outbound Megolm Encryption (Send Messages & Media in Encrypted Rooms)
    func prepareAndEncryptMessage(
        roomId: String,
        body: String,
        canUploadDevice: Bool = true,
        canCrossSign: Bool = true,
        completion: @escaping (Result<[String: Any], MatrixClientError>) -> Void
    ) {
        let textContent: [String: Any] = [
            "msgtype": "m.text",
            "body": body
        ]
        prepareAndEncryptContent(
            roomId: roomId,
            eventType: "m.room.message",
            content: textContent,
            canUploadDevice: canUploadDevice,
            canCrossSign: canCrossSign,
            completion: completion
        )
    }

    func prepareAndEncryptContent(
        roomId: String,
        eventType: String,
        content: [String: Any],
        canUploadDevice: Bool = true,
        canCrossSign: Bool = true,
        completion: @escaping (Result<[String: Any], MatrixClientError>) -> Void
    ) {
        guard let session = activeSession else {
            completion(.failure(.notAuthenticated))
            return
        }

        // Step 1: Ensure we have an outbound Megolm group session for this room AND save its key locally
        // so our own echoed messages always decrypt cleanly without "Unable to decrypt".
        lock.lock()
        let outboundHandle = getOrCreateOutboundSessionLocked(roomId: roomId)
        guard let validOutbound = outboundHandle,
              let sessIdPtr = olm_bridge_outbound_group_id(validOutbound),
              let sessKeyPtr = olm_bridge_outbound_group_key(validOutbound) else {
            lock.unlock()
            completion(.failure(.crypto(message: "Failed to create outbound Megolm group session.")))
            return
        }
        let megolmSessionId = String(cString: sessIdPtr)
        let megolmSessionKey = String(cString: sessKeyPtr)
        olm_bridge_free_string(sessIdPtr)
        olm_bridge_free_string(sessKeyPtr)
        let selfCacheKey = "\(roomId)|\(megolmSessionId)"
        if inboundSessions[selfCacheKey] == nil {
            inboundSessions[selfCacheKey] = megolmSessionKey
            defaults.set(inboundSessions, forKey: inboundSessionsKey)
            defaults.synchronize()
        }
        let myIdentityCurve = identityCurve25519
        let myIdentityEd = identityEd25519
        let myIdentityTag = currentIdentityTagLocked(session)
        lock.unlock()

        // Step 2: Query joined room members & their devices (including Beeper bridge bots).
        MatrixClient.shared.fetchJoinedMembers(roomId: roomId) { [weak self] membersResult in
            guard let strongSelf = self else {
                return
            }
            var targetUserSet = Set<String>()
            targetUserSet.insert(session.userId)
            if case .success(let members) = membersResult {
                for m in members {
                    targetUserSet.insert(m)
                }
            } else {
                let cached = MatrixClient.shared.cachedMemberIds(in: roomId)
                for m in cached {
                    targetUserSet.insert(m)
                }
                if targetUserSet.count <= 1 {
                    completion(.failure(.crypto(message: "Could not load room members to share encryption keys with bridge bot.")))
                    return
                }
            }
            let targetUsers = Array(targetUserSet)

            MatrixClient.shared.queryDeviceKeysWithTrust(userIds: targetUsers) { queryResult in
                switch queryResult {
                case .failure(let err):
                    completion(.failure(err))
                case .success(let trustRes):
                    let devices = trustRes.devices
                    let myServerDev = devices.first { dev in
                        return dev.userId == session.userId && dev.deviceId == session.deviceId
                    }
                    let myDeviceMatches = (myServerDev?.curve25519Key == myIdentityCurve &&
                                           myServerDev?.ed25519Key == myIdentityEd)

                    if !myDeviceMatches {
                        if canUploadDevice {
                            strongSelf.uploadKeysIfNeeded(forceOneTimeKeys: true, forceDeviceKeys: true) { uploadRes in
                                switch uploadRes {
                                case .failure(let uploadErr):
                                    completion(.failure(.crypto(message: "Device keys upload failed: \(uploadErr.readableMessage)")))
                                case .success:
                                    strongSelf.prepareAndEncryptContent(
                                        roomId: roomId,
                                        eventType: eventType,
                                        content: content,
                                        canUploadDevice: false,
                                        canCrossSign: canCrossSign,
                                        completion: completion
                                    )
                                }
                            }
                        } else {
                            let mismatchNote = (myServerDev != nil) ? "key_mismatch" : "missing"
                            strongSelf.setTrustStatus("srv_\(mismatchNote)")
                            completion(.failure(.crypto(message: "Device \(session.deviceId) keys are \(mismatchNote) on server. Make sure no other client shares this session.")))
                        }
                        return
                    }

                    // Verify on-server cross-signing signature against the user's self_signing_keys.
                    let serverSigs = trustRes.signatureKeysByDevice["\(session.userId)|\(session.deviceId)"] ?? []
                    let hasServerCrossSig = trustRes.selfSigningKeyIds.isEmpty ||
                        trustRes.selfSigningKeyIds.contains { ssKeyId in
                            return serverSigs.contains(ssKeyId)
                        }

                    if !hasServerCrossSig {
                        if !canCrossSign {
                            completion(.failure(.crypto(message: "Server did not accept cross-signing signature (\(strongSelf.deviceTrustSummary())).")))
                            return
                        }
                        guard let savedRecovery = SessionStore.shared.loadRecoveryKey(), !savedRecovery.isEmpty else {
                            strongSelf.setTrustStatus("no_4s_key")
                            completion(.failure(.crypto(message: "Import your 4S Recovery Key (EsTD...) first so Beeper trusts this device.")))
                            return
                        }
                        strongSelf.crossSignCurrentDevice(recoveryKeyInput: savedRecovery) { csRes in
                            switch csRes {
                            case .failure(let csErr):
                                completion(.failure(csErr))
                            case .success(let signedOK):
                                if signedOK {
                                    strongSelf.prepareAndEncryptContent(
                                        roomId: roomId,
                                        eventType: eventType,
                                        content: content,
                                        canUploadDevice: false,
                                        canCrossSign: false,
                                        completion: completion
                                    )
                                } else {
                                    completion(.failure(.crypto(message: "m.cross_signing.self_signing secret unavailable (\(strongSelf.deviceTrustSummary())).")))
                                }
                            }
                        }
                        return
                    }

                    let trustStateTag: String
                    if !trustRes.selfSigningKeyIds.isEmpty {
                        strongSelf.lock.lock()
                        strongSelf.defaults.set(myIdentityTag, forKey: strongSelf.crossSignedIdentityKey)
                        strongSelf.defaults.synchronize()
                        strongSelf.lastTrustStatus = "cross_signed"
                        strongSelf.lock.unlock()
                        trustStateTag = "cs"
                    } else {
                        strongSelf.setTrustStatus("no_srv_ss")
                        trustStateTag = "no_ss"
                    }

                    // Determine which recipient devices have not yet received this Megolm session key.
                    strongSelf.lock.lock()
                    let alreadyShared = strongSelf.sharedDevicesByRoom[roomId] ?? Set<String>()
                    let pendingDevices = devices.filter { dev in
                        if dev.userId == session.userId && dev.deviceId == session.deviceId {
                            return false
                        }
                        return !alreadyShared.contains("\(dev.userId)|\(dev.deviceId)")
                    }
                    strongSelf.lock.unlock()

                    let finishEncryptAndReturn: () -> Void = {
                        strongSelf.lock.lock()
                        let eventPayload: [String: Any] = [
                            "type": eventType,
                            "room_id": roomId,
                            "content": content
                        ]
                        guard let eventJSON = SafeJSON.encode(eventPayload),
                              let currentOutbound = strongSelf.outboundSessions[roomId] else {
                            strongSelf.lock.unlock()
                            completion(.failure(.crypto(message: "Outbound Megolm session unavailable.")))
                            return
                        }
                        let cipherPtr: UnsafeMutablePointer<CChar>? = eventJSON.withCString { evPtr in
                            olm_bridge_group_encrypt(currentOutbound, evPtr)
                        }
                        guard let validCipherPtr = cipherPtr else {
                            strongSelf.lock.unlock()
                            completion(.failure(.crypto(message: "olm_group_encrypt failed.")))
                            return
                        }
                        let ciphertextStr = String(cString: validCipherPtr)
                        olm_bridge_free_string(validCipherPtr)
                        let myCurve = strongSelf.identityCurve25519
                        strongSelf.lock.unlock()

                        let encryptedBody: [String: Any] = [
                            "algorithm": "m.megolm.v1.aes-sha2",
                            "sender_key": myCurve,
                            "ciphertext": ciphertextStr,
                            "session_id": megolmSessionId,
                            "device_id": session.deviceId
                        ]
                        completion(.success(encryptedBody))
                    }

                    if pendingDevices.isEmpty {
                        finishEncryptAndReturn()
                        return
                    }

                    // Step 3: Claim one-time keys, establish 1:1 Olm sessions, and distribute m.room_key via sendToDevice.
                    MatrixClient.shared.claimOneTimeKeys(devices: pendingDevices) { claimResult in
                        var claimedOTKs = [String: String]()
                        if case .success(let otkMap) = claimResult {
                            claimedOTKs = otkMap
                        }

                        var toDeviceMessages = [String: [String: [String: Any]]]()
                        var newlySharedTags = [String]()
                        var failedNonSelfDevices = [String]()
                        let roomKeyEvent: [String: Any] = [
                            "type": "m.room_key",
                            "sender": session.userId,
                            "sender_device": session.deviceId,
                            "recipient": "",
                            "content": [
                                "algorithm": "m.megolm.v1.aes-sha2",
                                "room_id": roomId,
                                "session_id": megolmSessionId,
                                "session_key": megolmSessionKey
                            ]
                        ]

                        strongSelf.lock.lock()
                        guard let acct = strongSelf.accountHandle else {
                            strongSelf.lock.unlock()
                            completion(.failure(.crypto(message: "Olm account unavailable.")))
                            return
                        }

                        for dev in pendingDevices {
                            let devTag = "\(dev.userId)|\(dev.deviceId)"
                            var olmSess = strongSelf.olmSessionsByCurve[dev.curve25519Key]
                            if olmSess == nil {
                                guard let otk = claimedOTKs[devTag] else {
                                    if dev.userId != session.userId {
                                        failedNonSelfDevices.append("\(dev.userId)/\(dev.deviceId)")
                                    }
                                    continue
                                }
                                olmSess = dev.curve25519Key.withCString { cPtr in
                                    otk.withCString { otkPtr in
                                        olm_bridge_create_outbound_session(acct, cPtr, otkPtr)
                                    }
                                }
                                if let created = olmSess {
                                    strongSelf.olmSessionsByCurve[dev.curve25519Key] = created
                                }
                            }
                            guard let activeOlmSess = olmSess else {
                                if dev.userId != session.userId {
                                    failedNonSelfDevices.append("\(dev.userId)/\(dev.deviceId)")
                                }
                                continue
                            }

                            var perRecipientEvent = roomKeyEvent
                            perRecipientEvent["recipient"] = dev.userId
                            perRecipientEvent["recipient_keys"] = ["ed25519": dev.ed25519Key]
                            perRecipientEvent["keys"] = ["ed25519": strongSelf.identityEd25519]

                            guard let roomKeyJSON = SafeJSON.encode(perRecipientEvent) else {
                                continue
                            }

                            var outMsgType: Int32 = 0
                            let encPtr: UnsafeMutablePointer<CChar>? = roomKeyJSON.withCString { rkPtr in
                                olm_bridge_encrypt_olm(activeOlmSess, rkPtr, &outMsgType)
                            }
                            guard let validEnc = encPtr else {
                                if dev.userId != session.userId {
                                    failedNonSelfDevices.append("\(dev.userId)/\(dev.deviceId)")
                                }
                                continue
                            }
                            let encBody = String(cString: validEnc)
                            olm_bridge_free_string(validEnc)

                            var userDict = toDeviceMessages[dev.userId] ?? [:]
                            userDict[dev.deviceId] = [
                                "algorithm": "m.olm.v1.curve25519-aes-sha2",
                                "sender_key": strongSelf.identityCurve25519,
                                "ciphertext": [
                                    dev.curve25519Key: [
                                        "type": Int(outMsgType),
                                        "body": encBody
                                    ]
                                ]
                            ]
                            toDeviceMessages[dev.userId] = userDict
                            newlySharedTags.append(devTag)
                        }
                        strongSelf.lock.unlock()

                        if !failedNonSelfDevices.isEmpty {
                            strongSelf.setTrustStatus("\(trustStateTag)_bot_no_otk")
                            completion(.failure(.crypto(message: "Missing one-time key for bridge device: \(failedNonSelfDevices.joined(separator: ", "))")))
                            return
                        }

                        if toDeviceMessages.isEmpty {
                            // If we already shared with at least one device previously, continue sending.
                            if !alreadyShared.isEmpty {
                                finishEncryptAndReturn()
                            } else {
                                strongSelf.setTrustStatus("\(trustStateTag)_no_otk")
                                completion(.failure(.crypto(message: "Failed to claim one-time keys for room devices.")))
                            }
                            return
                        }

                        MatrixClient.shared.sendToDeviceEncrypted(messages: toDeviceMessages) { sendToDevResult in
                            switch sendToDevResult {
                            case .failure(let err):
                                strongSelf.setTrustStatus("\(trustStateTag)_todev_err")
                                completion(.failure(err))
                            case .success:
                                strongSelf.lock.lock()
                                var updatedSet = strongSelf.sharedDevicesByRoom[roomId] ?? Set<String>()
                                for tag in newlySharedTags {
                                    updatedSet.insert(tag)
                                }
                                strongSelf.sharedDevicesByRoom[roomId] = updatedSet
                                strongSelf.lastTrustStatus = "\(trustStateTag)_ok(\(updatedSet.count)/\(devices.count))"
                                strongSelf.lock.unlock()
                                finishEncryptAndReturn()
                            }
                        }
                    }
                }
            }
        }
    }

    private func getOrCreateOutboundSessionLocked(roomId: String) -> UnsafeMutableRawPointer? {
        if let existing = outboundSessions[roomId] {
            return existing
        }
        guard let created = olm_bridge_outbound_group_create() else {
            return nil
        }
        outboundSessions[roomId] = created
        return created
    }
}
