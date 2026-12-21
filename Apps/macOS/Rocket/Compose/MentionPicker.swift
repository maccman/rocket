import AppKit
import RocketCore
import SwiftUI

/// Keep keyboard focus and text selection in the editor while choosing an address.
struct MentionPicker: View {
    let m: Model
    let account: String
    let recipients: [String]
    var conversation: Conversation?
    var teamOnly = false
    let text: String
    let selection: TextSelection?
    let choose: (MentionCompletion) -> Void
    @State private var highlighted = 0
    @State private var dismissed: MentionQuery?
    @State private var completedText: String?

    private var query: MentionQuery? {
        // SwiftUI publishes selection and text separately. Only use the editor's
        // UTF-16 range when it belongs to this exact version of the text.
        guard selection != nil, let editor = NSApp.keyWindow?.firstResponder as? NSTextView,
            !editor.hasMarkedText(), editor.string == text
        else { return nil }
        return MentionQuery(text, selection: editor.selectedRange())
    }

    private func matches(_ query: MentionQuery) -> [Mention] {
        let samples = conversation?.item.sample ?? (account.isEmpty && m.db.preferences.showSample)
        let people = samples ? Samples.members : m.db.people
        let contacts = samples ? [] : m.photos.google[account]?.contacts ?? []
        return Mention.matches(
            query.query, account: account, recipients: recipients, posts: conversation?.posts ?? [],
            recent: m.recentContacts(from: samples ? "" : account),
            people: people, contacts: contacts, team: samples ? Samples.members : m.db.team)
    }

    var body: some View {
        let query = query
        Group {
            if let query, query != dismissed, completedText != text {
                let results = matches(query)
                if !results.isEmpty {
                    menu(query, results: results)
                }
            }
        }.onChange(of: query) {
            highlighted = 0
            dismissed = nil
            if text != completedText { completedText = nil }
        }
    }

    private func menu(_ query: MentionQuery, results: [Mention]) -> some View {
        let index = min(highlighted, results.count - 1)
        func complete(_ person: Mention) {
            dismissed = query
            let completion = query.completing(person)
            completedText = completion.text
            choose(completion)
        }
        return ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(results.enumerated(), id: \.element.id) { i, person in
                        Button {
                            complete(person)
                        } label: {
                            HStack(spacing: 9) {
                                ContactAvatar(name: person.name, email: person.email, agent: person.agent, size: 28)
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 5) {
                                        Text(verbatim: person.name).fontWeight(.medium)
                                        Text(verbatim: "@" + person.handle).foregroundStyle(.secondary)
                                    }
                                    Text(verbatim: person.email).font(.callout).foregroundStyle(.secondary)
                                        .truncationMode(.middle)
                                }
                                Spacer(minLength: 0)
                                if person.team {
                                    Text("Team").foregroundStyle(.secondary)
                                } else {
                                    Text(teamOnly ? "Switch to external" : "External").foregroundStyle(Color.letterBlue)
                                }
                            }.lineLimit(1).padding(.horizontal, 8).frame(height: 42)
                        }.buttonStyle(Hover(active: index == i)).focusable(false).help(person.email)
                            .accessibilityAddTraits(index == i ? .isSelected : [])
                            .id(person.id)
                    }
                }
            }
            .frame(height: CGFloat(min(4, results.count)) * 44)
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: index) { reader.scrollTo(results[index].id) }
            .background {
                InboxKeyMonitor { event in
                    guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                        let editor = event.window?.firstResponder as? NSTextView, !editor.hasMarkedText(),
                        editor.string == text, MentionQuery(text, selection: editor.selectedRange()) == query
                    else { return false }
                    switch event.keyCode {
                    case 125: highlighted = (index + 1) % results.count
                    case 126: highlighted = (index + results.count - 1) % results.count
                    case 36, 76, 48: complete(results[index])
                    case 53: dismissed = query
                    default: return false
                    }
                    return true
                }
            }
        }
    }
}

private struct MentionStyle: Equatable {
    let text: String
    let ranges: [NSRange]
    let focused: Bool
}

extension View {
    /// Rendering attributes don't change the draft, undo stack or typing color.
    func mentionColors(text: String, recipients: [String], people: [Identity], focused: Bool) -> some View {
        let style = MentionStyle(
            text: text, ranges: Mention.ranges(in: text, recipients: recipients, people: people),
            focused: focused)
        return task(id: style) { @MainActor in
            guard focused else { return }
            await Task.yield()
            guard !Task.isCancelled, let editor = NSApp.keyWindow?.firstResponder as? NSTextView,
                !editor.hasMarkedText(), editor.string == text
            else { return }
            if let layout = editor.textLayoutManager {
                let document = layout.documentRange
                layout.removeRenderingAttribute(.foregroundColor, for: document)
                for range in style.ranges {
                    guard let start = layout.location(document.location, offsetBy: range.location),
                        let end = layout.location(start, offsetBy: range.length),
                        let span = NSTextRange(location: start, end: end)
                    else { continue }
                    layout.addRenderingAttribute(.foregroundColor, value: NSColor.systemBlue, for: span)
                }
            } else if let layout = editor.layoutManager {
                layout.removeTemporaryAttribute(
                    .foregroundColor, forCharacterRange: NSRange(location: 0, length: text.utf16.count))
                for range in style.ranges {
                    layout.addTemporaryAttribute(.foregroundColor, value: NSColor.systemBlue, forCharacterRange: range)
                }
            }
        }
    }
}
