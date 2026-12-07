import SwiftUI

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }
}

enum Theme {
    // Surfaces
    static let void = Color(hex: 0x05070D)
    static let surface = Color(hex: 0x0A0E17)
    static let panel = Color(hex: 0x0E1422)
    static let panelHi = Color(hex: 0x141B2D)
    static let hairline = Color.white.opacity(0.08)

    // Text inks (text never wears a series color)
    static let ink = Color(hex: 0xE8EEF8)
    static let inkDim = Color(hex: 0x9AA6BC)
    static let inkFaint = Color(hex: 0x5D6880)

    // Chrome accent (non-data glow, borders, selection)
    static let accent = Color(hex: 0x38E1FF)
    static let accent2 = Color(hex: 0x8B5CFF)

    // Data series, fixed order. Validated on #0A0E17 (dark): lightness band, CVD ΔE >= 8.
    static let s1 = Color(hex: 0x00A9D9)   // cyan
    static let s2 = Color(hex: 0x9A6CFF)   // violet
    static let s3 = Color(hex: 0xD9891C)   // amber
    static let s4 = Color(hex: 0x1FB070)   // green
    static let series = [s1, s2, s3, s4]

    // Status (reserved; always paired with an icon + label)
    static let good = Color(hex: 0x3DD68C)
    static let warning = Color(hex: 0xF0A132)
    static let critical = Color(hex: 0xFF4D6A)

    /// Sequential heat scale for a 0...1 load: one hue family from cool cyan to hot.
    static func load(_ v: Double) -> Color {
        switch v {
        case ..<0.6: return s1
        case ..<0.85: return warning
        default: return critical
        }
    }

    static func temperature(_ c: Double) -> Color {
        switch c {
        case ..<60: return s1
        case ..<85: return warning
        default: return critical
        }
    }

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    static func label(_ size: CGFloat = 10.5) -> Font {
        .system(size: size, weight: .semibold, design: .default)
    }
}

// MARK: - Formatting

enum Fmt {
    static func bytes(_ v: UInt64, decimals: Int = 1) -> String { bytes(Double(v), decimals: decimals) }

    static func bytes(_ v: Double, decimals: Int = 1) -> String {
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        var x = max(0, v)
        var i = 0
        while x >= 1024 && i < units.count - 1 { x /= 1024; i += 1 }
        if i == 0 { return "\(Int(x)) B" }
        return String(format: "%.\(x >= 100 ? 0 : decimals)f %@", x, units[i])
    }

    static func rate(_ v: Double) -> String { bytes(v) + "/s" }

    /// "12K", "3.4M" style for tight spaces (bytes per second).
    static func compact(_ v: Double) -> String {
        let units = ["B", "K", "M", "G", "T"]
        var x = max(0, v), i = 0
        while x >= 1024 && i < units.count - 1 { x /= 1024; i += 1 }
        return x >= 10 || i == 0 ? String(format: "%.0f%@", x, units[i]) : String(format: "%.1f%@", x, units[i])
    }

    /// Splits "12.3 MB/s" into ("12.3", "MB/s") for big-number layouts.
    static func split(_ s: String) -> (String, String) {
        guard let r = s.firstIndex(of: " ") else { return (s, "") }
        return (String(s[..<r]), String(s[s.index(after: r)...]))
    }

    static func percent(_ v: Double, decimals: Int = 0) -> String {
        String(format: "%.\(decimals)f%%", v * 100)
    }

    static func number(_ v: Double, decimals: Int = 1) -> String {
        String(format: "%.\(decimals)f", v)
    }

    static func watts(_ v: Double?) -> String {
        guard let v else { return "—" }
        return String(format: v < 10 ? "%.2f W" : "%.1f W", v)
    }

    static func celsius(_ v: Double?) -> String {
        guard let v else { return "—" }
        return String(format: "%.1f°C", v)
    }

    static func mhz(_ v: Double) -> String {
        v >= 1000 ? String(format: "%.2f GHz", v / 1000) : String(format: "%.0f MHz", v)
    }

    static func duration(_ t: TimeInterval) -> String {
        let s = Int(t)
        let d = s / 86400, h = (s % 86400) / 3600, m = (s % 3600) / 60
        if d > 0 { return "\(d)天 \(h)时 \(m)分" }
        if h > 0 { return "\(h)时 \(m)分" }
        return "\(m)分 \(s % 60)秒"
    }

    static func minutes(_ m: Int?) -> String {
        guard let m, m > 0 else { return "—" }
        return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
    }

    static func count(_ v: Double) -> String {
        if v >= 1_000_000 { return String(format: "%.1fM", v / 1_000_000) }
        if v >= 10_000 { return String(format: "%.1fK", v / 1000) }
        return String(format: "%.0f", v)
    }
}
