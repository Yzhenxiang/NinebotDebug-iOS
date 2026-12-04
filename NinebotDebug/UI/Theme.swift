import UIKit

/// Colour and type values lifted from VehicleHandshakeActivity.java so the iOS
/// build looks like the original Android screen.
enum Palette {
    static let shell = UIColor(rgb: 0x05060A)
    static let gradientTop = UIColor(rgb: 0x040508)
    static let gradientMid = UIColor(rgb: 0x0A0C11)
    static let gradientBottom = UIColor(rgb: 0x1C090E)

    static let title = UIColor(rgb: 0xF5F7FA)
    static let body = UIColor(rgb: 0xE8EDF3)
    static let secondary = UIColor(rgb: 0x848E9E)
    static let tertiary = UIColor(rgb: 0x919AA9)
    static let muted = UIColor(rgb: 0x7A8494)
    static let faint = UIColor(rgb: 0x8B92A0)

    static let accent = UIColor(rgb: 0xEE4B58)
    static let disabledPrimary = UIColor(rgb: 0x755159)
    static let disabledSecondary = UIColor(rgb: 0x535B69)

    static let cardBackground = UIColor(rgb: 0x12141A)
    static let cardBorder = UIColor(rgb: 0x30313B)

    static let panelBackground = UIColor(rgb: 0x0D1016)
    static let panelBorder = UIColor(rgb: 0x272B36)

    static let operationBackground = UIColor(rgb: 0x101218)
    static let operationBorder = UIColor(rgb: 0x2B2F3A)

    static let logBackground = UIColor(rgb: 0x080B10)
    static let logBorder = UIColor(rgb: 0x262E3A)
    static let logText = UIColor(rgb: 0xB7C7D3)

    static let navBackground = UIColor(rgb: 0x0C0E13)
    static let navBorder = UIColor(rgb: 0x232731)

    static let pillConnectedBackground = UIColor(rgb: 0x2B181D)
    static let pillConnectedBorder = UIColor(rgb: 0x6A353E)
    static let pillIdleBackground = UIColor(rgb: 0x14171E)
    static let pillIdleBorder = UIColor(rgb: 0x343945)

    static let iconBackground = UIColor(rgb: 0x1F1418)
    static let iconBorder = UIColor(rgb: 0x522D35)

    static let track = UIColor(rgb: 0x30343F)
    static let wheelEdge = UIColor(rgb: 0x4E5462)
    static let previewBorder = UIColor(rgb: 0x5B6372)
    static let swatchBorder = UIColor(rgb: 0x4E5462)
}

enum Metrics {
    static let screenPadding: CGFloat = 20
    static let cardRadius: CGFloat = 26
    static let panelRadius: CGFloat = 22
    static let operationRadius: CGFloat = 24
    static let logRadius: CGFloat = 18
    static let controlRadius: CGFloat = 14
}

extension UIColor {
    convenience init(rgb: UInt32, alpha: CGFloat = 1) {
        self.init(
            red: CGFloat((rgb >> 16) & 0xFF) / 255,
            green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: alpha
        )
    }

    var hexString: String {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return String(
            format: "#%02X%02X%02X",
            Int((red * 255).rounded()),
            Int((green * 255).rounded()),
            Int((blue * 255).rounded())
        )
    }

    /// Relative luminance check used to pick readable text on a swatch.
    var isLight: Bool {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        return luminance > 0.62
    }

    convenience init(hex: UInt32) {
        self.init(rgb: hex)
    }
}

extension UIFont {
    static func bold(_ size: CGFloat) -> UIFont {
        .systemFont(ofSize: size, weight: .bold)
    }

    static func medium(_ size: CGFloat) -> UIFont {
        .systemFont(ofSize: size, weight: .semibold)
    }

    static func regular(_ size: CGFloat) -> UIFont {
        .systemFont(ofSize: size, weight: .regular)
    }

    static func mono(_ size: CGFloat) -> UIFont {
        .monospacedSystemFont(ofSize: size, weight: .regular)
    }
}
