import Foundation

// MARK: - iOS 9-Safe Base64 (Pure Swift RFC 4648)
// Avoids legacy Data.base64EncodedString / NSData quirks across iOS 9.x & Swift 5.1.5.
enum SafeBase64 {
    private static let table: [UInt8] = Array(
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8
    )

    private static let decodeMap: [Int] = {
        var map = [Int](repeating: -1, count: 256)
        var index = 0
        for byteVal in table {
            map[Int(byteVal)] = index
            index += 1
        }
        return map
    }()

    static func encode(_ bytes: [UInt8], padded: Bool = true) -> String {
        if bytes.isEmpty {
            return ""
        }
        var out = [UInt8]()
        out.reserveCapacity(((bytes.count + 2) / 3) * 4)

        var i = 0
        while i < bytes.count {
            let b0 = UInt32(bytes[i])
            let b1 = (i + 1 < bytes.count) ? UInt32(bytes[i + 1]) : 0
            let b2 = (i + 2 < bytes.count) ? UInt32(bytes[i + 2]) : 0
            let triple = (b0 << 16) | (b1 << 8) | b2

            out.append(table[Int((triple >> 18) & 0x3F)])
            out.append(table[Int((triple >> 12) & 0x3F)])

            if i + 1 < bytes.count {
                out.append(table[Int((triple >> 6) & 0x3F)])
            } else if padded {
                out.append(UInt8(ascii: "="))
            }

            if i + 2 < bytes.count {
                out.append(table[Int(triple & 0x3F)])
            } else if padded {
                out.append(UInt8(ascii: "="))
            }

            i += 3
        }
        return String(bytes: out, encoding: .utf8) ?? ""
    }

    static func encodeUnpadded(_ bytes: [UInt8]) -> String {
        return encode(bytes, padded: false)
    }

    static func decode(_ input: String) -> [UInt8]? {
        var clean = [UInt8]()
        for scalar in input.utf8 {
            if scalar == UInt8(ascii: " ") ||
                scalar == UInt8(ascii: "\n") ||
                scalar == UInt8(ascii: "\r") ||
                scalar == UInt8(ascii: "\t") {
                continue
            }
            if scalar == UInt8(ascii: "=") {
                break
            }
            // Support URL-safe Base64 variants transparently
            if scalar == UInt8(ascii: "-") {
                clean.append(UInt8(ascii: "+"))
            } else if scalar == UInt8(ascii: "_") {
                clean.append(UInt8(ascii: "/"))
            } else {
                clean.append(scalar)
            }
        }

        var out = [UInt8]()
        out.reserveCapacity((clean.count * 3) / 4)

        var accumulator: UInt32 = 0
        var bits = 0

        for byteVal in clean {
            let val = decodeMap[Int(byteVal)]
            if val < 0 {
                return nil
            }
            accumulator = (accumulator << 6) | UInt32(val)
            bits += 6
            if bits >= 8 {
                bits -= 8
                out.append(UInt8((accumulator >> UInt32(bits)) & 0xFF))
            }
        }
        return out
    }
}

// MARK: - iOS 9-Safe URL Percent Encoding (RFC 3986)
enum SafeURL {
    private static let hexDigits: [UInt8] = Array("0123456789ABCDEF".utf8)

    static func encodePathComponent(_ raw: String) -> String {
        var result = [UInt8]()
        for byteVal in raw.utf8 {
            let isAlphaNum = (byteVal >= 0x30 && byteVal <= 0x39) ||
                (byteVal >= 0x41 && byteVal <= 0x5A) ||
                (byteVal >= 0x61 && byteVal <= 0x7A)
            let isUnreserved = byteVal == UInt8(ascii: "-") ||
                byteVal == UInt8(ascii: ".") ||
                byteVal == UInt8(ascii: "_") ||
                byteVal == UInt8(ascii: "~")
            if isAlphaNum || isUnreserved {
                result.append(byteVal)
            } else {
                result.append(UInt8(ascii: "%"))
                result.append(hexDigits[Int((byteVal >> 4) & 0x0F)])
                result.append(hexDigits[Int(byteVal & 0x0F)])
            }
        }
        return String(bytes: result, encoding: .utf8) ?? raw
    }

    static func normalizeHomeserver(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "https://matrix.beeper.com"
        }
        while trimmed.hasSuffix("/") {
            trimmed = String(trimmed.dropLast())
        }
        if !trimmed.hasPrefix("http://") && !trimmed.hasPrefix("https://") {
            trimmed = "https://" + trimmed
        }
        return trimmed
    }
}

// MARK: - Canonical JSON (Matrix Signing Specification)
enum CanonicalJSON {
    static func stringify(_ value: Any) -> String {
        if let dict = value as? [String: Any] {
            let sortedKeys = dict.keys.sorted()
            var parts = [String]()
            for key in sortedKeys {
                if let entry = dict[key] {
                    parts.append("\(escapeString(key)):\(stringify(entry))")
                }
            }
            return "{\(parts.joined(separator: ","))}"
        }
        if let array = value as? [Any] {
            var parts = [String]()
            for item in array {
                parts.append(stringify(item))
            }
            return "[\(parts.joined(separator: ","))]"
        }
        if let str = value as? String {
            return escapeString(str)
        }
        if let num = value as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return num.boolValue ? "true" : "false"
            }
            return "\(num)"
        }
        if value is NSNull {
            return "null"
        }
        return "\"\""
    }

    private static func escapeString(_ s: String) -> String {
        var out = "\""
        for scalar in s.unicodeScalars {
            switch scalar.value {
            case 0x22: out.append("\\\"")
            case 0x5C: out.append("\\\\")
            case 0x08: out.append("\\b")
            case 0x0C: out.append("\\f")
            case 0x0A: out.append("\\n")
            case 0x0D: out.append("\\r")
            case 0x09: out.append("\\t")
            case 0x00...0x1F:
                out.append(String(format: "\\u%04x", scalar.value))
            default:
                out.append(String(scalar))
            }
        }
        out.append("\"")
        return out
    }
}

// MARK: - JSON Helpers
enum SafeJSON {
    static func parseObject(_ jsonString: String) -> [String: Any]? {
        guard let data = jsonString.data(using: .utf8) else {
            return nil
        }
        guard let object = try? JSONSerialization.jsonObject(with: data, options: []) else {
            return nil
        }
        return object as? [String: Any]
    }

    static func encode(_ object: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(object) else {
            return nil
        }
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: []) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - Persistent Session & Settings Store
final class SessionStore {
    static let shared = SessionStore()

    private let defaults = UserDefaults.standard
    private let sessionKey = "com.messenger.ios9.matrix_session"
    private let rtlKey = "com.messenger.ios9.prefer_rtl"
    private let syncTokenKey = "com.messenger.ios9.sync_next_batch"
    private let syncSchemaVersionKey = "com.messenger.ios9.sync_schema_version"
    private let currentSyncSchemaVersion = 2
    private let txnCounterKey = "com.messenger.ios9.txn_counter"
    private let recoveryKeyKey = "com.messenger.ios9.recovery_key_4s"
    private let roomSummariesKey = "com.messenger.ios9.room_summaries"
    private let pinnedRoomsKey = "com.messenger.ios9.pinned_rooms"
    private let lastNotifiedTsKey = "com.messenger.ios9.last_notified_ts"

    private init() {
        // One-time reset of stale next_batch from older builds so all personal & group rooms resync cleanly.
        if defaults.integer(forKey: syncSchemaVersionKey) < currentSyncSchemaVersion {
            defaults.removeObject(forKey: syncTokenKey)
            defaults.set(currentSyncSchemaVersion, forKey: syncSchemaVersionKey)
            defaults.synchronize()
        }
    }

    func saveSession(_ session: MatrixSession) {
        defaults.set(session.toDictionary(), forKey: sessionKey)
        defaults.synchronize()
    }

    func loadSession() -> MatrixSession? {
        guard let dict = defaults.dictionary(forKey: sessionKey) else {
            return nil
        }
        return MatrixSession.fromDictionary(dict)
    }

    func clearSession() {
        defaults.removeObject(forKey: sessionKey)
        defaults.removeObject(forKey: syncTokenKey)
        defaults.removeObject(forKey: recoveryKeyKey)
        defaults.removeObject(forKey: roomSummariesKey)
        defaults.removeObject(forKey: lastNotifiedTsKey)
        defaults.synchronize()
    }

    func saveRecoveryKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        if trimmed.isEmpty {
            defaults.removeObject(forKey: recoveryKeyKey)
        } else {
            defaults.set(trimmed, forKey: recoveryKeyKey)
        }
        defaults.synchronize()
    }

    func loadRecoveryKey() -> String? {
        return defaults.string(forKey: recoveryKeyKey)
    }

    func saveRoomSummaries(_ summaries: [[String: Any]]) {
        defaults.set(summaries, forKey: roomSummariesKey)
    }

    func loadRoomSummaries() -> [[String: Any]] {
        return (defaults.array(forKey: roomSummariesKey) as? [[String: Any]]) ?? []
    }

    func loadPinnedRoomIds() -> Set<String> {
        let arr = (defaults.array(forKey: pinnedRoomsKey) as? [String]) ?? []
        return Set(arr)
    }

    func isRoomPinned(_ roomId: String) -> Bool {
        return loadPinnedRoomIds().contains(roomId)
    }

    @discardableResult
    func togglePinRoom(_ roomId: String) -> Bool {
        var set = loadPinnedRoomIds()
        let nowPinned: Bool
        if set.contains(roomId) {
            set.remove(roomId)
            nowPinned = false
        } else {
            set.insert(roomId)
            nowPinned = true
        }
        defaults.set(Array(set), forKey: pinnedRoomsKey)
        defaults.synchronize()
        return nowPinned
    }

    func loadLastNotifiedTimestampMs() -> Int64 {
        if let num = defaults.object(forKey: lastNotifiedTsKey) as? NSNumber {
            return num.int64Value
        }
        return 0
    }

    func saveLastNotifiedTimestampMs(_ ts: Int64) {
        defaults.set(NSNumber(value: ts), forKey: lastNotifiedTsKey)
    }

    private func wallpaperFileURL() -> URL? {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        return docs.appendingPathComponent("chat_wallpaper.jpg")
    }

    func saveWallpaperData(_ data: Data) {
        guard let url = wallpaperFileURL() else {
            return
        }
        try? data.write(to: url, options: .atomic)
    }

    func loadWallpaperData() -> Data? {
        guard let url = wallpaperFileURL() else {
            return nil
        }
        return try? Data(contentsOf: url)
    }

    func clearWallpaper() {
        guard let url = wallpaperFileURL() else {
            return
        }
        try? FileManager.default.removeItem(at: url)
    }

    func saveNextBatch(_ token: String) {
        defaults.set(token, forKey: syncTokenKey)
        defaults.set(currentSyncSchemaVersion, forKey: syncSchemaVersionKey)
    }

    func clearNextBatch() {
        defaults.removeObject(forKey: syncTokenKey)
        defaults.synchronize()
    }

    func loadNextBatch() -> String? {
        return defaults.string(forKey: syncTokenKey)
    }

    func isRTLPreferred() -> Bool {
        return defaults.bool(forKey: rtlKey)
    }

    func setRTLPreferred(_ enabled: Bool) {
        defaults.set(enabled, forKey: rtlKey)
        defaults.synchronize()
    }

    func nextTransactionId(prefix: String) -> String {
        let current = defaults.integer(forKey: txnCounterKey) + 1
        defaults.set(current, forKey: txnCounterKey)
        let ts = Int64(Date().timeIntervalSince1970 * 1000.0)
        return "\(prefix)_\(ts)_\(current)"
    }
}

// MARK: - Arabic Script Detection
enum TextDirectionHelper {
    static func containsArabic(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (v >= 0x0600 && v <= 0x06FF) ||
                (v >= 0x0750 && v <= 0x077F) ||
                (v >= 0x08A0 && v <= 0x08FF) ||
                (v >= 0xFB50 && v <= 0xFDFF) ||
                (v >= 0xFE70 && v <= 0xFEFF) {
                return true
            }
        }
        return false
    }
}
