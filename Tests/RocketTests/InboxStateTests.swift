import Foundation
import Synchronization
import Testing

@testable import Rocket
@testable import RocketCore

private func linkedInbox() -> Inbox {
    let box = Mailbox(email: "support@studio.example", cursor: "1")
    let posts = Samples.support().posts
    func thread(_ id: String, post: Post) -> Item {
        var item = Item(
            id: box.threadID(id), source: .gmail, sender: post.author, title: id, posts: [post],
            destination: .gmail(thread: id, to: post.mail!.from, messageID: post.mail!.messageID, subject: id),
            revision: post.id)
        item.mailAccount = box.email
        return item
    }
    var team = posts[1]
    team.mail?.teamReference = Envelope.reference(posts[0].mail!.messageID)
    var db = Inbox()
    db.directory = Samples.members
    db.teammates = Set(db.people.map(\.email))
    db.mailboxes = [box]
    db.items = [thread("customer", post: posts[0]), thread("discussion", post: team)]
    return db
}

@Test @MainActor func readingLinkedRepliesChecksTheLatestMessageEvenWhenTheRootRevisionIsUnchanged() async throws {
    try await withInbox { m in
        m.db = linkedInbox()
        let root = m.db.items[0]
        var discussion = m.db.items[1]
        m.open(root.id)
        m.appActive = true
        let opened = m.openingUnread
        for id in ["first", "second"] {
            var reply = discussion.posts[0]
            reply.id = id
            reply.date = discussion.date.addingTimeInterval(60)
            discussion.posts.append(reply)
            discussion.revision = id
            m.mergeMail([discussion])
        }
        #expect(m.item?.revision == root.revision && m.overview.priorityUnread == 1)
        m.readVisibleReply(in: root.id, postID: "first")
        #expect(m.item?.unread == true)
        m.toggleLookup()
        m.readVisibleReply(in: root.id, postID: "second")
        #expect(m.item?.unread == true)
        m.toggleLookup()
        m.readVisibleReply(in: root.id, postID: "second")
        #expect(m.item?.lastReadPostID == "second" && m.item?.unread == false)
        #expect(m.overview.priorityUnread == 0 && m.rows.first?.unread == false)
        #expect(m.openingUnread?.first == opened?.first && m.openingUnread?.latest == opened?.latest)
        m.save()
        let stored = try m.writer.load()
        #expect(stored.items.first?.lastReadPostID == "second" && stored.items.first?.unread == false)
    }
}

@Test @MainActor func inboxEditsRefreshLinkedTextWithoutMixingAudiencesOrMailboxes() async throws {
    try await withInbox { m in
        m.db = linkedInbox()
        let root = m.db.items[0]
        let child = m.db.items[1]
        var filter = InboxFilters()
        filter.mailAccount = root.mailAccount
        @MainActor func results(_ query: String) async throws -> [String] {
            try await m.localSearch(query, filters: filter, limit: 10).items.map(\.id)
        }
        #expect(try await results("profile") == [root.id])
        m.edit(child.id) { $0.write("Private café", for: .team) }
        m.edit(child.id) { $0.notes.append(Post("Sam", "linkednote")) }
        m.write("Rootdraft", for: root.id)
        #expect(try await results("cafe\u{301} linkednote") == [root.id])
        #expect(try await results("rootdraft linkednote").isEmpty)
        #expect(try await results("rootdraft") == [root.id])
        #expect(m.conversations.discussions[root.id]?.first == m.lookup(child.id))
        filter.mailAccount = "other@example.org"
        #expect(try await results("linkednote").isEmpty)
        filter.mailAccount = root.mailAccount
        filter.unreadOnly = true
        m.open(root.id)
        #expect(try await results("linkednote").isEmpty)
        filter.unreadOnly = false
        m.save()
        let stored = try m.writer.load()
        #expect(stored.items.first?.unread == false)
        #expect(stored.items.last?.text(for: .team) == "Private café")
        #expect(stored.items.last?.notes.first?.text == "linkednote")
        m.edit(child.id) { $0.write("", for: .team) }
        #expect(try await results("café").isEmpty)
        m.edit(child.id) { $0.posts[0].mail?.authenticated = false }
        #expect(try await results("linkednote") == [child.id])
        m.edit(child.id) { $0.posts[0].mail?.authenticated = true }
        #expect(try await results("linkednote") == [root.id])
        m.db.teammates = []
        m.write("changed", for: child.id)
        #expect(try await results("linkednote") == [child.id])
        m.db.items.reverse()
        m.write("replacement", for: root.id)
        #expect(try await results("replacement") == [root.id])
        m.db.removeConnection(m.db.mailboxes[0].id)
        #expect(try await results("linkednote").isEmpty)
        #expect(m.conversations.parent.isEmpty && m.rows.isEmpty)
    }
}

@Test @MainActor func inboxEditsMatchFreshListsAndBadges() async throws {
    try await withInbox { m in
        var db = linkedInbox()
        db.items[0].posts[0].date = .distantPast
        m.db = db
        let id = db.items[0].id
        @MainActor func check() {
            let index = ConversationIndex(items: m.db.items, team: m.db.team)
            let key = ListRequest(m.route, newest: m.newest, scope: m.inboxScope, now: m.clock)
            let rows = m.db.filtered(
                bucket: key.page.bucket, filters: key.filters, newest: key.newest, index: index,
                priorityAt: key.scope == .priority ? m.clock : nil, including: key.includes)
            #expect(m.rows == rows)
            #expect(m.overview == InboxOverview(inbox: m.db, index: index, now: m.clock))
        }
        m.route.scope = .priority
        check()
        m.edit(id) { $0.write("First", for: .team) }
        check()
        m.edit(id) { $0.write("Updated", for: .team) }
        check()
        m.route = Route(page: .drafts)
        check()
        m.edit(id) { $0.write("", for: .team) }
        check()
        m.route = Route(scope: .all)
        m.route.filters.unreadOnly = true
        check()
        m.toggleRead(try #require(m.lookup(id)))
        check()
        m.undo()
        check()
        m.edit(id) { $0.bucket = .promotions }
        check()
        m.edit(id) { $0.historyOnly = true }
        check()
        m.edit(db.items[1].id) { $0.unread.toggle() }
        check()
    }
}

private final class InboxEncoder: SearchEncoder, Sendable {
    let modelID = "inbox-tests"
    let dimensions = 2
    let inputs = Mutex<[String]>([])
    let resume = DispatchSemaphore(value: 0)

    func vector(for text: String) -> [Float]? {
        inputs.withLock { $0.append(text) }
        if text == "pause query" || text.hasPrefix("customer\n") { _ = resume.wait(timeout: .now() + 5) }
        return [1, 0]
    }
}

@Test @MainActor func inboxEditsPreserveIndexingButDisconnectRejectsLateSemanticHits() async throws {
    try await withInbox { m in
        let encoder = InboxEncoder()
        // Stop the synchronous test encoder on the search actor while the main actor edits the inbox.
        func waitForInput(_ prefix: String) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            func received() -> Bool { encoder.inputs.withLock { $0.contains { $0.hasPrefix(prefix) } } }
            while !received(), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            try #require(received())
        }
        defer { encoder.resume.signal() }
        m.semantic = SemanticSearch { encoder }
        m.db = linkedInbox()
        let id = m.db.items[0].id
        let job = try #require(m.indexJob)
        try await waitForInput("customer\n")
        let generation = m.dbGeneration
        m.open(id)
        m.edit(id) {
            $0.write("secret draft", for: .team)
            $0.notes.append(Post("Sam", "secret note"))
        }
        #expect(m.dbGeneration != generation)
        #expect(m.indexJob == job && !job.isCancelled)
        encoder.resume.signal()
        await job.value
        #expect(m.searchReady)
        #expect(!encoder.inputs.withLock { $0.contains { $0.contains("secret") } })
        let hits = try await m.localSearch("secret", filters: .init(), limit: 1)
        #expect(hits.items.map(\.id) == [id] && hits.related.isEmpty)

        let pending = Task { try await m.localSearch("pause query", filters: .init(), limit: 10) }
        try await waitForInput("pause query")
        m.db.removeConnection(m.db.mailboxes[0].id)
        encoder.resume.signal()
        await #expect(throws: CancellationError.self) { try await pending.value }
        #expect(try await m.localSearch("secret", filters: .init(), limit: 10).items.isEmpty)
    }
}

@Test func inboxEditsFallBackWhenAnOlderSearchReplacedTheSnapshot() async throws {
    let finder = InboxSearch()
    let index = ConversationIndex(items: [], team: [])
    var db = Inbox()
    db.items = [Samples.support()]
    _ = try await finder.find("invoice", in: db, generation: 2, index: index)
    // Simulate another request reaching the actor late with a different row layout.
    _ = try await finder.find("invoice", in: Inbox(), generation: 1, index: index)
    db.items[0].draft = "currentdraft"
    var edits = InboxSearch.Edits(since: 2)
    edits.positions.insert(0)
    let rows = try await finder.find("currentdraft", in: db, generation: 3, index: index, edits: edits)
    #expect(rows == db.items)
}
