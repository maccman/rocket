import SwiftUI

enum ShortcutSection: String, CaseIterable {
    case organize = "Organize in Rocket"
    case write = "Write"
    case rocket = "Rocket"
    case navigate = "Navigate"
    case mailboxes = "Mailboxes"

    struct Row {
        let title: String
        let shortcuts: [Shortcut]
        let label: String

        init(_ title: String, _ keys: Shortcut..., or alternatives: Shortcut...) {
            self.title = title
            shortcuts = keys + alternatives
            if alternatives.isEmpty {
                label = keys.map(\.label).joined(separator: " / ")
            } else {
                label = [keys, alternatives].map { $0.map(\.label).joined(separator: " ") }.joined(separator: "  or  ")
            }
        }

        // The sidebar observes modifier changes without a key-down equivalent.
        init(_ title: String, gesture: String) {
            self.title = title
            shortcuts = []
            label = gesture
        }
    }

    var rows: [Row] {
        switch self {
        case .organize:
            [
                Row("Archive or reopen", .archiveOrReopen),
                Row("Undo action or send", .undo, or: .undoKey),
                Row("Toggle read status", .toggleRead),
                Row("Mark read / unread", .markRead, .markUnread),
                Row("Mark or remove Priority", .changePriority),
                Row("Pin or unpin in Priority", .pin),
                Row("Snooze until 9 AM tomorrow", .snooze),
                Row("Pick a snooze date and time", .customSnooze),
                Row("Hide", .hide),
                Row("Move to Inbox", .moveToInbox),
            ]
        case .write:
            [
                Row("New message", .compose, or: .newMessage),
                Row("Switch sender", .nextSender, .previousSender),
                Row("Reply", .reply),
                Row("Edit reply recipients", .replyAll),
                Row("Forward latest email", .forwardEmail),
                Row("Full email editor", .fullEditor),
                Row("Team chat", .team),
                Row("Attach files", .attach),
                Row("Focus To, Cc or Bcc in reply", .focusTo, .focusCc, .focusBcc),
                Row("New line in message", .enter),
                Row("Leave the text field", .escape),
                Row("Send", .send),
                Row("Send & Archive", .sendAndArchive),
            ]
        case .rocket:
            [
                Row("Sync now", .sync),
                Row("Settings", .settings),
                Row("Keyboard shortcuts", .help, or: .showKeys),
            ]
        case .navigate:
            [
                Row("Previous / next", .up, .down, or: .previous, .next),
                Row("Open", .open, or: .enter),
                Row("Clear filters or go back", .escape),
                Row("Back / forward", .back, .forward),
                Row("Search", .startSearch, or: .search),
                Row("Quick Lookup / actions", .quickLookup, .lookupActions),
                Row("Search Gmail", .searchGmail),
                Row("Next / previous match", .nextMatch, .previousMatch),
                Row("Toggle avatar sidebar", .toggleSidebar),
            ]
        case .mailboxes:
            [
                Row("Priority / All", .priority, .all),
                Row("Archive", .archive),
                Row("Connections", .connections),
                Row(Page.drafts.rawValue, .drafts),
                Row("Newsletters / Updates", .newsletters, .updates),
                Row("Promotions", .promotions),
                Row("Show Gmail accounts", gesture: "Hold ⌥"),
            ]
        }
    }
}

struct KeysView: View {
    @Environment(\.dismiss) var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Keyboard shortcuts").font(.title2.weight(.medium))
            Text("Select a conversation or open it. Press Esc to leave a text field before using single keys.")
                .foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 20) {
                section(.organize)
                Divider()
                VStack(spacing: 18) {
                    section(.write)
                    section(.rocket)
                }
                Divider()
                VStack(spacing: 18) {
                    section(.navigate)
                    section(.mailboxes)
                }
            }.fixedSize(horizontal: false, vertical: true).padding(.vertical, 6)
            HStack {
                Text("Archive, read status, pins and Priority choices sync through Gmail. Snooze stays on this Mac.")
                    .font(.callout).foregroundStyle(
                        .secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.frame(width: 776).padding(24)
    }

    private func section(_ section: ShortcutSection) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(section.rawValue).font(.headline).padding(.bottom, 2)
            ForEach(section.rows, id: \.title) { row in
                HStack {
                    Text(row.title)
                    Spacer()
                    Key(row.label)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
