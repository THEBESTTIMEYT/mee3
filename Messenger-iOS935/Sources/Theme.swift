import UIKit

enum Theme {
    static let accentColors: [UIColor] = [
        UIColor(red: 0.0 / 255.0, green: 132.0 / 255.0, blue: 255.0 / 255.0, alpha: 1.0), // Classic Blue
        UIColor(red: 139.0 / 255.0, green: 51.0 / 255.0, blue: 255.0 / 255.0, alpha: 1.0), // Messenger Purple
        UIColor(red: 255.0 / 255.0, green: 45.0 / 255.0, blue: 120.0 / 255.0, alpha: 1.0), // Berry Pink
        UIColor(red: 0.0 / 255.0, green: 168.0 / 255.0, blue: 107.0 / 255.0, alpha: 1.0), // Emerald Green
        UIColor(red: 234.0 / 255.0, green: 88.0 / 255.0, blue: 12.0 / 255.0, alpha: 1.0) // Sunset Orange
    ]

    static var messengerBlue: UIColor {
        let idx = SessionStore.shared.chatAccentIndex()
        if idx >= 0 && idx < accentColors.count {
            return accentColors[idx]
        }
        return accentColors[0]
    }

    static var messengerBlueDark: UIColor {
        return UIColor(red: 0.0 / 255.0, green: 111.0 / 255.0, blue: 214.0 / 255.0, alpha: 1.0)
    }

    static var isDarkMode: Bool {
        return SessionStore.shared.isDarkModeEnabled()
    }

    static var background: UIColor {
        return isDarkMode
            ? UIColor(red: 18.0 / 255.0, green: 18.0 / 255.0, blue: 20.0 / 255.0, alpha: 1.0)
            : UIColor(red: 248.0 / 255.0, green: 250.0 / 255.0, blue: 252.0 / 255.0, alpha: 1.0)
    }

    static var surface: UIColor {
        return isDarkMode
            ? UIColor(red: 0.0 / 255.0, green: 0.0 / 255.0, blue: 0.0 / 255.0, alpha: 1.0)
            : UIColor.white
    }

    static var incomingBubble: UIColor {
        return isDarkMode
            ? UIColor(red: 42.0 / 255.0, green: 42.0 / 255.0, blue: 46.0 / 255.0, alpha: 1.0)
            : UIColor(red: 239.0 / 255.0, green: 241.0 / 255.0, blue: 245.0 / 255.0, alpha: 1.0)
    }

    static var border: UIColor {
        return isDarkMode
            ? UIColor(red: 44.0 / 255.0, green: 44.0 / 255.0, blue: 48.0 / 255.0, alpha: 1.0)
            : UIColor(red: 226.0 / 255.0, green: 232.0 / 255.0, blue: 240.0 / 255.0, alpha: 1.0)
    }

    static var textPrimary: UIColor {
        return isDarkMode
            ? UIColor(red: 245.0 / 255.0, green: 245.0 / 255.0, blue: 247.0 / 255.0, alpha: 1.0)
            : UIColor(red: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0, alpha: 1.0)
    }

    static var textSecondary: UIColor {
        return isDarkMode
            ? UIColor(red: 152.0 / 255.0, green: 156.0 / 255.0, blue: 166.0 / 255.0, alpha: 1.0)
            : UIColor(red: 100.0 / 255.0, green: 116.0 / 255.0, blue: 139.0 / 255.0, alpha: 1.0)
    }

    static var pinnedHighlight: UIColor {
        return isDarkMode
            ? UIColor(red: 24.0 / 255.0, green: 34.0 / 255.0, blue: 52.0 / 255.0, alpha: 1.0)
            : UIColor(red: 238.0 / 255.0, green: 245.0 / 255.0, blue: 255.0 / 255.0, alpha: 1.0)
    }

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
        UINavigationBar.appearance().barStyle = isDarkMode ? .black : .default
        UINavigationBar.appearance().titleTextAttributes = [
            NSAttributedString.Key.foregroundColor: textPrimary,
            NSAttributedString.Key.font: UIFont.boldSystemFont(ofSize: 17.0)
        ]
    }

    static func applyNavBarStyle(_ navBar: UINavigationBar?) {
        guard let bar = navBar else {
            return
        }
        bar.isTranslucent = false
        bar.barTintColor = surface
        bar.tintColor = messengerBlue
        bar.barStyle = isDarkMode ? .black : .default
        bar.titleTextAttributes = [
            NSAttributedString.Key.foregroundColor: textPrimary,
            NSAttributedString.Key.font: UIFont.boldSystemFont(ofSize: 17.0)
        ]
    }

    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let sharedCalendar = Calendar.current
    private static var lastFormatterRTL: Bool?
    private static let todayTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = posixLocale
        f.dateFormat = "h:mm a"
        return f
    }()
    private static let olderShortFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = posixLocale
        f.dateFormat = "MMM d"
        return f
    }()
    private static let olderWithTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = posixLocale
        f.dateFormat = "MMM d, h:mm a"
        return f
    }()
    private static let sectionFullFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = posixLocale
        f.dateFormat = "MMM d, yyyy, h:mm a"
        return f
    }()

    private static func syncFormatterSymbols(isRTL: Bool) {
        if lastFormatterRTL == isRTL {
            return
        }
        lastFormatterRTL = isRTL
        let am = isRTL ? "ص" : "AM"
        let pm = isRTL ? "م" : "PM"
        todayTimeFormatter.amSymbol = am
        todayTimeFormatter.pmSymbol = pm
        olderWithTimeFormatter.amSymbol = am
        olderWithTimeFormatter.pmSymbol = pm
        sectionFullFormatter.amSymbol = am
        sectionFullFormatter.pmSymbol = pm
    }

    static func formatTime(timestampMs: Int64, includeTimeForOlder: Bool = false) -> String {
        if timestampMs <= 0 {
            return ""
        }
        let date = Date(timeIntervalSince1970: TimeInterval(timestampMs) / 1000.0)
        let isRTL = SessionStore.shared.isRTLPreferred()
        syncFormatterSymbols(isRTL: isRTL)
        if sharedCalendar.isDateInToday(date) {
            return todayTimeFormatter.string(from: date)
        }
        return includeTimeForOlder ? olderWithTimeFormatter.string(from: date) : olderShortFormatter.string(from: date)
    }

    static func formatSectionDate(timestampMs: Int64) -> String {
        if timestampMs <= 0 {
            return ""
        }
        let date = Date(timeIntervalSince1970: TimeInterval(timestampMs) / 1000.0)
        let isRTL = SessionStore.shared.isRTLPreferred()
        syncFormatterSymbols(isRTL: isRTL)
        if sharedCalendar.isDateInToday(date) {
            let t = todayTimeFormatter.string(from: date)
            return isRTL ? "اليوم \(t)" : "TODAY, \(t)"
        }
        return sectionFullFormatter.string(from: date).uppercased()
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

    static func callIconImage() -> UIImage? {
        let size = CGSize(width: 22.0, height: 22.0)
        UIGraphicsBeginImageContextWithOptions(size, false, 0.0)
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 4.5, y: 3.5))
        path.addLine(to: CGPoint(x: 8.0, y: 3.5))
        path.addLine(to: CGPoint(x: 9.5, y: 7.8))
        path.addLine(to: CGPoint(x: 7.4, y: 9.6))
        path.addCurve(to: CGPoint(x: 12.4, y: 14.6), controlPoint1: CGPoint(x: 8.3, y: 11.7), controlPoint2: CGPoint(x: 10.3, y: 13.7))
        path.addLine(to: CGPoint(x: 14.2, y: 12.5))
        path.addLine(to: CGPoint(x: 18.5, y: 14.0))
        path.addLine(to: CGPoint(x: 18.5, y: 17.5))
        path.addCurve(to: CGPoint(x: 16.0, y: 19.2), controlPoint1: CGPoint(x: 18.5, y: 18.6), controlPoint2: CGPoint(x: 17.4, y: 19.4))
        path.addCurve(to: CGPoint(x: 2.8, y: 6.0), controlPoint1: CGPoint(x: 9.6, y: 18.5), controlPoint2: CGPoint(x: 3.5, y: 12.4))
        path.addCurve(to: CGPoint(x: 4.5, y: 3.5), controlPoint1: CGPoint(x: 2.6, y: 4.6), controlPoint2: CGPoint(x: 3.4, y: 3.5))
        path.close()
        UIColor.black.setFill()
        path.fill()
        let img = UIGraphicsGetImageFromCurrentImageContext()?.withRenderingMode(.alwaysTemplate)
        UIGraphicsEndImageContext()
        return img
    }

    static func videoIconImage() -> UIImage? {
        let size = CGSize(width: 24.0, height: 22.0)
        UIGraphicsBeginImageContextWithOptions(size, false, 0.0)
        let bodyRect = CGRect(x: 2.0, y: 5.5, width: 13.5, height: 11.0)
        let bodyPath = UIBezierPath(roundedRect: bodyRect, cornerRadius: 2.6)
        UIColor.black.setFill()
        bodyPath.fill()

        let lensPath = UIBezierPath()
        lensPath.move(to: CGPoint(x: 16.5, y: 9.2))
        lensPath.addLine(to: CGPoint(x: 22.0, y: 6.2))
        lensPath.addLine(to: CGPoint(x: 22.0, y: 15.8))
        lensPath.addLine(to: CGPoint(x: 16.5, y: 12.8))
        lensPath.close()
        lensPath.fill()

        let img = UIGraphicsGetImageFromCurrentImageContext()?.withRenderingMode(.alwaysTemplate)
        UIGraphicsEndImageContext()
        return img
    }
}
