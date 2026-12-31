import AppKit
import SwiftUI

/// High-performance AppKit NSTextView bridge for smooth cross-paragraph text selection,
/// inline technical code emphasis, and lightweight syntax highlighting inside SwiftUI LazyVStack.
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
            : NSFont.systemFont(ofSize: 13.5, weight: .regular)
        let baseColor: NSColor = isDark
            ? OneAgentColors.hex(0xE2E8F0)
            : OneAgentColors.hex(0x0F172A)

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = isCode ? 4.5 : 4.5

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
        } else {
            applyInlineCodeEmphasis(to: out, source: text)
        }
        return out
    }

    private func applyInlineCodeEmphasis(to attr: NSMutableAttributedString, source: String) {
        let monoFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
        let accentColor = isDark ? OneAgentColors.hex(0x818CF8) : OneAgentColors.hex(0x4F46E5)
        let chipBg = isDark ? OneAgentColors.hex(0x6366F1, alpha: 0.14) : OneAgentColors.hex(0x4F46E5, alpha: 0.08)

        let nsText = source as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        let pattern = #"(?:internal/[A-Za-z0-9_./-]+|os\.[A-Za-z0-9_]+|ERR_[A-Z0-9_]+|O_NOFOLLOW|go test[^\n,.;]*|CreateWorktree|RemoveWorktree|protocolVersion=\d+|authMethods)"#
        if let re = try? NSRegularExpression(pattern: pattern) {
            for match in re.matches(in: source, range: fullRange) {
                attr.addAttribute(.font, value: monoFont, range: match.range)
                attr.addAttribute(.foregroundColor, value: accentColor, range: match.range)
                attr.addAttribute(.backgroundColor, value: chipBg, range: match.range)
            }
        }
    }

    private func applySyntaxHighlight(to attr: NSMutableAttributedString, source: String) {
        let keywordColor = isDark ? OneAgentColors.hex(0x818CF8) : OneAgentColors.hex(0x4F46E5)
        let stringColor = isDark ? OneAgentColors.hex(0x34D399) : OneAgentColors.hex(0x059669)
        let commentColor = isDark ? OneAgentColors.hex(0x8A97B0) : OneAgentColors.hex(0x64748B)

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
