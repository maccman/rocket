import AppKit
import RocketCore
import SwiftUI

/// A selection reported by the editor is useful for mentions and requests,
/// but feeding it back during a draft refresh can move the caret behind the
/// character just typed. Only send explicit moves to the editor.
struct DraftSelection {
    private var observed: TextSelection?
    private var requested: TextSelection?

    var value: TextSelection? {
        get { observed }
        set {
            observed = newValue
            requested = newValue
        }
    }

    func selectedText(in text: String) -> String {
        guard let observed, case .selection(let range) = observed.indices,
            range.lowerBound >= text.startIndex, range.upperBound <= text.endIndex
        else { return "" }
        return String(text[range])
    }

    var editor: TextSelection? {
        get { requested }
        set {
            // SwiftUI can echo nil when the placement has been consumed.
            if let newValue { observed = newValue }
            requested = nil
        }
    }
}

/// Use a text editor so Return inserts a newline. Measure the trailing empty line
/// too, then let the editor scroll once the composer reaches its line limit.
struct MessageEditor: View {
    let placeholder: String
    let text: Binding<String>
    var selection: Binding<DraftSelection>?
    var lines = 1...6

    var body: some View {
        let editor = selection.map { TextEditor(text: text, selection: $0.editor) } ?? TextEditor(text: text)
        Text(verbatim: text.wrappedValue + "\u{200B}")
            .lineLimit(lines).hidden().accessibilityHidden(true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .topLeading) {
                editor.scrollContentBackground(.hidden)
                    .padding(.horizontal, -5).accessibilityLabel(placeholder)
                if text.wrappedValue.isEmpty {
                    Text(verbatim: placeholder).lineLimit(1).foregroundStyle(Color.dim)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .font(.system(size: 15))
    }
}

/// Ephemeral editing state, owned by one composer. Text lives in the draft or
/// the next-message binding so a focus change never copies a message.
@MainActor struct DraftEditor<Field: Hashable> {
    let cleanup = ComposerCleanup()
    var selection = DraftSelection()
    var issue: String?
    private(set) var restoration: Restoration? {
        willSet { restoration?.expire() }
    }

    /// Each focus request can be consumed once. Expiry releases the snapshot
    /// without writing to the selection binding during a keystroke.
    @MainActor final class Restoration: Identifiable {
        let field: Field
        private var text: String?
        let offset: Int
        private(set) var focusOnMount: Bool

        init(field: Field, text: String, offset: Int, focusOnMount: Bool) {
            self.field = field
            self.text = text
            self.offset = offset
            self.focusOnMount = focusOnMount
        }

        func expire() {
            text = nil
            focusOnMount = false
        }

        // AppKit can select all on programmatic focus. Collapse only that
        // initial selection, before a keystroke can overwrite the draft.
        func insertion(in string: String, range: NSRange, focused: Field?) -> NSRange? {
            guard let text, !text.isEmpty, field == focused, string == text,
                range == NSRange(location: 0, length: text.utf16.count)
            else { return nil }
            expire()
            return NSRange(location: offset, length: 0)
        }

        func restore(in view: NSTextView, focused: Field?) {
            guard text != nil, view.isEditable, view.window == NSApp.keyWindow,
                let range = insertion(in: view.string, range: view.selectedRange(), focused: focused)
            else { return }
            view.setSelectedRange(range)
        }
    }

    mutating func reset() {
        cleanup.reset()
        selection.value = nil
        issue = nil
        restoration = nil
    }

    mutating func focus(_ field: Field, text: String, in focus: inout Field?) {
        reset()
        placeCaret(in: field, text: text, offset: text.utf16.count, focus: &focus)
    }

    private mutating func placeCaret(in field: Field, text: String, offset: Int, focus: inout Field?) {
        // On macOS 26 removing the focused TextEditor can clear the replacement's
        // focus. Release the old field first and let the new editor claim it.
        let switching = focus != nil && focus != field
        if switching || !text.isEmpty {
            restoration = Restoration(field: field, text: text, offset: offset, focusOnMount: switching)
        }
        focus = switching ? nil : field
    }

    mutating func complete(
        _ completion: MentionCompletion, in field: Field, focus: inout Field?,
        apply: () throws -> Field
    ) {
        do {
            let target = try apply()
            issue = nil
            restoration = nil
            if target != field {
                placeCaret(
                    in: target, text: completion.text, offset: completion.caret.utf16Offset(in: completion.text),
                    focus: &focus)
            } else {
                focus = target
            }
            selection.value = TextSelection(insertionPoint: completion.caret)
        } catch { issue = error.localizedDescription }
    }

    mutating func sent(archive: Bool, next: Field, focus: inout Field?) {
        reset()
        focus = archive ? nil : next
    }
}

extension View {
    /// The growing composer and fixed-height email body use the same focus
    /// and mention behavior. Keep the focus binding on the actual editor.
    func draftEditor<Field>(
        _ editor: DraftEditor<Field>, focus: FocusState<Field?>.Binding, equals field: Field,
        text: String, recipients: [String], people: [Identity]
    ) -> some View {
        let request = editor.restoration
        return focused(focus, equals: field)
            .mentionColors(text: text, recipients: recipients, people: people, focused: focus.wrappedValue == field)
            .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { event in
                guard let request, let view = event.object as? NSTextView else { return }
                request.restore(in: view, focused: focus.wrappedValue)
            }
            .task(id: request?.id) {
                guard let request, request.field == field else { return }
                if request.focusOnMount {
                    await Task.yield()
                    guard !Task.isCancelled, request.focusOnMount else { return }
                    focus.wrappedValue = field
                }
                do { try await Task.sleep(for: .milliseconds(60)) } catch { return }
                if let view = NSApp.keyWindow?.firstResponder as? NSTextView {
                    request.restore(in: view, focused: focus.wrappedValue)
                }
                request.expire()
            }
    }
}
