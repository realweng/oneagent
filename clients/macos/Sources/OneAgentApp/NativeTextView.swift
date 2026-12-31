import AppKit
import SwiftUI

/// High-performance AppKit NSTextView bridge for smooth cross-paragraph text selection
/// and lightweight syntax highlighting inside SwiftUI LazyVStack without memory bloat.
struct NativeSelectableTextView: NSViewRepresentable {
    let text: String
    let isCode: Bool
    let isDark: Bool

    func makeNSView(context: Context) -> AutoSizingTextView {
        let tv = AutoSizingTextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = true
        tv.isHorizontallyResizable = false
        tv.isVerticallyResizable = true
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.setContentHuggingPriority(.required, for: .vertical)
        return tv
    }

    func updateNSView(_ tv: AutoSizingTextView, context: Context) {
        let attr = buildAttributedString()
        if tv.attributedString() != attr {
            tv.textStorage?.setAttributedString(attr)
            tv.invalidateIntrinsicContentSize()
        }
    }

    private func buildAttributedString() -> NSAttributedString {
        let baseFont: NSFont = isCode
            ? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            : NSFont.systemFont(ofSize: 13, weight: .regular)
        let baseColor: NSColor = isDark
            ? OneAgentColors.hex(0xDAE2FD)
            : OneAgentColors.hex(0x0F172A)

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = isCode ? 3.5 : 3.0

        let out = NSMutableAttributedString(
            string: text,
            attributes: [
                .font: baseFont,
                .foregroundColor: baseColor,
                .paragraphStyle: paragraph,
            ]
        )

        if isCode {
            applySyntaxHighlight(to: out, source: text)
        }
        return out
    }

    private func applySyntaxHighlight(to attr: NSMutableAttributedString, source: String) {
        let keywordColor = isDark ? OneAgentColors.hex(0x818CF8) : OneAgentColors.hex(0x4F46E5)
        let stringColor = isDark ? OneAgentColors.hex(0x4EDEA3) : OneAgentColors.hex(0x059669)
        let commentColor = isDark ? OneAgentColors.hex(0x98A2B8) : OneAgentColors.hex(0x64748B)

        let nsText = source as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)

        let keywordPattern = #"\b(func|return|if|else|for|range|var|let|const|type|struct|import|package|nil|true|false|err|defer|go)\b"#
        if let re = try? NSRegularExpression(pattern: keywordPattern) {
            for match in re.matches(in: source, range: fullRange) {
                attr.addAttribute(.foregroundColor, value: keywordColor, range: match.range)
                attr.addAttribute(.font, value: NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold), range: match.range)
            }
        }
        if let strRe = try? NSRegularExpression(pattern: #""(?:\\.|[^"\\])*""#) {
            for match in strRe.matches(in: source, range: fullRange) {
                attr.addAttribute(.foregroundColor, value: stringColor, range: match.range)
            }
        }
        if let cmtRe = try? NSRegularExpression(pattern: #"//.*"#) {
            for match in cmtRe.matches(in: source, range: fullRange) {
                attr.addAttribute(.foregroundColor, value: commentColor, range: match.range)
            }
        }
    }
}

final class AutoSizingTextView: NSTextView {
    override var intrinsicContentSize: NSSize {
        guard let container = textContainer, let manager = layoutManager else {
            return super.intrinsicContentSize
        }
        manager.ensureLayout(for: container)
        let used = manager.usedRect(for: container)
        return NSSize(width: NSView.noIntrinsicMetric, height: ceil(used.height))
    }

    override func layout() {
        super.layout()
        invalidateIntrinsicContentSize()
    }
}
