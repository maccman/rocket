import AppKit
import SwiftUI
import Testing

@testable import Rocket
@testable import RocketCore

// Exercise the window-scoped key monitors without taking keyboard focus from the user.
final class ComposerWindow: NSWindow {
    override var isKeyWindow: Bool { true }

    convenience init(hosting view: some View) {
        self.init(
            contentRect: NSRect(x: -5000, y: -5000, width: 760, height: 540),
            styleMask: .borderless, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        contentView = NSHostingView(rootView: view)
        orderBack(nil)
    }

    func focusedEditor() async throws -> NSTextView {
        for _ in 0..<40 where !(firstResponder is NSTextView) {
            try await Task.sleep(for: .milliseconds(50))
        }
        return try #require(firstResponder as? NSTextView)
    }

    func pressReturn() throws {
        try typeKey("\r", code: 36)
    }

    func typeKey(_ key: String, code: UInt16) throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: windowNumber,
                context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
        // Route typing to this offscreen window without making it the app's key window.
        sendEvent(event)
    }
}

private struct SampleComposer: View {
    @State var text: String
    let selection: Binding<DraftSelection>
    @FocusState private var editing: Bool

    var body: some View {
        MessageEditor(placeholder: "Message", text: $text, selection: selection)
            .focused($editing).onAppear { editing = true }
    }
}

@Test @MainActor func typingBetweenWordsDoesNotReplayAnOldCaret() async throws {
    _ = NSApplication.shared
    let prefix = "We have "
    let suffix = "the invoice.\nThanks!"
    let text = prefix + suffix
    // Let text refresh between keys while the parent still has the selection
    // from the initial click. Replaying it would insert "tnes" instead of "sent".
    var snapshot = DraftSelection()
    snapshot.editor = TextSelection(insertionPoint: text.index(text.startIndex, offsetBy: prefix.count))
    let window = ComposerWindow(hosting: SampleComposer(text: text, selection: .constant(snapshot)))
    defer { window.close() }
    let editor = try await window.focusedEditor()
    editor.setSelectedRange(NSRange(location: prefix.utf16.count, length: 0))
    var typed = prefix
    for (letter, code) in [("s", 1), ("e", 14), ("n", 45), ("t", 17), (" ", 49)] {
        try window.typeKey(letter, code: UInt16(code))
        typed += letter
        try await Task.sleep(for: .milliseconds(50))
        #expect(editor.selectedRange() == NSRange(location: typed.utf16.count, length: 0))
    }
    #expect(editor.string == typed + suffix)
}

@Test @MainActor func explicitCaretMovesAreConsumedAndManualSelectionsRemainReadable() {
    let text = "Hi @anna there"
    let handle = text.range(of: "@anna")!
    var selection = DraftSelection()
    let insertion = TextSelection(insertionPoint: handle.upperBound)
    selection.value = insertion
    #expect(selection.editor == insertion)
    selection.editor = insertion
    #expect(selection.editor == nil)
    let highlight = TextSelection(range: handle)
    selection.editor = highlight
    selection.editor = nil
    #expect(selection.value == highlight)
    #expect(selection.editor == nil)
    selection.value = nil
    #expect(selection.value == nil)
}

@Test @MainActor func returnInAnInlineReplyInsertsBlankLinesWithoutSending() async throws {
    _ = NSApplication.shared
    try await withInbox { model in
        var item = Samples.support()
        let audience = try #require(model.db.conversation(for: item).replyAudience)
        item.write("Hi Anna,Thanks!", for: audience)
        model.db.items = [item]
        model.focusComposer(for: item, team: false)
        let window = ComposerWindow(hosting: ConversationView(m: model, item: item).environment(model.photos))
        defer { window.close() }

        let editor = try await window.focusedEditor()
        try #require(editor.string == item.text(for: audience))
        editor.setSelectedRange(NSRange(location: 8, length: 0))
        try window.pressReturn()
        try window.pressReturn()
        #expect(editor.selectedRange().location == 10)
        #expect(window.firstResponder === editor)
        #expect(model.pendingSend == nil)
        let updated = try #require(model.item)
        let reply = try model.db.conversation(for: updated).draft(for: audience)
        #expect(reply.text == "Hi Anna,\n\nThanks!")
    }
}

@Test @MainActor func escapeKeepsNewMessageOpenAndSendAndArchiveCanBeUndone() async throws {
    _ = NSApplication.shared
    try await withInbox { model in
        model.db.mailboxes = [Mailbox(email: "me@example.org", cursor: "1")]
        model.compose(address: "sam@example.org")
        model.composing?.text = "Hi Sam,Checking in"
        var draft = try #require(model.composing)
        let window = ComposerWindow(hosting: ComposeView(m: model, draft: draft).environment(model.photos))
        defer { window.close() }

        @MainActor func press(_ key: String, _ flags: NSEvent.ModifierFlags = [], repeating: Bool = false) throws {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                    windowNumber: window.windowNumber,
                    context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: repeating,
                    keyCode: key == "\r" ? 36 : 53))
            NSApp.sendEvent(event)
        }

        let editor = try await window.focusedEditor()
        editor.setSelectedRange(NSRange(location: 7, length: 0))
        try window.pressReturn()
        draft.text = "Hi Sam,\nChecking in"
        for _ in 0..<40 where model.composing != draft {
            try await Task.sleep(for: .milliseconds(50))
        }
        try press("\u{1b}")
        #expect(!(window.firstResponder is NSText))
        #expect(model.composing == draft)
        try press("\r", [.command, .shift], repeating: true)
        try press("\r", [.command, .shift, .option])
        #expect(model.pendingSend == nil)
        try press("\r", [.command, .shift])
        let pending = try #require(model.pendingSend)
        #expect(pending.message.subject == "Hi Sam,")
        #expect(pending.outgoing.archive && pending.message.text == draft.text)
        model.undoSend(pending.id)
        #expect(model.composing?.text == draft.text && model.composing?.archiveAfterSend == nil)
        await pending.job.value
    }
}

extension Model {
    @discardableResult fileprivate func press(
        _ key: String, flags: NSEvent.ModifierFlags = [], repeating: Bool = false, editor: NSText? = nil
    ) -> Bool {
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
            context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: repeating,
            keyCode: key == "\r" ? 36 : key == "\u{1b}" ? 53 : 0)!
        return handleInboxKey(event, editor: editor)
    }
}

@Test @MainActor func shortcutsArchiveOnlyTheSelectedConversationAndUndoInPlace() async throws {
    try await withInbox { m in
        let original = try #require(m.rows.first)
        #expect(!m.press("e"))
        m.selection = "gone"
        #expect(!m.press("e"))
        #expect(m.lookup(original.id) == original)
        m.selection = original.id
        #expect(m.press("e"))
        #expect(m.lookup(original.id)?.bucket == .closed)
        let next = try #require(m.rows.first?.id)
        #expect(m.item == nil && m.selection == next)
        #expect(!m.press("e", repeating: true))
        #expect(m.lookup(next)?.inInbox == true)
        m.press("z")
        #expect(m.lookup(original.id) == original && m.selection == original.id)
        m.press("o")
        m.press("e")
        #expect(m.item?.id == next && m.lookup(original.id)?.bucket == .closed)
        #expect(!m.press("e", repeating: true))
        #expect(m.item?.inInbox == true)
        m.press("z")
        #expect(m.item?.id == original.id && m.item?.inInbox == true)
        m.press("e")
        m.showMailboxPage(.archive)
        m.open(original.id)
        m.press("e")
        #expect(m.lookup(original.id)?.inInbox == true)
        m.press("z")
        #expect(m.item?.id == original.id && m.item?.bucket == .closed)
    }
}

@Test(arguments: ["e", "l"]) @MainActor
func archiveAndSnoozeKeepReadingInOrderUntilTheListIsEmpty(_ key: String) async throws {
    try await withInbox { m in
        m.chooseScope(.all)
        m.db.items = Array(m.rows.prefix(3))
        let list = m.rows
        try #require(list.count == 3)
        m.open(list[1].id)
        m.press(key)
        #expect(m.item?.id == list[2].id && m.item?.unread == false)
        #expect(!m.press(key, repeating: true))
        #expect(m.item?.id == list[2].id)
        m.press(key)
        #expect(m.item?.id == list[0].id)
        m.press(key)
        #expect(m.rows.isEmpty && m.item == nil && m.selection == nil)
        #expect(!m.press(key))
        m.press("z")
        #expect(m.item?.id == list[0].id && m.item?.inInbox == true)
    }
}

func priorityFixtures() -> [Item] {
    (0..<13).map { i in
        Item(
            id: "report:test-\(i)", source: .local, sender: "Local", title: "Action \(i)",
            posts: [Post("Service", "Action needed \(i)")], destination: .agent)
    }
}

@Test(arguments: ["e", "l"]) @MainActor
func archiveAndSnoozeOpenTheNewRowAtThePriorityLimit(_ key: String) async throws {
    try await withInbox { m in
        m.chooseScope(.priority)
        m.db.items += priorityFixtures()
        try #require(m.priorityRemainder > 0)
        let last = try #require(m.rows.last)
        m.open(last.id)
        m.press(key)
        let next = try #require(m.rows.last)
        #expect(m.item?.id == next.id && next.id != last.id)
        m.press("\u{1b}")
        #expect(m.item == nil && m.selection == next.id && m.inboxScope == .priority)
    }
}

@Test(arguments: ["e", "l"]) @MainActor
func archiveAndSnoozeAdvanceEvenWhenSearchStillMatchesTheThread(_ key: String) async throws {
    try await withInbox { m in
        m.showMailboxPage(.search, query: "launch")
        await m.runSearch()
        let results = m.rows
        try #require(results.count >= 2)
        m.selection = results[0].id
        m.press(key)
        await m.runSearch()
        #expect(m.item == nil && m.selection == results[1].id)
        m.press("z")
        await m.runSearch()
        m.open(results[0].id)
        m.press(key)
        await m.runSearch()
        #expect(m.item?.id == results[1].id)
        #expect(m.rows.first?.id == results[0].id)
        #expect(m.rows.first?.bucket == (key == "e" ? .closed : .later))
    }
}

@Test @MainActor func snoozeShortcutReschedulesInLaterWithoutLeavingTheThread() async throws {
    try await withInbox { m in
        let first = try #require(m.rows.first)
        let second = try #require(m.rows.dropFirst().first)
        m.snooze(first, until: .now.addingTimeInterval(1800))
        m.snooze(second, until: .now.addingTimeInterval(3600))
        m.showMailboxPage(.later)
        m.open(first.id)
        #expect(m.press("l"))
        #expect(m.item?.id == first.id && m.item?.wake == Snooze.tomorrow())
    }
}

@Test @MainActor func shortcutsLeaveEditingLookupAndModifiedKeysAlone() async throws {
    try await withInbox { m in
        let row = try #require(m.rows.first)
        m.open(row.id)
        let original = m.item
        let editor = NSTextView()
        editor.isEditable = true
        for key in "eiuspc/ohlywdratfvz?" {
            #expect(!m.press(String(key), editor: editor))
        }
        for flag in [NSEvent.ModifierFlags.command, .control, .option] {
            #expect(!m.press("e", flags: flag))
        }
        m.toggleLookup()
        #expect(!m.press("e"))
        m.toggleLookup()
        m.press("?")
        #expect(m.showKeys && !m.press("e"))
        m.showKeys = false
        m.press("c")
        #expect(m.newMessage != nil && !m.press("e"))
        m.leaveNewMessage()
        #expect(m.item == original)
        editor.isEditable = false
        #expect(m.press("e", editor: editor))
        #expect(m.lookup(row.id)?.bucket == .closed)
    }
}

@Test @MainActor func selectedSearchResultsAcceptThreadKeysAfterLeavingSearch() async throws {
    try await withInbox { m in
        m.press("/")
        #expect(m.route.page == .search && m.focusSearch == 1)
        m.route.query = "November invoice"
        await m.runSearch()
        let result = try #require(m.rows.first)
        let editor = NSTextView()
        editor.isEditable = true
        #expect(!m.press("e", editor: editor))
        #expect(m.press("\u{1b}", editor: editor))
        m.press("j")
        #expect(m.selection == result.id)
        m.press("e")
        #expect(m.lookup(result.id)?.bucket == .closed)
        m.press("z")
        #expect(m.lookup(result.id) == result && m.route.page == .search)
        await m.runSearch()
        #expect(m.press("\r", editor: editor))
        #expect(m.item?.id == result.id)
    }
}

@Test @MainActor func markUnreadWhileAReadIsPendingKeepsThatReplyUnread() async throws {
    try await withInbox { m in
        var db = linkedInbox()
        var discussion = db.items.removeLast()
        let item = db.items[0]
        m.db = db
        m.appActive = true
        m.open(item.id)
        // Linked mail can have the same timestamp as the message already in view.
        discussion.posts[0].date = item.date
        m.mergeMail([discussion])
        let posts = m.db.conversation(for: item).posts
        try #require(m.item?.unreadReply(in: posts) == discussion.revision)
        #expect(m.press("U", flags: .shift))
        m.readVisibleReply(in: item.id, postID: discussion.revision)
        #expect(m.item?.unread == true && m.undoHistory.isEmpty)
    }
}

@Test @MainActor func shortcutsOrganizeLocallyWithoutOpeningMail() async throws {
    try await withInbox { m in
        let row = try #require(m.rows.first { $0.unread })
        m.selection = row.id
        m.press("I", flags: .shift)
        m.press("I", flags: .shift)
        #expect(m.lookup(row.id)?.unread == false)
        m.press("U", flags: .shift)
        m.press("U", flags: .shift)
        #expect(m.lookup(row.id)?.unread == true)
        m.press("u")
        #expect(m.lookup(row.id)?.unread == false)
        #expect(!m.press("s"))
        #expect(m.press("p"))
        #expect(m.item == nil && m.lookup(row.id)?.pinned == true)
        m.press("L", flags: .shift)
        #expect(m.customSnooze?.id == row.id && !m.press("e"))
        m.customSnooze = nil
        m.press("l")
        #expect(m.lookup(row.id)?.bucket == .later && m.lookup(row.id)?.wake == Snooze.tomorrow())
        m.press("z")
        m.press("h")
        #expect(m.lookup(row.id)?.bucket == .hidden)
        m.showMailboxPage(.hidden)
        m.selection = row.id
        m.press("i")
        #expect(m.lookup(row.id)?.bucket == .inbox)
        m.db.items = []
        #expect(!m.press("e"))
    }
}

@Test @MainActor func messageDetailsProtectTheThreadFromInboxShortcuts() async {
    await withInbox { m in
        let item = Samples.support()
        m.db.items = [item]
        m.open(item.id)
        m.messageDetailsID = item.posts[0].id
        #expect(!m.press("e") && !m.press("c"))
        #expect(m.item?.bucket == item.bucket && m.composing == nil)
        #expect(m.press("\u{1b}"))
        #expect(m.messageDetailsID == nil && m.item?.id == item.id)

        m.messageDetailsID = item.posts[3].id
        m.back()
        #expect(m.messageDetailsID == nil)
    }
}

@Test(arguments: ["saved", "report:example"]) @MainActor
func agentHistoryAndReportsOpenWithoutReplyActions(id: String) async throws {
    try await withInbox { m in
        let item = Item(
            id: id, source: .codex, sender: "Codex", title: "Review", posts: [Post("Codex", "Ready")],
            destination: .agent)
        m.db.items = [item]
        m.toggleLookup()
        let lookup = try #require(m.quickLookup)
        lookup.scope = .agents
        await lookup.search(in: m)
        let row = try #require(lookup.rows(in: m, compact: false).first)
        #expect(!m.choices(row).contains(.reply))
        m.performLookup(row)
        #expect(m.item?.posts == item.posts)
        #expect(!m.press("r"))
        #expect(!m.press("t"))
        #expect(m.focusCompose == nil)
    }
}

@Test @MainActor func replyKeysPreserveSenderOnlyAndFocusTheCorrectAudience() async throws {
    try await withInbox { m in
        var item = Samples.support()
        let customer = Audience.customer(postID: item.posts[3].id)
        let recipients = try #require(m.db.conversation(for: item).recipients(for: customer, senderOnly: true))
        item.write("Personal", for: customer, recipients: recipients)
        m.db.items = [item]
        m.selection = item.id
        m.press("t")
        #expect(m.focusCompose?.audience == .team)
        m.press("a")
        #expect(m.focusCompose == .init(thread: item.id, audience: customer, reviewRecipients: true))
        m.recipientReview = .init(id: customer)
        #expect(!m.press("e") && !m.press("c") && !m.press("\u{1b}"))
        #expect(m.item?.id == item.id)
        m.recipientReview = nil
        m.press("r")
        #expect(m.focusCompose == .init(thread: item.id, audience: customer))
        #expect(m.item?.draftRecipients?[customer.key] == recipients)
        #expect(!m.press("f") && !m.press("v"))
        #expect(m.composing == nil && m.pendingSend == nil)
    }
}

@Test @MainActor func forwardAndReplyKeysRespectTheOriginalMailboxAndPrivateMessages() async throws {
    try await withInbox { m in
        var mail = Samples.support()
        let account = try #require(mail.mailAccount)
        let mailbox = Mailbox(email: account, cursor: "1")
        m.db.mailboxes = [Mailbox(email: "other@example.org", cursor: "2"), mailbox]
        m.db.directory = Samples.members
        m.db.teammates = Set(Samples.members.map(\.email))
        mail.destination = .gmail(
            thread: "test", to: "anna@pine.example", messageID: "<one@pine.example>", subject: mail.title)
        mail.id = mailbox.threadID("test")
        mail.write("Internal draft", for: .team)
        m.db.items = [mail]
        m.chooseScope(.all)
        m.selection = mail.id
        for key in ["y", "w", "d"] { #expect(!m.press(key)) }
        #expect(m.lookup(mail.id) == mail)
        m.press("v")
        #expect(m.composing?.thread == "test" && m.composing?.from == account)
        #expect(!m.press("e"))
        m.composing = nil
        m.press("f")
        let draft = try #require(m.newMessage)
        #expect(draft.from == account && draft.to.isEmpty && draft.cc.isEmpty && draft.bcc.isEmpty)
        #expect(draft.subject == "Fwd: November invoice" && draft.text.hasSuffix(mail.posts[3].messageText))
        #expect(draft.files.isEmpty && draft.references.isEmpty && draft.intent == nil)
        #expect(!draft.text.contains("Internal draft"))
        for post in mail.notes + mail.posts where post.id != mail.posts[3].id {
            #expect(!draft.text.contains(post.text))
        }
        #expect(m.pendingSend == nil)
        m.leaveNewMessage()
        mail.posts = [try #require(mail.posts.last)]
        #expect(m.db.conversation(for: mail).forwardDraft() == nil)
        mail.posts[0].mail?.teamReference = "linked"
        #expect(Conversation(item: mail, linked: [], team: []).forwardDraft() == nil)
    }
}

@Test @MainActor func undoShortcutCancelsThePendingSendBeforeUndoingAMove() async throws {
    try await withInbox { m in
        let item = Samples.support()
        let audience = Audience.customer(postID: item.posts[3].id)
        m.open(item.id)
        let original = try #require(m.item)
        m.edit(original.id) { $0.write("Sample reply", for: audience) }
        let current = try #require(m.item)
        try m.queueSend(m.db.conversation(for: current).draft(for: audience), delay: .seconds(60))
        #expect(m.pendingSend != nil)
        m.press("a")
        #expect(m.focusCompose == nil)
        m.press("e")
        #expect(m.lookup(item.id)?.bucket == .closed)
        m.press("z")
        #expect(m.pendingSend == nil && m.item?.bucket == .closed)
        #expect(m.focusCompose?.audience == audience)
        #expect(m.item?.text(for: audience) == "Sample reply")
    }
}

@Test @MainActor func priorityShortcutUpdatesReaderListBadgesAndUndoesOnlyTheFeedback() async throws {
    try await withInbox { m in
        let box = Mailbox(email: "me@example.org", cursor: "1")
        m.db.mailboxes = [box]
        var post = Post("Sam", "Revised figures", id: "m1")
        post.mail = Envelope(
            from: "sam@example.org", to: [box.email], cc: [], replyTo: [],
            messageID: "m1", references: [], attachments: [])
        var mail = Item(
            id: box.threadID("1"), source: .gmail, sender: "Sam", title: "Revised figures",
            posts: [post], destination: .gmail(thread: "1", to: "sam@example.org", messageID: "m1", subject: ""),
            revision: post.id)
        mail.mailAccount = box.email
        m.db.items = [mail]
        m.selection = mail.id
        #expect(m.rows == [mail] && m.overview.priorityUnread == 1)
        #expect(m.press("p", flags: .shift))
        #expect(m.rows.isEmpty && m.overview.priorityUnread == 0 && m.overview.unread == 1)
        #expect(m.db.priorityCorrections?.count == 1)
        m.db.emphasizePriority(mail)
        m.edit(mail.id) { $0.reason = "Late AI review" }
        #expect(m.press("z"))
        #expect(m.rows.first?.reason == "Late AI review" && m.overview.priorityUnread == 1)
        #expect(m.db.priorityCorrections == nil)
        m.open(mail.id)
        #expect(m.press("p", flags: .shift))
        #expect(m.item == nil && m.rows.isEmpty)
        m.chooseScope(.all)
        let restored = try #require(m.rows.first)
        #expect(restored.id == mail.id && m.priorityAction(restored) == .priority)
        m.selection = mail.id
        #expect(m.press("p", flags: .shift))
        #expect(m.db.priorityCorrections?.count == 1 && m.overview.priorityUnread == 0)
        #expect(m.press("z"))
        #expect(m.db.priorityCorrections?.last?.priority == false)
        m.press("p")
        #expect(m.priorityAction(m.rows[0]) == nil)
        #expect(!m.press("p", flags: .shift))
        m.press("p")
        m.press("e")
        m.press("z")
        #expect(m.lookup(mail.id)?.priorityOverride == false && m.db.priorityCorrections?.count == 1)
        // Linked team discussions update the parent without changing its Gmail revision.
        m.correctPriority(mail, to: true)
        m.edit(mail.id) { $0.receiveTeamReply() }
        m.undo()
        let reply = try #require(m.lookup(mail.id))
        #expect(reply.priorityOverride == nil && m.inboxFocus.includes(reply, at: m.clock))
        #expect(m.db.priorityCorrections?.last?.priority == false)
    }
}

@Test @MainActor func priorityHoverKeepsKeyboardSelectionOnTheUnaffectedRow() async throws {
    try await withInbox { m in
        let box = Mailbox(email: "me@example.org", cursor: "1")
        m.db.mailboxes = [box]
        m.db.items = (1...3).map { n in
            var mail = Item(
                id: box.threadID("\(n)"), source: .gmail, sender: "Updates", title: "News",
                posts: [Post("Updates", "Report \(n)", id: "m\(n)")],
                destination: .gmail(thread: "\(n)", to: "team@example.org", messageID: "m\(n)", subject: ""),
                revision: "m\(n)")
            mail.mailAccount = box.email
            return mail
        }
        let first = try #require(m.rows.first)
        let last = try #require(m.rows.last)
        m.selection = first.id
        m.correctPriority(last, to: false)
        #expect(m.selection == first.id)
        m.undo()
        #expect(m.selection == first.id)
        #expect(m.press("u"))
        #expect(m.lookup(first.id)?.unread == false && m.lookup(last.id)?.unread == true)
    }
}

@Test @MainActor func matchShortcutsOnlyNavigateAnOpenSearchOutsideEditors() async throws {
    try await withInbox { m in
        let id = "sample-support"
        m.open(id)
        #expect(!m.press("g", flags: .command))
        m.showMailboxPage(.search, query: "invoice number")
        #expect(!m.press("g", flags: .command))
        m.open(id)
        let search = try #require(m.readerSearch)
        #expect(m.press("g", flags: .command))
        #expect(m.readerSearch?.index == 1)
        #expect(m.press("G", flags: [.shift, .command]))
        #expect(m.readerSearch?.current.id == search.current.id)
        #expect(m.press("g", flags: [.shift, .command]))
        #expect(m.readerSearch?.current.context == "Only you")
        let editor = NSTextView()
        editor.isEditable = true
        #expect(!m.press("g", flags: .command, editor: editor))
        #expect(!m.press("g", flags: [.option, .command]))
        m.toggleLookup()
        #expect(!m.press("g", flags: .command))
        m.toggleLookup()
        m.closeSearch()
        #expect(!m.press("G", flags: [.command, .shift]))
    }
}

@Test @MainActor func commandZWalksBackLocalActionsAcrossNoticesAndNavigation() async throws {
    try await withInbox { m in
        m.chooseScope(.all)
        let first = try #require(m.rows.first)
        m.selection = first.id
        var snapshots = [Item]()
        for key in ["p", "u", "e"] {
            snapshots.append(try #require(m.lookup(first.id)))
            #expect(m.press(key))
        }
        #expect(m.lookup(first.id)?.bucket == .closed)
        m.showMailboxPage(.archive)
        m.notify("Sync complete")
        #expect(m.reversal == nil)
        for expected in snapshots.reversed() {
            #expect(m.press("z", flags: .command))
            #expect(m.lookup(first.id) == expected)
            #expect(m.route.page == .inbox && m.selection == first.id)
        }
        #expect(!m.press("z", flags: .command))
        #expect(!m.press("z"))
    }
}

@Test @MainActor func commandZLeavesEditorsModifiersAndOverlaysAlone() async throws {
    try await withInbox { m in
        let first = try #require(m.rows.first)
        m.togglePin(first)
        let editor = NSTextView()
        editor.isEditable = true
        #expect(!m.press("z", flags: .command, editor: editor))
        editor.string = "typing"
        #expect(!m.press("z", flags: .command, editor: editor))
        #expect(!m.press("z", flags: .command, repeating: true))
        for extra in [NSEvent.ModifierFlags.option, .control, .shift] {
            #expect(!m.press("z", flags: [.command, extra]))
        }
        m.toggleLookup()
        #expect(!m.press("z", flags: .command))
        m.toggleLookup()
        m.compose()
        #expect(!m.press("z", flags: .command))
        m.leaveNewMessage()
        m.customSnooze = first
        #expect(!m.press("z", flags: .command))
        m.customSnooze = nil
        #expect(m.lookup(first.id)?.pinned != first.pinned)
        editor.isEditable = false
        #expect(m.press("Z", flags: [.command, .capsLock], editor: editor))
        #expect(m.lookup(first.id) == first)
    }
}

@Test @MainActor func commandZCancelsReplyFromEmptyComposerWithoutConsumingEarlierHistory() async throws {
    try await withInbox { m in
        var mail = Samples.support()
        mail.write("Team update", for: .team)
        m.db.items = [mail]
        m.open(mail.id)
        m.togglePin(try #require(m.item))
        let draft = try m.db.conversation(for: mail).draft(for: .team)
        try m.queueSend(draft, delay: .seconds(60))
        let pending = try #require(m.pendingSend)
        let editor = NSTextView()
        editor.isEditable = true
        #expect(!m.press("z", editor: editor))
        editor.string = "Another message"
        #expect(!m.press("z", flags: .command, editor: editor))
        #expect(m.pendingSend?.id == pending.id)
        editor.string = ""
        #expect(m.press("z", flags: .command, editor: editor))
        #expect(m.pendingSend == nil && pending.job.isCancelled)
        #expect(m.item?.text(for: .team) == "Team update" && m.focusCompose?.audience == .team)
        #expect(m.item?.pinned != mail.pinned)
        #expect(m.press("z", flags: .command))
        #expect(m.item?.pinned == mail.pinned)
        #expect(m.item?.posts == mail.posts)
    }
}

@Test @MainActor func commandZCancelsFirstMessageEvenWithFocusedEditor() async throws {
    try await withInbox { m in
        var draft = MailDraft()
        draft.from = "me@example.org"
        draft.to = "reader@example.org"
        draft.subject = "Hello"
        draft.text = "First message"
        m.db.mailboxes = [Mailbox(email: draft.from, cursor: "1")]
        try m.queueSend(draft, delay: .seconds(60)) {
            Issue.record("Unexpected send")
            throw Problem("Unexpected send")
        }
        m.previewSendID = draft.id
        let pending = try #require(m.pendingSend)
        let editor = NSTextView()
        editor.isEditable = true
        #expect(m.firstMessage != nil)
        #expect(m.press("z", flags: .command, editor: editor))
        await pending.job.value
        #expect(m.pendingSend == nil && m.firstMessage == nil && m.newMessage == draft)
        #expect(m.db.drafts == [draft])
        #expect(!m.press("z", flags: .command, editor: editor))
    }
}

@Test @MainActor func commandZDoesNotOverwriteNewerMailOrReapplyExpiredSnoozes() async throws {
    try await withInbox { m in
        let first = try #require(m.rows.first)
        let second = try #require(m.rows.dropFirst().first)
        m.togglePin(first)
        m.move(second, to: .closed, rule: Rule(second.source, sender: second.sender, bucket: .closed))
        m.edit(second.id) { $0.receiveTeamReply() }
        let updated = m.lookup(second.id)
        #expect(m.press("z", flags: .command))
        #expect(m.lookup(second.id) == updated && m.db.rules.isEmpty)
        let wake = Date.now.addingTimeInterval(60)
        m.snooze(second, until: wake)
        m.db.wakeDue(wake)
        let awake = try #require(m.lookup(second.id))
        #expect(m.press("z", flags: .command))
        #expect(m.lookup(second.id) == awake && awake.wake == nil)
        m.togglePin(awake)
        m.edit(second.id) { $0.revision += "-new" }
        #expect(m.press("z", flags: .command))
        #expect(m.lookup(second.id)?.pinned != awake.pinned)
        #expect(m.press("z", flags: .command))
        #expect(m.lookup(first.id) == first)
    }
}

@Test @MainActor func commandZRestoresPeopleAndKeepsTeamMembershipInStep() async throws {
    try await withInbox { m in
        m.showMailboxPage(.people)
        let original = m.db.directory
        let team = m.db.teammates
        let contact = try #require(Samples.members.first)
        try m.updatePeople([contact], teammates: [contact.email], notice: "Contact saved")
        try m.updatePeople([], teammates: [], notice: "Contact removed")
        #expect(m.press("z", flags: .command))
        #expect(m.db.people == [contact] && m.db.teammates == [contact.email])
        #expect(m.press("z", flags: .command))
        let restored = try m.store.load()
        #expect(restored.directory == original && restored.teammates == team)
    }
}

@Test @MainActor func commandZRestoresOnlyTheEditedFieldsAndIgnoresResetSamples() async throws {
    try await withInbox { m in
        let first = try #require(m.rows.first)
        m.edit(first.id) {
            $0.draft = "A draft"
            $0.draftedBy = "Test"
            $0.tags = ["Red", "Blue"]
        }
        let before = try #require(m.lookup(first.id))
        m.discardReply(before)
        m.change(before, \.tags, to: ["Red"], notice: "Tag removed")
        let rule = Rule(before.source, phrase: "Total", bucket: .needs)
        m.addRule(rule)
        #expect(m.press("z", flags: .command))
        #expect(!m.db.rules.contains(rule))
        #expect(m.press("z", flags: .command))
        #expect(m.lookup(first.id)?.tags == before.tags)
        #expect(m.lookup(first.id)?.draft.isEmpty == true)
        #expect(m.press("z", flags: .command))
        #expect(m.lookup(first.id) == before)
        m.discardReply(before)
        m.write("New typing", for: first.id)
        #expect(m.press("z", flags: .command))
        #expect(m.lookup(first.id)?.draft == "New typing")
        m.toggleRead(before)
        m.togglePin(before)
        m.clearSampleNavigation()
        #expect(!m.press("z", flags: .command))
    }
}

@Test @MainActor func commandZRestoresDiscardedDraftAndAttachmentsWithoutSchedulingDelivery() async throws {
    try await withInbox { m in
        var draft = MailDraft()
        draft.text = "Keep me"
        draft.files = [MailFile(name: "example.txt", data: Data("Example".utf8))]
        m.showMailboxPage(.drafts)
        m.db.keep(draft)
        m.discardDraft(draft)
        #expect(m.db.drafts.isEmpty)
        #expect(m.press("z", flags: .command))
        let restored = try m.store.load()
        #expect(restored.drafts == [draft])
        #expect(m.pendingSend == nil && m.delivering == nil)

        draft.attempted = .now
        m.db.keep(draft)
        m.discardDraft(draft)
        #expect(!m.press("z", flags: .command))
        #expect(m.db.drafts.isEmpty)
    }
}

@Test @MainActor func commandZHistoryIsBoundedAndSharedWithPlainZ() async throws {
    try await withInbox { m in
        let first = try #require(m.rows.first)
        for _ in 0..<31 { m.togglePin(first) }
        #expect(m.press("z"))
        for _ in 0..<29 { #expect(m.press("z", flags: .command)) }
        #expect(!m.press("z", flags: .command))
        #expect(m.lookup(first.id)?.pinned != first.pinned)
    }
}

@Test @MainActor func commandZRespectsPriorityResetAndTreatsEmphasisAsOneAction() async throws {
    try await withInbox { m in
        let box = Mailbox(email: "me@example.org", cursor: "1")
        var mail = Samples.support()
        mail.mailAccount = box.email
        mail.id = box.threadID("1")
        mail.destination = .gmail(thread: "1", to: "anna@pine.example", messageID: "1", subject: mail.title)
        mail.posts = [mail.posts[0]]
        m.db.mailboxes = [box]
        m.db.items = [mail]
        let priority = !m.inboxFocus.includes(mail, at: m.clock)
        m.correctPriority(mail, to: priority)
        let undo = try #require(m.reversal)
        m.db.emphasizePriority(mail)
        m.notify("Preference strengthened", undo: undo)
        #expect(m.press("z", flags: .command))
        #expect(m.db.priorityCorrections == nil && m.lookup(mail.id) == mail)
        #expect(!m.press("z", flags: .command))
        m.correctPriority(mail, to: priority)
        m.togglePin(mail)
        m.db.priorityCorrections = nil
        m.forgetUndo { $0.priorityID != nil }
        #expect(m.press("z", flags: .command))
        #expect(!m.press("z", flags: .command))
        #expect(m.db.priorityCorrections == nil && m.lookup(mail.id)?.priorityOverride == priority)
    }
}

@Test @MainActor func commandZRestoresAReplyInDrafts() async throws {
    try await withInbox { m in
        let row = try #require(m.rows.first { !$0.hasConversationDraft && $0.draft.isEmpty })
        m.selection = row.id
        #expect(!m.press("s"))
        m.edit(row.id) { $0.notes = [Post("You", "Meeting notes")] }
        #expect(DestinationCommand.drafts.label(compact: false) == "Drafts")
        #expect(DestinationCommand.drafts.keys == ["⌘", "5"])
        m.showMailboxPage(.drafts)
        #expect(m.rows.allSatisfy { $0.id != row.id })
        m.write("See you tomorrow", for: row.id)
        let saved = try #require(m.rows.first { $0.id == row.id })
        m.discardReply(saved)
        #expect(m.rows.allSatisfy { $0.id != row.id })
        #expect(m.press("z", flags: .command))
        #expect(m.route.page == .drafts && m.rows.contains(saved))
    }
}
