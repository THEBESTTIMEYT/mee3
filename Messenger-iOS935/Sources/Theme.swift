import UIKit

enum Theme {
    // Classic Messenger brand palette
    static let messengerBlue = UIColor(red: 0.0 / 255.0, green: 132.0 / 255.0, blue: 255.0 / 255.0, alpha: 1.0)
    static let messengerBlueDark = UIColor(red: 0.0 / 255.0, green: 111.0 / 255.0, blue: 214.0 / 255.0, alpha: 1.0)
    static let background = UIColor(red: 248.0 / 255.0, green: 250.0 / 255.0, blue: 252.0 / 255.0, alpha: 1.0)
    static let surface = UIColor.white
    static let incomingBubble = UIColor(red: 239.0 / 255.0, green: 241.0 / 255.0, blue: 245.0 / 255.0, alpha: 1.0)
    static let border = UIColor(red: 226.0 / 255.0, green: 232.0 / 255.0, blue: 240.0 / 255.0, alpha: 1.0)
    static let textPrimary = UIColor(red: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0, alpha: 1.0)
    static let textSecondary = UIColor(red: 100.0 / 255.0, green: 116.0 / 255.0, blue: 139.0 / 255.0, alpha: 1.0)
    static let success = UIColor(red: 22.0 / 255.0, green: 163.0 / 255.0, blue: 74.0 / 255.0, alpha: 1.0)
    static let warning = UIColor(red: 217.0 / 255.0, green: 119.0 / 255.0, blue: 6.0 / 255.0, alpha: 1.0)
    static let danger = UIColor(red: 220.0 / 255.0, green: 38.0 / 255.0, blue: 38.0 / 255.0, alpha: 1.0)

    static let avatarPalette: [UIColor] = [
        UIColor(red: 0.0 / 255.0, green: 132.0 / 255.0, blue: 255.0 / 255.0, alpha: 1.0),
        UIColor(red: 14.0 / 255.0, green: 165.0 / 255.0, blue: 233.0 / 255.0, alpha: 1.0),
        UIColor(red: 16.0 / 255.0, green: 185.0 / 255.0, blue: 129.0 / 255.0, alpha: 1.0),
        UIColor(red: 245.0 / 255.0, green: 158.0 / 255.0, blue: 11.0 / 255.0, alpha: 1.0),
        UIColor(red: 71.0 / 255.0, green: 85.0 / 255.0, blue: 105.0 / 255.0, alpha: 1.0)
    ]

    static func avatarColor(for seed: String) -> UIColor {
        var hash: UInt32 = 5381
        for byteVal in seed.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt32(byteVal)
        }
        let idx = Int(hash % UInt32(avatarPalette.count))
        return avatarPalette[idx]
    }

    static func applyGlobalAppearance() {
        let isRTL = SessionStore.shared.isRTLPreferred()
        let attribute: UISemanticContentAttribute = isRTL ? .forceRightToLeft : .forceLeftToRight
        UIView.appearance().semanticContentAttribute = attribute
        UINavigationBar.appearance().tintColor = messengerBlue
        UINavigationBar.appearance().barTintColor = surface
    }

    static func formatTime(timestampMs: Int64, includeTimeForOlder: Bool = false) -> String {
        if timestampMs <= 0 {
            return ""
        }
        let date = Date(timeIntervalSince1970: TimeInterval(timestampMs) / 1000.0)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let isRTL = SessionStore.shared.isRTLPreferred()
        formatter.amSymbol = isRTL ? "ص" : "AM"
        formatter.pmSymbol = isRTL ? "م" : "PM"

        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            formatter.dateFormat = "h:mm a"
        } else {
            formatter.dateFormat = includeTimeForOlder ? "MMM d, h:mm a" : "MMM d"
        }
        return formatter.string(from: date)
    }

    static func initials(for name: String) -> String {
        let cleaned = name.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        if cleaned.isEmpty {
            return "?"
        }
        let parts = cleaned.split(separator: " ")
        if parts.count >= 2,
           let first = parts[0].first,
           let second = parts[1].first {
            return "\(first)\(second)".uppercased()
        }
        return String(cleaned.prefix(2)).uppercased()
    }
}
