import RocketCore
import SwiftUI

@MainActor extension NSEvent {
    var shortcutModifiers: ModifierFlags {
        modifierFlags.intersection([.command, .control, .option, .shift])
    }

    private static let shortcuts = Dictionary(uniqueKeysWithValues: Shortcut.allCases.map { ($0.binding, $0) })

    var rocketShortcut: Shortcut? {
        let flags = shortcutModifiers
        var modifiers: EventModifiers = []
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }

        let key: KeyEquivalent
        switch keyCode {
        case 36, 76: key = .return
        case 48: key = .tab
        case 53: key = .escape
        case 125: key = .downArrow
        case 126: key = .upArrow
        default:
            // Use the typed question mark even on layouts where it isn't Shift + slash.
            let helpKey = Shortcut.help.binding.key.character
            if modifiers.subtracting(.shift).isEmpty, characters == String(helpKey) { return .help }
            // Never interpret a control character from another key as Return or Escape.
            guard let text = charactersIgnoringModifiers?.lowercased(), text.count == 1,
                let character = text.first, let ascii = character.asciiValue, (32...126).contains(ascii),
                character != helpKey
            else { return nil }
            key = KeyEquivalent(character)
        }

        if let match = Self.shortcuts[KeyboardShortcut(key, modifiers: modifiers)] { return match }
        // Single keys also work with Shift unless a more specific shortcut wins.
        guard modifiers == .shift else { return nil }
        return Self.shortcuts[KeyboardShortcut(key, modifiers: [])]
    }

    var sendsAndArchives: Bool {
        !isARepeat && rocketShortcut == .sendAndArchive
            && (window?.firstResponder as? NSTextView)?.hasMarkedText() != true
    }

    // Consume Escape before a sheet's Cancel or Save & Close key equivalent.
    func leaveEditor(_ editor: NSText? = nil) -> Bool {
        guard shortcutModifiers.isEmpty, rocketShortcut == .escape,
            let editor = editor ?? window?.firstResponder as? NSText,
            editor.isEditable, (editor as? NSTextView)?.hasMarkedText() != true
        else { return false }
        window?.makeFirstResponder(nil)
        return true
    }
}

extension Model {
    // Keep single keys local to the inbox. A menu key equivalent would also fire while typing.
    func handleInboxKey(_ event: NSEvent, editor: NSText?) -> Bool {
        guard let shortcut = event.rocketShortcut else { return false }
        if messageDetailsID != nil {
            guard shortcut == .escape, event.shortcutModifiers.isEmpty else { return false }
            messageDetailsID = nil
            return true
        }
        // Only send the query in the focused search field. In particular, a
        // command in Quick Lookup must never submit a conversation search behind it.
        if shortcut == .searchGmail {
            guard !event.isARepeat, let editor = editor as? NSTextView, editor.isFieldEditor,
                !editor.hasMarkedText(), quickLookup != nil || gmailSearch == nil,
                let query = gmailQuery(from: quickLookup), query.text == editor.string.trimmed
            else { return false }
            searchGmail(query, from: quickLookup)
            return true
        }
        guard quickLookup == nil, composing == nil, recipientReview == nil, customSnooze == nil,
            !showKeys, error == nil
        else { return false }

        if shortcut == .undo || shortcut == .undoKey {
            guard !event.isARepeat else { return false }
            if let editor, editor.isEditable {
                // Send keeps the next-message field focused. Once typing starts, leave undo to AppKit.
                guard shortcut == .undo, let pendingSend,
                    firstMessage != nil || pendingSend.outgoing.belongs(to: item),
                    editor.string.isEmpty, (editor as? NSTextView)?.hasMarkedText() != true
                else { return false }
            }
            guard pendingSend != nil || (firstMessage == nil && !undoHistory.isEmpty) else { return false }
            undo()
            return true
        }
        if shortcut == .nextMatch || shortcut == .previousMatch {
            guard editor?.isEditable != true, firstMessage == nil, gmailSearch?.openingID == nil,
                let search = readerSearch, search.matches.count > 1
            else { return false }
            selectedMatch = search.adjacent(shortcut == .previousMatch ? -1 : 1)
            return true
        }
        guard event.shortcutModifiers.subtracting(.shift).isEmpty else { return false }

        if let editor, editor.isEditable {
            guard (editor as? NSTextView)?.hasMarkedText() != true else { return false }
            if route.page == .search, item == nil, shortcut == .enter, let first = active {
                event.window?.makeFirstResponder(nil)
                open(first.id)
                return true
            }
            return shortcut == .escape && (!showingContacts || route.thread != nil) && event.leaveEditor(editor)
        }

        // Holding a key may scroll the list, but must never archive the next row too.
        if event.isARepeat, ![.down, .up, .next, .previous].contains(shortcut) { return false }
        if firstMessage != nil {
            guard shortcut == .escape else { return false }
            leaveNewMessage()
            return true
        }
        switch shortcut {
        case .help: showKeys = true
        case .compose: compose()
        case .startSearch: startSearch()
        default:
            if showingContacts && route.thread == nil {
                switch shortcut {
                case .down, .next: contactBook.step(1, in: db)
                case .up, .previous: contactBook.step(-1, in: db)
                case .escape:
                    if contactBook.query.isEmpty { back() } else { contactBook.query = "" }
                default: return false
                }
            } else {
                return navigateInbox(shortcut)
            }
        }
        return true
    }

    private func navigateInbox(_ shortcut: Shortcut) -> Bool {
        if shortcut == .escape {
            if route.thread == nil && route.filters != .init() {
                route.filters = .init()
            } else if route.thread != nil || route.page != .inbox {
                back()
            }
            return true
        }
        guard let target = active else { return false }
        switch shortcut {
        case .down, .next: step(1)
        case .up, .previous: step(-1)
        case .enter, .open:
            guard item == nil else { return false }
            open(target.id)
        default:
            // active falls back to the first row for navigation, even after a selection disappears.
            guard (route.thread ?? selection) == target.id, gmailSearch?.openingID == nil,
                lookup(target.id) != nil
            else { return false }
            return performThreadKey(shortcut, on: target)
        }
        return true
    }

    private func performThreadKey(_ shortcut: Shortcut, on item: Item) -> Bool {
        switch shortcut {
        case .archiveOrReopen where item.bucket == .closed: move(item, to: .needs)
        case .archiveOrReopen: move(item, to: .closed, advance: true)
        case .customSnooze: customSnooze = item
        case .snooze: snooze(item, until: Snooze.tomorrow(), advance: true)
        case .hide where item.bucket != .hidden: move(item, to: .hidden)
        case .markRead:
            if item.unread { toggleRead(item) }
        case .moveToInbox where !item.inInbox || route.page.isMailSection:
            move(item, to: item.bucket.isFiltered || route.page.isMailSection ? .inbox : .needs)
        case .toggleRead: toggleRead(item)
        case .markUnread:
            if !item.unread {
                toggleRead(item)
            } else if route.thread == item.id, item.lastReadPostID != conversations.latest(in: item)?.id {
                // The shortcut can arrive before a visible reply has cleared its dot.
                edit(item.id) { setReadStatus(&$0, read: false) }
            }
        case .changePriority:
            guard let action = priorityAction(item) else { return false }
            correctPriority(item, to: action == .priority)
        case .pin where item.inInbox: togglePin(item)
        case .reply, .team:
            guard item.source == .gmail else { return false }
            focusComposer(for: item, team: shortcut == .team)
        case .replyAll where item.usesTimeline:
            focusComposer(for: item, team: false, reviewRecipients: true)
        case .fullEditor where item.source == .gmail && !item.sample:
            compose(reply: item)
        case .forwardEmail where item.usesTimeline && !item.sample:
            forwardEmail(item)
        default: return false
        }
        return true
    }
}
