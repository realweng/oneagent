import AppKit
import SwiftUI

public enum AppThemeMode: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    var swiftUIColorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

public enum AppLocaleMode: String, CaseIterable, Identifiable, Sendable {
    case system
    case zhHans = "zh-Hans"
    case en = "en"

    public var id: String { rawValue }

    var daemonValue: String {
        switch self {
        case .system: return "system"
        case .zhHans: return "zh-CN"
        case .en: return "en-US"
        }
    }

    static func fromDaemonValue(_ raw: String) -> AppLocaleMode {
        switch raw.lowercased() {
        case "zh-cn", "zh-hans", "zh": return .zhHans
        case "en-us", "en": return .en
        default: return .system
        }
    }
}

/// Brand & semantic color tokens aligned with `docs/designs/brand/brand-guidelines.md`
/// and `docs/designs/stitch/index.html` (Obsidian #0F172A, Indigo #6366F1 / #4F46E5, Slate #F8FAFC).
enum OneAgentColors {
    static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.darkAqua, .aqua])
            return match == .darkAqua ? dark : light
        })
    }

    static func hex(_ value: UInt32, alpha: CGFloat = 1.0) -> NSColor {
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    static let canvasBg = adaptive(light: hex(0xFFFFFF), dark: hex(0x0F172A))
    static let surfaceLow = adaptive(light: hex(0xF0F4F8), dark: hex(0x131B2E))
    static let surface = adaptive(light: hex(0xEAEEF2), dark: hex(0x171F33))
    static let surfaceLowest = adaptive(light: hex(0xFFFFFF), dark: hex(0x060E20))
    static let borderSubtle = adaptive(light: hex(0xCBD5E1, alpha: 0.75), dark: hex(0xFFFFFF, alpha: 0.11))

    static let textPrimary = adaptive(light: hex(0x0F172A), dark: hex(0xF8FAFC))
    static let textSecondary = adaptive(light: hex(0x334155), dark: hex(0xDAE2FD))
    static let textMuted = adaptive(light: hex(0x475569), dark: hex(0x98A2B8))

    static let accent = adaptive(light: hex(0x4F46E5), dark: hex(0x6366F1))
    static let accentSoft = adaptive(light: hex(0x4F46E5, alpha: 0.11), dark: hex(0x6366F1, alpha: 0.20))

    static let success = adaptive(light: hex(0x059669), dark: hex(0x4EDEA3))
    static let successSoft = adaptive(light: hex(0xDCFCE7), dark: hex(0x4EDEA3, alpha: 0.14))

    static let warning = adaptive(light: hex(0xA44100), dark: hex(0xFFC174))
    static let warningSoft = adaptive(light: hex(0xFFDBCC), dark: hex(0xF59E0B, alpha: 0.18))

    static let danger = adaptive(light: hex(0xBA1A1A), dark: hex(0xFFB4AB))
    static let dangerSoft = adaptive(light: hex(0xFEE2E2), dark: hex(0xBA1A1A, alpha: 0.26))

    static let diffAddBg = adaptive(light: hex(0xDCFCE7), dark: hex(0x4EDEA3, alpha: 0.13))
    static let diffAddFg = adaptive(light: hex(0x14532D), dark: hex(0x6FFBBE))
    static let diffDelBg = adaptive(light: hex(0xFEE2E2), dark: hex(0xFFB4AB, alpha: 0.14))
    static let diffDelFg = adaptive(light: hex(0x7F1D1D), dark: hex(0xFFB4AB))
}

/// Concept B — Keystone Monogram OA vector mark.
struct KeystoneMonogramView: View {
    var size: CGFloat = 24

    var body: some View {
        Canvas { ctx, canvasSize in
            let scale = min(canvasSize.width, canvasSize.height) / 128.0
            let bgRect = CGRect(x: 8 * scale, y: 8 * scale, width: 112 * scale, height: 112 * scale)
            let bgPath = Path(roundedRect: bgRect, cornerRadius: 28 * scale)
            ctx.fill(bgPath, with: .color(Color(nsColor: OneAgentColors.hex(0x0F172A))))

            let ringRect = CGRect(x: 26 * scale, y: 26 * scale, width: 76 * scale, height: 76 * scale)
            ctx.stroke(
                Path(ellipseIn: ringRect),
                with: .color(Color(nsColor: OneAgentColors.hex(0xF8FAFC))),
                lineWidth: 10.5 * scale
            )

            var arch = Path()
            arch.move(to: CGPoint(x: 46.5 * scale, y: 83.5 * scale))
            arch.addLine(to: CGPoint(x: 64 * scale, y: 41 * scale))
            arch.addLine(to: CGPoint(x: 81.5 * scale, y: 83.5 * scale))
            ctx.stroke(
                arch,
                with: .color(Color(nsColor: OneAgentColors.hex(0x6366F1))),
                style: StrokeStyle(lineWidth: 10 * scale, lineCap: .round, lineJoin: .round)
            )

            let dotRect = CGRect(x: 58.5 * scale, y: 68 * scale, width: 11 * scale, height: 11 * scale)
            ctx.fill(Path(ellipseIn: dotRect), with: .color(Color(nsColor: OneAgentColors.hex(0xF8FAFC))))
        }
        .frame(width: size, height: size)
        .accessibilityLabel("OneAgent")
    }
}
