import Foundation

struct MatrixSession {
    let homeserver: String
    let userId: String
    let deviceId: String
    let accessToken: String

    func toDictionary() -> [String: Any] {
        return [
            "homeserver": homeserver,
            "user_id": userId,
            "device_id": deviceId,
            "access_token": accessToken
        ]
    }

    static func fromDictionary(_ dict: [String: Any]) -> MatrixSession? {
        guard let hs = dict["homeserver"] as? String, !hs.isEmpty,
              let uid = dict["user_id"] as? String, !uid.isEmpty,
              let did = dict["device_id"] as? String, !did.isEmpty,
              let token = dict["access_token"] as? String, !token.isEmpty else {
            return nil
        }
        return MatrixSession(homeserver: hs, userId: uid, deviceId: did, accessToken: token)
    }
}

enum MessageMediaKind: Int {
    case text = 0
    case image = 1
    case video = 2
    case audio = 3
    case file = 4
}

struct MatrixMessage {
    let eventId: String
    let roomId: String
    let sender: String
    let senderDisplayName: String
    var timestampMs: Int64
    var body: String
    let isEncrypted: Bool
    var isDecrypted: Bool
    var decryptionError: String?
    let isOutgoing: Bool
    var sendState: MessageSendState
    let rawEvent: [String: Any]?
    var mediaKind: MessageMediaKind
    var mediaUrl: String?
    var mediaMimeType: String?
    var mediaFileInfo: [String: Any]?
    var mediaDurationMs: Int
    var mediaFileName: String?
    var mediaThumbnailUrl: String?
    var mediaThumbnailFileInfo: [String: Any]?
}

enum MessageSendState: Int {
    case sent = 0
    case sending = 1
    case failed = 2
}

struct MatrixRoom {
    let roomId: String
    var displayName: String
    var hasExplicitName: Bool
    var lastMessagePreview: String
    var lastTimestampMs: Int64
    var unreadCount: Int
    var isEncrypted: Bool
    var isSpace: Bool
    var encryptionAlgorithm: String?
    var bridgeLabel: String?
    var avatarMxcUrl: String?
    var messages: [MatrixMessage]
    var memberNames: [String: String]
    var memberAvatars: [String: String]
    var heroIds: [String]
}

struct DeviceKeyInfo {
    let userId: String
    let deviceId: String
    let curve25519Key: String
    let ed25519Key: String
}

struct DeviceQueryTrustResult {
    let devices: [DeviceKeyInfo]
    let selfSigningKeyIds: [String]
    let signatureKeysByDevice: [String: [String]]
}

struct SyncBatchResult {
    let nextBatch: String
    let roomsUpdated: [MatrixRoom]
    let toDeviceCount: Int
    let newIncomingMessages: [MatrixMessage]
}

enum MatrixClientError: Error {
    case notAuthenticated
    case network(code: Int32, message: String)
    case http(status: Int32, body: String)
    case invalidJSON
    case apiError(code: String, message: String)
    case crypto(message: String)

    var readableMessage: String {
        switch self {
        case .notAuthenticated:
            return "Please sign in with your Beeper Access Token."
        case .network(let code, let message):
            return "Network error (\(code)): \(message)"
        case .http(let status, let body):
            if let obj = SafeJSON.parseObject(body) {
                if let errMsg = (obj["errorMessage"] as? String) ?? (obj["error"] as? String) ?? (obj["message"] as? String) {
                    return "HTTP \(status): \(errMsg)"
                }
                if let retries = obj["retries"] as? Int {
                    return "HTTP \(status): Invalid verification code (\(retries) retries left)."
                }
            }
            let trimmed = body.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return "HTTP \(status): \(String(trimmed.prefix(140)))"
            }
            return "HTTP \(status)"
        case .invalidJSON:
            return "Server returned invalid JSON."
        case .apiError(let code, let message):
            return "\(code): \(message)"
        case .crypto(let message):
            return "Encryption error: \(message)"
        }
    }
}
