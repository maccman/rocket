import AppKit
import SwiftUI
import Testing

@testable import Rocket
@testable import RocketCore

@Test func shortcutBindingsAreDistinctAndCoveredByHelp() {
    let shortcuts = Shortcut.allCases
    for group in Dictionary(grouping: shortcuts, by: \.binding).values {
        #expect(group.count == 1, "Conflicting shortcuts: \(group)")
    }
    let rows = ShortcutSection.allCases.flatMap(\.rows)
    let documented = rows.flatMap(\.shortcuts)
    #expect(Set(documented) == Set(shortcuts))
    #expect(rows.filter { $0.shortcuts.isEmpty }.map(\.title) == ["Show Gmail accounts"])
    // Return and Escape have different roles in a text field and in the list.
    let shared = Dictionary(grouping: documented, by: { $0 }).filter { $0.value.count > 1 }
    #expect(Set(shared.keys) == [.enter, .escape])
}

@Test func shortcutHelpPreservesTheExistingKeyEquivalents() {
    #expect(
        ShortcutSection.organize.rows.map(\.label) == [
            "E", "⌘Z  or  Z", "U", "⇧I / ⇧U", "⇧P", "P", "L", "⇧L", "H", "I",
        ])
    #expect(
        ShortcutSection.write.rows.map(\.label) == [
            "C  or  ⌘N", "⌃Tab / ⌃⇧Tab", "R", "A", "F", "V", "T", "⇧⌘A", "⇧⌘T / ⇧⌘C / ⇧⌘B", "↵", "Esc", "⌘↵", "⇧⌘↵",
        ])
    #expect(ShortcutSection.rocket.rows.map(\.label) == ["⌘R", "⌘,", "?  or  ⌘/"])
    #expect(
        ShortcutSection.navigate.rows.map(\.label) == [
            "↑ ↓  or  K J", "O  or  ↵", "Esc", "⌘[ / ⌘]", "/  or  ⌘F", "⌘K / Tab", "⇧⌘F", "⌘G / ⇧⌘G", "⌃⌘S",
        ])
    #expect(ShortcutSection.mailboxes.rows.map(\.label) == ["⌘1 / ⌘2", "⌘3", "⌘4", "⌘5", "⌘7 / ⌘8", "⌘9", "Hold ⌥"])
}

@MainActor private func keyDown(
    _ text: String, code: UInt16, flags: NSEvent.ModifierFlags = [], unmodified: String? = nil,
    repeating: Bool = false, window: NSWindow? = nil
) -> NSEvent {
    NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window?.windowNumber ?? 0,
        context: nil, characters: text, charactersIgnoringModifiers: unmodified ?? text, isARepeat: repeating,
        keyCode: code)!
}

@Test @MainActor func shortcutMatchingUsesTypedHelpAndKeepsMenuKeysOutOfTheInbox() async {
    await withInbox { model in
        let question = keyDown("?", code: 44, flags: .shift, unmodified: "/")
        let search = keyDown("/", code: 44)
        let menu = keyDown("/", code: 44, flags: .command)
        #expect(!model.handleInboxKey(menu, editor: nil))
        #expect(model.handleInboxKey(question, editor: nil))
        #expect(model.showKeys && model.route.page == .inbox)
        model.showKeys = false
        #expect(model.handleInboxKey(search, editor: nil))
        #expect(model.route.page == .search)
    }
}

@Test @MainActor func shortcutRepeatsMoveTheListOnlyOutsideEditors() async throws {
    try await withInbox { model in
        let first = try #require(model.rows.first)
        let second = try #require(model.rows.dropFirst().first)
        let editor = NSTextView()
        editor.isEditable = true
        model.selection = first.id
        let down = keyDown("\u{f701}", code: 125, flags: [.numericPad, .function], repeating: true)
        let up = keyDown("\u{f700}", code: 126, repeating: true)
        let next = keyDown("J", code: 38, flags: .shift, repeating: true)
        let previous = keyDown("k", code: 40, repeating: true)
        for event in [down, up, next, previous] {
            #expect(!model.handleInboxKey(event, editor: editor))
        }
        #expect(model.selection == first.id)
        for (event, reverse) in [(down, up), (next, previous)] {
            #expect(model.handleInboxKey(event, editor: nil))
            #expect(model.selection == second.id)
            #expect(!model.handleInboxKey(keyDown("E", code: 14, flags: .shift, repeating: true), editor: nil))
            #expect(model.lookup(second.id) == second)
            #expect(model.handleInboxKey(reverse, editor: nil))
            #expect(model.selection == first.id)
        }
    }
}

@Test @MainActor func shortcutCompositionKeepsReturnAndEscapeInTheEditor() async throws {
    _ = NSApplication.shared
    let window = NSWindow(
        contentRect: NSRect(x: -5000, y: -5000, width: 300, height: 100),
        styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let editor = NSTextView()
    window.contentView = editor
    window.makeFirstResponder(editor)
    editor.setMarkedText(
        "あ", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    try #require(window.firstResponder === editor && editor.hasMarkedText())

    let escape = keyDown("\u{1b}", code: 53, window: window)
    let enter = keyDown("\u{3}", code: 76, flags: .numericPad, window: window)
    let archive = keyDown("\u{3}", code: 76, flags: [.command, .shift, .numericPad], window: window)
    try #require(archive.window === window)
    try await withInbox { model in
        model.showMailboxPage(.search, query: "November invoice")
        await model.runSearch()
        let first = try #require(model.rows.first)
        #expect(!model.handleInboxKey(enter, editor: editor))
        #expect(!model.handleInboxKey(escape, editor: editor))
        #expect(!archive.sendsAndArchives)
        #expect(window.firstResponder === editor && model.item == nil)
        editor.unmarkText()
        #expect(archive.sendsAndArchives)
        #expect(!model.handleInboxKey(archive, editor: editor))
        #expect(!keyDown("\r", code: 36, flags: .command).sendsAndArchives)
        #expect(!keyDown("\r", code: 0, flags: [.command, .shift]).sendsAndArchives)
        #expect(model.handleInboxKey(enter, editor: editor))
        #expect(model.item?.id == first.id && window.firstResponder !== editor)
    }
}

@Test @MainActor func senderShortcutsWrapWithoutMovingTheCaretOrReplacingTheDraft() async throws {
    _ = NSApplication.shared
    try await withInbox { model in
        let accounts = ["home@example.org", "work@example.org", "info@example.org"]
        model.db.mailboxes = accounts.map { Mailbox(email: $0, cursor: "1") }
        model.filterMailbox(accounts[1])
        model.compose(address: "sam@example.org")
        model.composing?.text = "Hi Sam"
        var draft = try #require(model.newMessage)
        #expect(draft.from == accounts[1])
        let window = ComposerWindow(hosting: ComposeView(m: model, draft: draft).environment(model.photos))
        defer { window.close() }
        let editor = try await window.focusedEditor()
        let caret = NSRange(location: 2, length: 0)
        editor.setSelectedRange(caret)

        let next = keyDown("\t", code: 48, flags: .control, window: window)
        let previous = keyDown("\u{19}", code: 48, flags: [.control, .shift], window: window)
        for (event, index) in [(next, 2), (next, 0), (previous, 2)] {
            NSApp.sendEvent(event)
            draft.from = accounts[index]
            #expect(model.newMessage == draft)
        }
        NSApp.sendEvent(keyDown("\t", code: 48, flags: .control, repeating: true, window: window))
        #expect(model.newMessage == draft)
        #expect(window.firstResponder === editor && editor.selectedRange() == caret)
        model.toggleLookup()
        NSApp.sendEvent(next)
        #expect(model.newMessage == draft)
        model.quickLookup = nil

        let escape = keyDown("\u{1b}", code: 53, window: window)
        NSApp.sendEvent(escape)
        #expect(model.newMessage == draft)
        NSApp.sendEvent(escape)
        #expect(model.newMessage == nil && model.db.drafts == [draft])
    }
}

@Test @MainActor func peopleKeysRespectCollapsedSectionsSearchAndTheReader() async throws {
    try await withInbox { model in
        let item = try #require(model.rows.first)
        let team = Samples.members[0]
        let other = Samples.members[1]
        model.db.directory = [other, team]
        model.db.teammates = [team.email]
        model.showMailboxPage(.people)
        let book = model.contactBook
        #expect(model.handleInboxKey(keyDown("", code: 125), editor: nil))
        #expect(book.handle == other.handle)
        book.teamExpanded = false
        #expect(model.handleInboxKey(keyDown("k", code: 40), editor: nil))
        #expect(book.handle == other.handle)
        book.query = "@maya"
        #expect(book.directory(in: model.db).selected == team)
        let escape = keyDown("\u{1b}", code: 53)
        #expect(model.handleInboxKey(escape, editor: nil))
        #expect(book.query.isEmpty && model.route.page == .people)
        model.open(item.id)
        #expect(model.handleInboxKey(escape, editor: nil))
        #expect(model.route.page == .people && model.item == nil)
        #expect(book.directory(in: model.db).selected == other)
    }
}
