import Foundation
import Testing

@testable import Rocket
@testable import RocketCore

@Test(arguments: [false, true]) @MainActor
func prioritySortAndInboxScopeSurviveRelaunch(connected: Bool) {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = Model(folder: folder, contactPermission: nil)
    if connected { model.db.mailboxes = [Mailbox(email: "me@example.org", cursor: "1")] }
    let important = Samples.support(now: model.clock.addingTimeInterval(-3600))
    let recent = Item(
        id: "recent", source: .gmail, sender: "Jamie", title: "Lunch",
        posts: [Post("Jamie", "Lunch at noon?", at: model.clock)], destination: .sample)
    model.db.items = [recent, important]
    model.chooseScope(.priority)
    #expect(!model.newest)
    #expect(model.rows.map(\.id) == [important.id, recent.id])
    model.newest = true
    #expect(model.rows.map(\.id) == [recent.id, important.id])
    model.chooseScope(.all)
    model.route.filters.unreadOnly = true
    model.stop()

    let restored = Model(folder: folder, contactPermission: nil)
    #expect(restored.inboxScope == .all && restored.db.preferences.preferAll)
    #expect(restored.route.filters == InboxFilters())
    restored.chooseScope(.priority)
    #expect(restored.newest)
    #expect(restored.rows.map(\.id) == [recent.id, important.id])
    restored.newest = false
    restored.stop()

    let ranked = Model(folder: folder, contactPermission: nil)
    defer { ranked.stop() }
    #expect(ranked.inboxScope == .priority && !ranked.newest)
    #expect(ranked.rows.map(\.id) == [important.id, recent.id])
    ranked.chooseScope(.all)
    #expect(ranked.rows.map(\.id) == [recent.id, important.id])
}

@Test @MainActor func allIsChronologicalAndPinningDoesNotMoveMail() async throws {
    try await withInbox { model in
        model.db.items += priorityFixtures()
        model.chooseScope(.priority)
        #expect(model.rows.count == 12)
        model.chooseScope(.all)
        let all = model.rows
        #expect(all.count > 12)
        #expect(all.map(\.date) == all.map(\.date).sorted(by: >))
        let oldest = try #require(all.last)
        model.togglePin(oldest)
        #expect(model.rows.map(\.id) == all.map(\.id))
        model.chooseScope(.priority)
        #expect(model.rows.first?.id == oldest.id)
        #expect(model.rows.first?.unread == oldest.unread)
        model.move(try #require(model.rows.first), to: .closed)
        model.showMailboxPage(.archive)
        #expect(model.rows.contains { $0.id == oldest.id && $0.pinned != true })
        model.undo()
        #expect(model.rows.first?.pinned == true)
    }
}

@Test @MainActor func archiveAfterSwitchingScopeClosesTheReaderAndKeepsTheNewList() async throws {
    try await withInbox { m in
        m.chooseScope(.priority)
        let thread = try #require(m.rows.first)
        m.open(thread.id)
        m.chooseScope(.all)
        #expect(m.item?.id == thread.id)
        m.move(try #require(m.item), to: .closed)
        #expect(m.item == nil && m.route.page == .inbox && m.inboxScope == .all)
        #expect(!m.rows.contains { $0.id == thread.id })
        m.chooseScope(.priority)
        #expect(!m.rows.contains { $0.id == thread.id })
        m.showMailboxPage(.archive)
        #expect(m.rows.contains { $0.id == thread.id })
        m.undo()
        #expect(m.item?.id == thread.id && m.inboxScope == .all)
    }
}

@Test @MainActor func mailboxMenuAndSearchReturnToThePreviousInboxView() async {
    await withInbox { m in
        m.chooseScope(.priority)
        m.route.filters.unreadOnly = true
        m.chooseScope(.all)
        #expect(m.route.filters.unreadOnly)
        for scope in InboxScope.allCases {
            m.chooseScope(scope)
            m.showMailboxPage(.archive)
            #expect(!m.route.filters.unreadOnly)
            m.showMailboxPage(.hidden)
            m.startSearch()
            m.closeSearch()
            #expect(m.route.page == .hidden)
            m.showMailboxPage(.inbox)
            #expect(m.inboxScope == scope && m.route.filters.unreadOnly)
        }
    }
}

@Test @MainActor func returningFromDraftsKeepsAConversationThatStillAppearsInPriority() async throws {
    try await withInbox { m in
        m.chooseScope(.priority)
        let item = try #require(m.rows.first { !$0.hasConversationDraft && $0.draft.isEmpty })
        let id = item.id
        m.togglePin(item)
        m.showMailboxPage(.drafts)
        #expect(!m.rows.contains { $0.id == id })
        m.write("Reply for review", for: id)
        try #require(m.rows.contains { $0.id == id })
        m.open(id)
        m.showMailboxPage(.inbox)
        #expect(m.inboxScope == .priority && m.item?.id == id)
        m.back()
        #expect(m.route.page == .inbox && m.item == nil)
    }
}

@Test @MainActor func returningFromLaterRestoresTheOriginalImplicitPriorityScope() async {
    await withInbox { m in
        m.db.mailboxes = [Mailbox(email: "me@example.org", cursor: "1")]
        #expect(m.route.scope == nil && m.inboxScope == .priority)
        m.showMailboxPage(.later)
        m.chooseScope(.all)
        m.back()
        #expect(m.route.page == .later)
        m.showMailboxPage(.inbox)
        #expect(m.inboxScope == .priority)
    }
}

@Test @MainActor func lookupFindsAllByItsOldNameAndKeepsTheShortcut() async throws {
    try await withInbox { m in
        m.chooseScope(.priority)
        m.toggleLookup()
        let lookup = try #require(m.quickLookup)
        lookup.scope = .commands
        lookup.query = "Stream"
        let command = try #require(lookup.rows(in: m, compact: false).first)
        #expect(command.title == "Go to All")
        #expect(DestinationCommand.go(.inbox(.all)).keys == ["⌘", "2"])
        m.performLookup(command)
        #expect(m.route.page == .inbox && m.inboxScope == .all)
    }
}

@Test @MainActor func quickLookupUsesLiveSearchWithoutDisturbingDrafts() async throws {
    try await withInbox { m in
        m.compose()
        var draft = try #require(m.newMessage)
        draft.to = "test@example.org"
        draft.text = "Unsent sample"
        m.db.keep(draft)
        let original = m.route
        m.toggleLookup()
        let lookup = try #require(m.quickLookup)
        lookup.query = "invoice"
        await lookup.search(in: m)
        let hit = try #require(lookup.rows(in: m, compact: false).first { $0.conversationID == "sample-support" })
        #expect(m.choices(hit).contains(.team))
        lookup.toggleActions(for: hit)
        lookup.step(1, rows: [hit], actions: m.choices(hit))
        lookup.step(1, rows: [hit], actions: m.choices(hit))
        #expect(lookup.action == .team)
        #expect(m.route == original && m.newMessage != nil)
        m.performLookup(hit, action: .team)
        #expect(m.quickLookup == nil && m.item?.id == "sample-support")
        #expect(m.focusCompose?.audience == .team)
        #expect(m.newMessage == nil && m.draftRow == draft)
        m.compose()
        let fresh = try #require(m.newMessage)
        #expect(fresh.id != draft.id && fresh.isEmpty && m.db.drafts == [draft])
        m.chooseScope(.all)
        #expect(m.newMessage == nil && m.draftRow == draft)
    }
}

@Test @MainActor func quickLookupFiltersBeforeLimitingAndRejectsStaleSelections() async throws {
    try await withInbox { m in
        m.toggleLookup()
        let lookup = try #require(m.quickLookup)
        lookup.scope = .agents
        await lookup.search(in: m)
        let agents = lookup.rows(in: m, compact: true)
        #expect(!agents.isEmpty && agents.allSatisfy { $0.conversationID.flatMap(m.lookup)?.source.agent == true })
        lookup.scope = .archive
        #expect(lookup.rows(in: m, compact: false).isEmpty)
        await lookup.search(in: m)
        let archived = try #require(lookup.rows(in: m, compact: false).first)
        #expect(m.choices(archived).contains(.restore))
        m.db.preferences.showSample = false
        m.performLookup(archived, action: .restore)
        #expect(m.item == nil && m.rows.isEmpty && lookup.rows(in: m, compact: false).isEmpty)
        lookup.scope = .commands
        lookup.query = "new agent"
        #expect(lookup.rows(in: m, compact: false).isEmpty)
        lookup.query = "compose"
        #expect(lookup.rows(in: m, compact: false).first?.id == .command(.newMessage))
    }
}

@Test(arguments: [false, true]) @MainActor func draftPreviewAndUndoAreScopedToTheNewSend(suggested: Bool) async throws {
    try await withInbox { m in
        m.db.mailboxes = [Mailbox(email: "me@example.org", cursor: "0")]
        var draft = MailDraft()
        draft.from = "me@example.org"
        draft.to = "person@example.org"
        draft.text = "A new chat\nAnd a second line"
        if suggested {
            let input = try #require(SubjectInput(draft))
            input.apply("Starting a conversation", to: &draft)
        } else {
            draft.subject = draft.conversationSubject
        }
        try m.queueSend(draft, delay: .seconds(60)) {
            Issue.record("Unexpected live service request")
            throw Problem("Offline fixture")
        }
        m.previewSendID = draft.id
        #expect(m.firstMessage?.message.subject == (suggested ? "Starting a conversation" : "A new chat"))
        #expect(m.draftRow == nil)
        let pending = try #require(m.pendingSend)
        m.open("sample-support")
        #expect(m.firstMessage == nil && m.pendingSend != nil)
        m.undoSend(pending.id)
        await pending.job.value
        #expect(m.newMessage == draft && m.pendingSend == nil)
    }
}

@Test func newConversationTopicAndRecentsKeepAddressBoundaries() throws {
    var draft = MailDraft()
    draft.text = "\n  First line 🐻\r\nBcc: example@example.org\n"
    #expect(draft.conversationSubject == "First line 🐻")
    draft.text = String(repeating: "a", count: 100)
    #expect(draft.conversationSubject.count == 68)
    draft.subject = "My topic"
    #expect(draft.conversationSubject == "My topic")
    draft.subject = ""
    draft.thread = "existing"
    #expect(draft.conversationSubject.isEmpty)
    let picker = RecipientSearch("", people: Samples.members, contacts: [])
    let recent = picker.recent(["stranger@example.org", "maya@studio.example", "maya@studio.example"])
    #expect(recent.map(\.email) == ["maya@studio.example"])
}

@Test func agentReportVisibilityDoesNotChangeDelivery() {
    let db = Inbox()
    var report = Item(
        id: "report:example", source: .local, sender: "Local", title: "Completed", posts: [], destination: .agent)
    report.bucket = .inbox
    report.reportAttention = .fyi
    #expect(!InboxFocus(db).includes(report, at: .now) && report.inInbox)
    report.pinned = true
    #expect(InboxFocus(db).includes(report, at: .now))
    report.bucket = .closed
    #expect(!InboxFocus(db).includes(report, at: .now))
}

@Test @MainActor func suggestedReplyRequiresReviewAndUndoRestoresOnlyTheCustomerText() async throws {
    try await withInbox { model in
        var item = Samples.support()
        item.write("Private team draft", for: .team)
        model.db.items = [item]
        model.open(item.id)
        let suggestion = try #require(model.db.conversation(for: item).suggestion)
        #expect(model.pendingSend == nil && item.text(for: suggestion.audience).isEmpty)
        model.edit(item.id) { $0.teamTo = [] }
        #expect(throws: Problem.self) { try model.queueSuggestedReply(suggestion) }
        #expect(model.pendingSend == nil && model.item?.text(for: suggestion.audience) == "")
        model.edit(item.id) { $0.teamTo = item.teamTo }
        try model.queueSuggestedReply(suggestion)
        let pending = try #require(model.pendingSend)
        #expect(pending.sample && pending.message.text == suggestion.text)
        #expect(pending.message.to == "anna@pine.example" && pending.message.bcc == suggestion.recipients.bcc)
        model.undoSend(pending.id)
        await pending.job.value
        #expect(model.item?.replyProposal == nil && model.item?.text(for: suggestion.audience) == suggestion.text)
        #expect(model.item?.text(for: .team) == "Private team draft")
        #expect(model.item?.posts == item.posts)
    }
}

@Test @MainActor func discardingNewMessageClearsTheSidebarAndRestoresTheLatestEditsOnUndo() async throws {
    try await withInbox { model in
        model.open("sample-support")
        model.compose(address: "sam@example.org")
        let saved = try #require(model.newMessage)
        model.db.keep(saved)
        model.save()

        model.composing?.cc = "lee@example.org"
        model.composing?.subject = "Notes"
        model.composing?.text = "Please review"
        model.composing?.files = [MailFile(name: "notes.txt", data: Data("Notes".utf8))]
        model.composing?.addRequest(selectedText: "Review", recipients: [saved.to])
        let edited = try #require(model.newMessage)
        model.discardNewMessage(edited.id)
        #expect(model.composing == nil && model.draftRow == nil)
        #expect(model.item?.id == "sample-support")
        #expect(try model.store.load().drafts.isEmpty)

        model.compose()
        let fresh = try #require(model.newMessage)
        #expect(fresh.id != edited.id && fresh.isEmpty)
        model.discardNewMessage(fresh.id)
        model.undo()
        #expect(model.draftRow == edited && model.newMessage == nil)
        #expect(try model.store.load().drafts == [edited])
    }
}

@Test @MainActor func discardingRecipientsOnlyAffectsTheActiveDraft() async throws {
    try await withInbox { model in
        model.compose(address: "earlier@example.org")
        let earlier = try #require(model.newMessage)
        model.closeNewMessage(earlier.id)
        model.compose(address: "current@example.org")
        let current = try #require(model.newMessage)
        model.db.keep(current)

        model.discardNewMessage(earlier.id)
        #expect(model.newMessage == current && model.db.drafts == [current, earlier])
        model.discardNewMessage(current.id)
        #expect(model.newMessage == nil && model.draftRow == earlier)
        #expect(try model.store.load().drafts == [earlier])
    }
}

@Test @MainActor func newMessageAlwaysStartsFreshAndPreservesUnsentMail() async throws {
    try await withInbox { model in
        model.open("sample-support")
        model.compose(address: "first@example.org")
        var previous = try #require(model.newMessage)
        previous.subject = "Saved subject"
        previous.text = "Still editing"
        model.composing = previous
        model.db.keep(previous)

        model.compose()
        let next = try #require(model.newMessage)
        #expect(next.isEmpty && next.id != previous.id)
        #expect(model.db.drafts == [previous])
        model.toggleLookup()
        let lookup = try #require(model.quickLookup)
        lookup.scope = .commands
        let command = try #require(lookup.rows(in: model, compact: true).first { $0.id == .command(.newMessage) })
        model.performLookup(command)
        let fromLookup = try #require(model.newMessage)
        #expect(model.quickLookup == nil && fromLookup.isEmpty && fromLookup.id != next.id)
        model.leaveNewMessage()
        #expect(model.draftRow == previous && model.item?.id == "sample-support")
    }
}
