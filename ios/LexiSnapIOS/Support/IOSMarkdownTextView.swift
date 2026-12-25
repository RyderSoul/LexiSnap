import SwiftUI
import UIKit

/// Native UIKit UITextView-backed Markdown renderer for iOS:
/// - During active AI streaming, renders lightweight plain attributed text (O(1) per frame,
///   avoiding O(n²) Markdown re-parsing on every SSE delta).
/// - Once streaming completes, performs a single full rich Markdown render with headings,
///   bullet indentation, bold/italic, and inline code highlighting.
/// - Supports smooth cross-line long-press selection, copy, and iOS system Lookup/Share.
struct IOSMarkdownTextView: UIViewRepresentable {
    let markdown: String
    var isStreaming: Bool = false

    func makeUIView(context: Context) -> AutoSizingSelectableTextView {
        let textView = AutoSizingSelectableTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.isScrollEnabled = false
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.dataDetectorTypes = []
        textView.adjustsFontForContentSizeCategory = true
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textView.setContentHuggingPriority(.required, for: .vertical)
        return textView
    }

    func updateUIView(_ textView: AutoSizingSelectableTextView, context: Context) {
        if textView.lastRenderedMarkdown == markdown && textView.lastRenderedAsStreaming == isStreaming {
            return
        }
        textView.lastRenderedMarkdown = markdown
        textView.lastRenderedAsStreaming = isStreaming

        let selectedRange = textView.selectedRange
        let attributed: NSAttributedString
        if isStreaming {
            attributed = Self.buildStreamingAttributedString(from: markdown)
        } else {
            attributed = Self.buildRichMarkdownAttributedString(from: markdown)
        }
        textView.attributedText = attributed

        let newLen = attributed.length
        if selectedRange.location + selectedRange.length <= newLen, selectedRange.length > 0 {
            textView.selectedRange = selectedRange
        }
        textView.invalidateIntrinsicContentSize()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: AutoSizingSelectableTextView, context: Context) -> CGSize? {
        let width = max(proposal.width ?? 340, 120)
        let targetSize = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        let fitting = uiView.sizeThatFits(targetSize)
        return CGSize(width: width, height: max(ceil(fitting.height) + 2, 22))
    }

    final class AutoSizingSelectableTextView: UITextView {
        var lastRenderedMarkdown: String = ""
        var lastRenderedAsStreaming: Bool = false
    }

    private static func buildStreamingAttributedString(from text: String) -> NSAttributedString {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = 4.5
        paragraphStyle.paragraphSpacing = 4
        return NSAttributedString(
            string: text.replacingOccurrences(of: "\r\n", with: "\n"),
            attributes: [
                .font: UIFont.systemFont(ofSize: 15, weight: .regular),
                .foregroundColor: UIColor.label,
                .paragraphStyle: paragraphStyle
            ]
        )
    }

    private static func buildRichMarkdownAttributedString(from markdown: String) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let lines = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")

        let baseFont = UIFont.systemFont(ofSize: 15, weight: .regular)
        let boldFont = UIFont.systemFont(ofSize: 15, weight: .semibold)
        let headingFont = UIFont.systemFont(ofSize: 15.5, weight: .semibold)
        let italicFont = UIFont.italicSystemFont(ofSize: 15)
        let codeFont = UIFont.monospacedSystemFont(ofSize: 13.5, weight: .medium)

        for (idx, rawLine) in lines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if idx > 0 {
                result.append(NSAttributedString(string: "\n", attributes: [.font: baseFont]))
            }
            if trimmed.isEmpty {
                continue
            }

            let paragraphStyle = NSMutableParagraphStyle()
            paragraphStyle.lineSpacing = 4.5
            paragraphStyle.paragraphSpacing = 4

            let displayLine: String
            let isHeading: Bool
            if let stripped = stripHeadingPrefix(trimmed) {
                displayLine = stripped
                isHeading = true
                paragraphStyle.paragraphSpacingBefore = idx == 0 ? 0 : 7
            } else if trimmed.hasPrefix("**") && (trimmed.hasSuffix("：**") || trimmed.hasSuffix(":**")) {
                displayLine = trimmed
                isHeading = true
                paragraphStyle.paragraphSpacingBefore = idx == 0 ? 0 : 7
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ") {
                displayLine = "•  " + String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                isHeading = false
                paragraphStyle.firstLineHeadIndent = 4
                paragraphStyle.headIndent = 16
            } else {
                displayLine = trimmed
                isHeading = false
            }

            let lineAttr = renderInlineMarkdown(
                displayLine,
                baseFont: isHeading ? headingFont : baseFont,
                boldFont: boldFont,
                italicFont: italicFont,
                codeFont: codeFont,
                paragraphStyle: paragraphStyle
            )
            result.append(lineAttr)
        }
        return result
    }

    private static func stripHeadingPrefix(_ s: String) -> String? {
        for prefix in ["### ", "## ", "# "] {
            if s.hasPrefix(prefix) {
                return String(s.dropFirst(prefix.count))
            }
        }
        return nil
    }

    private static func renderInlineMarkdown(
        _ raw: String,
        baseFont: UIFont,
        boldFont: UIFont,
        italicFont: UIFont,
        codeFont: UIFont,
        paragraphStyle: NSParagraphStyle
    ) -> NSAttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: baseFont,
            .foregroundColor: UIColor.label,
            .paragraphStyle: paragraphStyle
        ]

        guard let parsed = try? AttributedString(markdown: raw, options: options) else {
            return NSAttributedString(string: raw, attributes: baseAttrs)
        }

        let mutable = NSMutableAttributedString()
        for run in parsed.runs {
            let text = String(parsed[run.range].characters)
            var attrs = baseAttrs
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.code) {
                    attrs[.font] = codeFont
                    attrs[.foregroundColor] = UIColor.tintColor
                    attrs[.backgroundColor] = UIColor.tintColor.withAlphaComponent(0.10)
                } else if intent.contains(.stronglyEmphasized) {
                    attrs[.font] = boldFont
                } else if intent.contains(.emphasized) {
                    attrs[.font] = italicFont
                }
            }
            mutable.append(NSAttributedString(string: text, attributes: attrs))
        }
        return mutable
    }
}
