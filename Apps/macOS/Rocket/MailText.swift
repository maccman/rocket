import AppKit
import SwiftUI

/// One selectable text view keeps a drag selection across paragraphs and list
/// items. AppKit also gives wrapped lines a real hanging indent.
struct MailText: NSViewRepresentable {
    enum Style: Equatable {
        case email
        case bubble(mine: Bool)
    }

    let content: AttributedString
    var style: Style = .email
    let showOriginal: () -> Void
    let copyFull: () -> Void

    func makeNSView(context: Context) -> Reader {
        let view = Reader(usingTextLayoutManager: false)
        view.drawsBackground = false
        view.isEditable = false
        view.isSelectable = true
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isVerticallyResizable = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.linkTextAttributes = [:]
        return view
    }

    func updateNSView(_ view: Reader, context: Context) {
        view.showOriginal = showOriginal
        view.copyFull = copyFull
        guard view.content != content || view.style != style else { return }
        view.content = content
        view.style = style
        view.textStorage?.setAttributedString(Self.typeset(content, style: style))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: Reader, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0, let storage = view.textStorage else { return nil }
        // SwiftUI may ask about several widths. Leave the live text container
        // tracking the actual frame, even if the last proposal isn't used.
        let bounds = storage.boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading])
        let fitted = style == .email ? width : min(width, ceil(bounds.width))
        return CGSize(width: fitted, height: ceil(bounds.height))
    }

    final class Reader: NSTextView {
        var content: AttributedString?
        var style: Style = .email
        var showOriginal: (() -> Void)?
        var copyFull: (() -> Void)?

        override func menu(for event: NSEvent) -> NSMenu? {
            let menu = super.menu(for: event) ?? NSMenu()
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            menu.addItem(withTitle: "Show Original", action: #selector(show), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Copy Full Message", action: #selector(copyMessage), keyEquivalent: "").target =
                self
            return menu
        }

        @objc private func show() { showOriginal?() }
        @objc private func copyMessage() { copyFull?() }
    }

    static func typeset(_ content: AttributedString, style: Style = .email) -> NSAttributedString {
        let body = NSFont.systemFont(ofSize: style == .email ? 16 : 15)
        let ink = style == .bubble(mine: true) ? NSColor.white : .labelColor
        let strong = NSFont.systemFont(ofSize: body.pointSize, weight: .semibold)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = style == .email ? 6 : 1
        let text = NSMutableAttributedString()
        for run in content.runs {
            var attrs: [NSAttributedString.Key: Any] = [
                .font: run.inlinePresentationIntent == .stronglyEmphasized ? strong : body,
                .foregroundColor: run.foregroundColor.map(NSColor.init) ?? ink,
                .paragraphStyle: paragraph,
            ]
            if let color = run.backgroundColor { attrs[.backgroundColor] = NSColor(color) }
            if let link = run.link {
                attrs[.link] = link
                attrs[.toolTip] = link.absoluteString
                attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                if run.foregroundColor == nil { attrs[.foregroundColor] = NSColor.linkColor }
                attrs[.underlineColor] = NSColor.linkColor.withAlphaComponent(0.40)
            }
            text.append(NSAttributedString(string: String(content[run.range].characters), attributes: attrs))
        }

        guard style == .email, text.string.utf8.count <= MailTypography.stylingLimit else { return text }
        let source = text.string as NSString
        var previousItem = false
        source.enumerateSubstrings(in: NSRange(location: 0, length: source.length), options: .byLines) {
            line, range, paragraphRange, _ in
            if let line, let length = MailTypography.markerLength(in: line) {
                let item = NSMutableParagraphStyle()
                item.setParagraphStyle(paragraph)
                let prefix = NSRange(location: range.location, length: length)
                item.headIndent = text.attributedSubstring(from: prefix).size().width
                if previousItem { item.paragraphSpacingBefore = 11 }
                text.addAttribute(.paragraphStyle, value: item, range: paragraphRange)
                previousItem = true
            } else {
                // Keep both newlines for copy and selection without a full blank line of type.
                if range.length == 0 {
                    text.addAttribute(.font, value: NSFont.systemFont(ofSize: 7), range: paragraphRange)
                }
                previousItem = false
            }
        }
        return text
    }
}
