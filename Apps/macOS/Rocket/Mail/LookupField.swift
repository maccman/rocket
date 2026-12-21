import RocketCore
import SwiftUI

// Let AppKit keep its regular text editing and input method behavior. Navigation stays
// in the field so a new keystroke always refines the results.
struct LookupField: NSViewRepresentable {
    let lookup: Lookup
    let focus: Int
    let step: (Int) -> Void
    let confirm: () -> Void
    let escape: () -> Void
    let expand: () -> Void

    final class Field: NSTextField {
        override var intrinsicContentSize: NSSize {
            NSSize(width: NSView.noIntrinsicMetric, height: 26)
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            Task { @MainActor [weak self] in self?.activate() }
        }
        func activate() {
            guard currentEditor() == nil, let window else { return }
            window.makeFirstResponder(self)
            currentEditor()?.selectedRange = NSRange(
                location: (stringValue as NSString).length, length: 0)
        }
    }
    final class Handler: NSObject, NSTextFieldDelegate {
        var parent: LookupField
        init(_ value: LookupField) { parent = value }
        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            parent.lookup.query = field.stringValue
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch selector {
            case #selector(NSResponder.moveDown(_:)): parent.step(1)
            case #selector(NSResponder.moveUp(_:)): parent.step(-1)
            case #selector(NSResponder.insertNewline(_:)): parent.confirm()
            case #selector(NSResponder.cancelOperation(_:)): parent.escape()
            case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
                parent.expand()
            default: return false
            }
            return true
        }
    }
    func makeCoordinator() -> Handler { Handler(self) }
    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.placeholderString = "Search people, messages, and actions"
        field.setAccessibilityLabel("Quick Lookup")
        field.delegate = context.coordinator
        field.font = .systemFont(ofSize: 19)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }
    func updateNSView(_ field: Field, context: Context) {
        let refocus = context.coordinator.parent.focus != focus
        context.coordinator.parent = self
        if field.stringValue != lookup.query { field.stringValue = lookup.query }
        if refocus { Task { @MainActor in field.activate() } }
    }
}
