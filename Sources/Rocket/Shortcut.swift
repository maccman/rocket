import SwiftUI

/// One entry per key equivalent. Only menu commands are installed globally.
/// The inbox monitor and focused controls decide when to handle the others.
enum Shortcut: CaseIterable {
    case newMessage, quickLookup, search, sync, toggleSidebar, back, forward, showKeys
    case priority, all, archive, connections, drafts, newsletters, updates, promotions

    case archiveOrReopen, undo, undoKey, toggleRead, markRead, markUnread, changePriority, pin
    case snooze, customSnooze, hide, moveToInbox
    case compose, reply, replyAll, forwardEmail, fullEditor, team
    case help, up, down, previous, next, open, enter, escape, startSearch, searchGmail, nextMatch, previousMatch

    // These are owned by the editor, Quick Lookup or macOS.
    case nextSender, previousSender, attach, focusTo, focusCc, focusBcc, send, sendAndArchive, lookupActions, settings

    var binding: KeyboardShortcut {
        switch self {
        case .newMessage: .init("n")
        case .quickLookup: .init("k")
        case .search: .init("f")
        case .sync: .init("r")
        case .toggleSidebar: .init("s", modifiers: [.control, .command])
        case .back: .init("[")
        case .forward: .init("]")
        case .showKeys: .init("/")
        case .priority: .init("1")
        case .all: .init("2")
        case .archive: .init("3")
        case .connections: .init("4")
        case .drafts: .init("5")
        case .newsletters: .init("7")
        case .updates: .init("8")
        case .promotions: .init("9")

        case .archiveOrReopen: .init("e", modifiers: [])
        case .undo: .init("z")
        case .undoKey: .init("z", modifiers: [])
        case .toggleRead: .init("u", modifiers: [])
        case .markRead: .init("i", modifiers: .shift)
        case .markUnread: .init("u", modifiers: .shift)
        case .changePriority: .init("p", modifiers: .shift)
        case .pin: .init("p", modifiers: [])
        case .snooze: .init("l", modifiers: [])
        case .customSnooze: .init("l", modifiers: .shift)
        case .hide: .init("h", modifiers: [])
        case .moveToInbox: .init("i", modifiers: [])
        case .compose: .init("c", modifiers: [])
        case .reply: .init("r", modifiers: [])
        case .replyAll: .init("a", modifiers: [])
        case .forwardEmail: .init("f", modifiers: [])
        case .fullEditor: .init("v", modifiers: [])
        case .team: .init("t", modifiers: [])
        case .help: .init("?", modifiers: [])
        case .up: .init(.upArrow, modifiers: [])
        case .down: .init(.downArrow, modifiers: [])
        case .previous: .init("k", modifiers: [])
        case .next: .init("j", modifiers: [])
        case .open: .init("o", modifiers: [])
        case .enter: .init(.return, modifiers: [])
        case .escape: .init(.escape, modifiers: [])
        case .startSearch: .init("/", modifiers: [])
        case .searchGmail: .init("f", modifiers: [.command, .shift])
        case .nextMatch: .init("g")
        case .previousMatch: .init("g", modifiers: [.command, .shift])

        case .nextSender: .init(.tab, modifiers: .control)
        case .previousSender: .init(.tab, modifiers: [.control, .shift])
        case .attach: .init("a", modifiers: [.command, .shift])
        case .focusTo: .init("t", modifiers: [.command, .shift])
        case .focusCc: .init("c", modifiers: [.command, .shift])
        case .focusBcc: .init("b", modifiers: [.command, .shift])
        case .send: .init(.return)
        case .sendAndArchive: .init(.return, modifiers: [.command, .shift])
        case .lookupActions: .init(.tab, modifiers: [])
        case .settings: .init(",")
        }
    }

    var keycaps: [String] {
        let shortcut = binding
        var keys: [String] = []
        if shortcut.modifiers.contains(.control) { keys.append("⌃") }
        if shortcut.modifiers.contains(.option) { keys.append("⌥") }
        if shortcut.modifiers.contains(.shift) { keys.append("⇧") }
        if shortcut.modifiers.contains(.command) { keys.append("⌘") }
        switch shortcut.key {
        case .upArrow: keys.append("↑")
        case .downArrow: keys.append("↓")
        case .return: keys.append("↵")
        case .escape: keys.append("Esc")
        case .tab: keys.append("Tab")
        default: keys.append(shortcut.key.character.uppercased())
        }
        return keys
    }

    var label: String { keycaps.joined() }
}
