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

    var sfSymbolName: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon.stars"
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

    var shortBadge: String {
        switch self {
        case .system: return "Auto"
        case .zhHans: return "中"
        case .en: return "EN"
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

/// 4pt / 8pt spacing grid and concentric geometry constants aligned with Stitch prototypes.
enum OneAgentMetrics {
    static let s4: CGFloat = 4
    static let s8: CGFloat = 8
    static let s12: CGFloat = 12
    static let s16: CGFloat = 16
    static let s20: CGFloat = 20

    /// Concentric radii: outer container (12pt) -> inner controls/wells (8pt) -> compact pills (6pt).
    static let outerRadius: CGFloat = 12
    static let innerRadius: CGFloat = 8
    static let pillRadius: CGFloat = 6

    static let topBarHeight: CGFloat = 44
    static let paneHeaderHeight: CGFloat = 40
    static let sidebarWidth: CGFloat = 256
    static let inspectorWidth: CGFloat = 392
    static let terminalHeight: CGFloat = 216
    static let trafficLightInset: CGFloat = 78
}

/// Restrained native motion primitives respecting `accessibilityReduceMotion`.
enum OneAgentMotion {
    static func hover(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.14)
    }

    static func spring(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.12) : .spring(response: 0.28, dampingFraction: 0.88)
    }

    static func press(reduceMotion: Bool) -> Animation {
        reduceMotion ? .linear(duration: 0.05) : .easeOut(duration: 0.11)
    }
}

/// 4-layer surface hierarchy & semantic color tokens aligned with
/// `docs/designs/brand/brand-guidelines.md` (Obsidian #0F172A, Indigo #6366F1/#4F46E5, Slate #F8FAFC)
/// and `docs/designs/stitch/index.html`.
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

    // MARK: 4-Layer Surface Hierarchy
    /// Layer 0: Base window canvas.
    static let windowBg = adaptive(light: hex(0xF8FAFC), dark: hex(0x0B1222))
    /// Layer 1: Translucent tint layered over macOS `.ultraThinMaterial` for cool-temperature sidebar harmony.
    static let sidebarTint = adaptive(light: hex(0xF1F5F9, alpha: 0.72), dark: hex(0x0F172A, alpha: 0.82))
    /// Layer 1b: Subtle header chrome tint blending seamlessly into the canvas.
    static let chromeBg = adaptive(light: hex(0xF8FAFC, alpha: 0.94), dark: hex(0x0E1629, alpha: 0.95))
    /// Layer 2: Elevated cards (active thread, message bubbles, approval deck, floating composer).
    static let cardBg = adaptive(light: hex(0xFFFFFF), dark: hex(0x131C31))
    /// Layer 2b: Recessed wells (code blocks, shell command preview, terminal canvas).
    static let wellBg = adaptive(light: hex(0xF3F6FB), dark: hex(0x070D1A))
    /// Layer 3: Hover & elevated interactive surfaces.
    static let elevatedHoverBg = adaptive(light: hex(0xEDF2F8), dark: hex(0x1B2640))
    /// Active selection surface in sidebar.
    static let selectedBg = adaptive(light: hex(0xFFFFFF), dark: hex(0x17223B))

    // MARK: Hairlines, Highlights & Shadows
    static let hairline = adaptive(light: hex(0x0F172A, alpha: 0.085), dark: hex(0xFFFFFF, alpha: 0.08))
    static let hairlineStrong = adaptive(light: hex(0x0F172A, alpha: 0.14), dark: hex(0xFFFFFF, alpha: 0.14))
    static let darkTopHighlight = adaptive(light: hex(0xFFFFFF, alpha: 0.0), dark: hex(0xFFFFFF, alpha: 0.07))
    static let cardShadow = adaptive(light: hex(0x0F172A, alpha: 0.06), dark: hex(0x000000, alpha: 0.28))

    // MARK: Typography
    static let textPrimary = adaptive(light: hex(0x0F172A), dark: hex(0xF8FAFC))
    static let textSecondary = adaptive(light: hex(0x334155), dark: hex(0xCBD5E1))
    static let textMuted = adaptive(light: hex(0x5B6B82), dark: hex(0x8A97B0))

    // MARK: Brand & Semantic Accents
    static let accent = adaptive(light: hex(0x4F46E5), dark: hex(0x6366F1))
    static let accentHover = adaptive(light: hex(0x4338CA), dark: hex(0x7578F5))
    static let accentSoft = adaptive(light: hex(0x4F46E5, alpha: 0.10), dark: hex(0x6366F1, alpha: 0.16))
    static let accentBorder = adaptive(light: hex(0x4F46E5, alpha: 0.34), dark: hex(0x6366F1, alpha: 0.48))
    static let focusGlow = adaptive(light: hex(0x4F46E5, alpha: 0.14), dark: hex(0x6366F1, alpha: 0.22))

    static let success = adaptive(light: hex(0x059669), dark: hex(0x34D399))
    static let successSoft = adaptive(light: hex(0x059669, alpha: 0.11), dark: hex(0x34D399, alpha: 0.14))

    static let warning = adaptive(light: hex(0xB45309), dark: hex(0xFBBF24))
    static let warningSoft = adaptive(light: hex(0xD97706, alpha: 0.12), dark: hex(0xF59E0B, alpha: 0.16))
    static let warningBorder = adaptive(light: hex(0xD97706, alpha: 0.30), dark: hex(0xF59E0B, alpha: 0.35))

    static let danger = adaptive(light: hex(0xDC2626), dark: hex(0xF87171))
    static let dangerSoft = adaptive(light: hex(0xDC2626, alpha: 0.10), dark: hex(0xEF4444, alpha: 0.18))
    static let dangerBorder = adaptive(light: hex(0xDC2626, alpha: 0.28), dark: hex(0xF87171, alpha: 0.34))

    static let diffAddBg = adaptive(light: hex(0x16A34A, alpha: 0.10), dark: hex(0x34D399, alpha: 0.12))
    static let diffAddFg = adaptive(light: hex(0x166534), dark: hex(0x6EE7B7))
    static let diffDelBg = adaptive(light: hex(0xDC2626, alpha: 0.09), dark: hex(0xF87171, alpha: 0.13))
    static let diffDelFg = adaptive(light: hex(0x991B1B), dark: hex(0xFCA5A5))
}

// MARK: - Hairline Separator (replaces harsh system Divider)

struct OneAgentHairline: View {
    enum Orientation { case horizontal, vertical }
    var orientation: Orientation = .horizontal

    var body: some View {
        Rectangle()
            .fill(OneAgentColors.hairline)
            .frame(
                width: orientation == .vertical ? 1 : nil,
                height: orientation == .horizontal ? 1 : nil
            )
    }
}

// MARK: - Elevated Card Modifier (Light soft shadow / Dark surface step + micro top highlight)

struct OneAgentCardModifier: ViewModifier {
    var cornerRadius: CGFloat = OneAgentMetrics.outerRadius
    var fill: Color = OneAgentColors.cardBg
    var borderColor: Color = OneAgentColors.hairline
    var borderWidth: CGFloat = 1
    var isDark: Bool
    var elevated: Bool = true

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(fill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: borderWidth)
            )
            .overlay(alignment: .top) {
                if isDark && elevated {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [OneAgentColors.darkTopHighlight, .clear],
                                startPoint: .top,
                                endPoint: .center
                            ),
                            lineWidth: 0.75
                        )
                        .allowsHitTesting(false)
                }
            }
            .shadow(
                color: elevated ? OneAgentColors.cardShadow : .clear,
                radius: isDark ? 6 : 8,
                x: 0,
                y: isDark ? 2 : 2
            )
    }
}

extension View {
    func oneAgentCard(
        cornerRadius: CGFloat = OneAgentMetrics.outerRadius,
        fill: Color = OneAgentColors.cardBg,
        borderColor: Color = OneAgentColors.hairline,
        borderWidth: CGFloat = 1,
        isDark: Bool,
        elevated: Bool = true
    ) -> some View {
        modifier(OneAgentCardModifier(
            cornerRadius: cornerRadius,
            fill: fill,
            borderColor: borderColor,
            borderWidth: borderWidth,
            isDark: isDark,
            elevated: elevated
        ))
    }
}

// MARK: - Restrained Micro-Interaction Button Styles (Hover fade + 0.98 Press scale)

enum OneAgentButtonVariant {
    case primary
    case secondary
    case ghost
    case dangerGhost
    case icon(active: Bool = false)
}

struct OneAgentInteractiveButtonStyle: ButtonStyle {
    var variant: OneAgentButtonVariant = .secondary
    var cornerRadius: CGFloat = OneAgentMetrics.innerRadius
    @State private var isHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(contentPadding)
            .background(backgroundView(isPressed: configuration.isPressed))
            .overlay(borderView(isPressed: configuration.isPressed))
            .foregroundStyle(foregroundColor)
            .opacity(isEnabled ? 1.0 : 0.45)
            .scaleEffect(configuration.isPressed && isEnabled ? 0.98 : 1.0)
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .animation(OneAgentMotion.press(reduceMotion: reduceMotion), value: configuration.isPressed)
            .animation(OneAgentMotion.hover(reduceMotion: reduceMotion), value: isHovering)
            .onHover { hovering in
                isHovering = hovering
            }
            .focusEffectDisabled()
    }

    private var contentPadding: EdgeInsets {
        switch variant {
        case .icon:
            return EdgeInsets(top: 5, leading: 6, bottom: 5, trailing: 6)
        case .ghost:
            return EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8)
        default:
            return EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
        }
    }

    private var foregroundColor: Color {
        switch variant {
        case .primary:
            return .white
        case .secondary:
            return OneAgentColors.textPrimary
        case .ghost:
            return isHovering ? OneAgentColors.textPrimary : OneAgentColors.textSecondary
        case .dangerGhost:
            return OneAgentColors.danger
        case let .icon(active):
            if active { return OneAgentColors.accent }
            return isHovering ? OneAgentColors.textPrimary : OneAgentColors.textMuted
        }
    }

    @ViewBuilder
    private func backgroundView(isPressed: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        switch variant {
        case .primary:
            shape.fill(isHovering || isPressed ? OneAgentColors.accentHover : OneAgentColors.accent)
        case .secondary:
            shape.fill(isHovering || isPressed ? OneAgentColors.elevatedHoverBg : OneAgentColors.cardBg)
        case .ghost:
            shape.fill(isHovering || isPressed ? OneAgentColors.elevatedHoverBg : Color.clear)
        case .dangerGhost:
            shape.fill(isHovering || isPressed ? OneAgentColors.dangerSoft : Color.clear)
        case let .icon(active):
            if active {
                shape.fill(OneAgentColors.accentSoft)
            } else {
                shape.fill(isHovering || isPressed ? OneAgentColors.elevatedHoverBg : Color.clear)
            }
        }
    }

    @ViewBuilder
    private func borderView(isPressed: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        switch variant {
        case .primary:
            shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
        case .secondary:
            shape.strokeBorder(isHovering ? OneAgentColors.hairlineStrong : OneAgentColors.hairline, lineWidth: 1)
        case .dangerGhost:
            shape.strokeBorder(isHovering ? OneAgentColors.dangerBorder : OneAgentColors.hairline, lineWidth: 1)
        case .ghost, .icon:
            EmptyView()
        }
    }
}

// MARK: - 6pt Status Dot (gentle opacity breath ONLY when actively running)

struct BreathingStatusDot: View {
    let color: Color
    let isAnimating: Bool
    @State private var dimmed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 6, height: 6)
            .opacity(isAnimating && !reduceMotion && dimmed ? 0.38 : 1.0)
            .onAppear {
                updatePulse()
            }
            .onChange(of: isAnimating) { _, _ in
                updatePulse()
            }
    }

    private func updatePulse() {
        guard isAnimating && !reduceMotion else {
            dimmed = false
            return
        }
        withAnimation(.easeInOut(duration: 1.35).repeatForever(autoreverses: true)) {
            dimmed = true
        }
    }
}

/// Concept B — Keystone Monogram OA vector mark (no extra shadows or distortion per brand guidelines).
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
