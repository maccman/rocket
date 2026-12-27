import Foundation
import Synchronization
import Testing

@testable import RocketCore

private func connectedMailbox() -> Mailbox {
    var box = Mailbox(email: "owner@example.org", cursor: "101")
    box.starredInboxListed = true
    box.rocketLabels = GmailLabels()
    box.recentHistory = .init(window: box.earlierWindow, ids: [], nextBatch: .distantPast)
    return box
}

private func cachedThread(_ thread: String, box: Mailbox) throws -> Item {
    let message: [String: Any] = [
        "id": "m" + thread, "labelIds": ["INBOX", "UNREAD"], "snippet": "Cached text",
    ]
    return try box.localItem(
        #require(Service.parseThread(JSON(["messages": [message]]), id: thread, account: box.email)))
}

@Test func gmailRefreshHandlesEightyReadAndArchiveChangesWithOnlyOneNewThreadDownload() async throws {
    var box = connectedMailbox()
    box.recentHistory?.ids = ["backfill"]
    let other = Mailbox(email: "other@example.org", cursor: "1")
    var db = Inbox()
    db.mailboxes = [box, other]
    db.merge(try (0..<80).map { try cachedThread("a\($0)", box: box) })
    db.merge([try cachedThread("a0", box: other)])
    db.items[0].notes = [Post("You", "My note")]
    db.items[1].draft = "Work in progress"
    let changes = (0..<80).map { index in
        let labels = index.isMultiple(of: 2) ? #""UNREAD""# : #""INBOX""#
        return """
            {"message":{"threadId":"a\(index)","id":"ma\(index)"},"labelIds":[\(labels)]}
            """
    }.joined(separator: ",")
    let paths = Mutex<[String]>([])
    let api = Service(
        token: "fixture",
        transport: Transport { request in
            let path = try #require(request.url?.lastPathComponent)
            paths.withLock { $0.append(path) }
            switch path {
            case "profile": return Data(#"{"emailAddress":"owner@example.org","historyId":"103"}"#.utf8)
            case "history":
                return Data(
                    """
                    {"historyId":"103","history":[{"labelsRemoved":[\(changes)]},
                    {"messagesAdded":[{"message":{"threadId":"z","id":"new","labelIds":["INBOX"]}}]}]}
                    """.utf8)
            case "z": return Data(#"{"messages":[{"id":"new","labelIds":["INBOX","UNREAD"]}]}"#.utf8)
            default: throw Problem("Unexpected download of \(path)")
            }
        })
    let update = try await api.pollMail(box, in: db, recent: .whenIdle)
    let batch = try #require(update)
    #expect(paths.withLock { $0 } == ["profile", "history", "z"])
    #expect(batch.arrivals == [box.threadID("z")])
    #expect(batch.mailbox.cursor == "103" && batch.mailbox.pending == nil)
    #expect(batch.mailbox.recentHistory?.ids == ["backfill"])
    var alerts = [String]()
    let changed = db.merge(batch.items, arrivals: batch.arrivals) { alerts.append($0) }
    #expect(changed == [box.threadID("z")] && alerts == changed)
    #expect(db.items.prefix(80).count { $0.bucket == .closed } == 40)
    #expect(db.items.prefix(80).allSatisfy { !$0.unread })
    #expect(db.items[80].unread && db.items[80].inInbox)
    #expect(db.items[0].notes.first?.text == "My note" && db.items[1].draft == "Work in progress")
    #expect(db.items[0].posts.first?.text == "Cached text" && db.pendingGmailChanges == nil)
}

@Test func gmailHistoryReplaysLabelsInOrderAndFallsBackForMissingOrChangedMessages() async throws {
    let box = connectedMailbox()
    var db = Inbox()
    db.mailboxes = [box]
    let threads = ["pinned", "missing", "deleted", "reply", "trash", "queued"]
    db.merge(try threads.map { try cachedThread($0, box: box) })
    let api = Service(
        token: "fixture",
        transport: Transport { request in
            #expect(request.url?.lastPathComponent == "history")
            if request.url?.query?.contains("pageToken=second") == true {
                return Data(
                    """
                    {"historyId":"103","history":[{
                    "labelsAdded":[{"message":{"id":"mpinned","threadId":"pinned"},"labelIds":["UNREAD","Label_1"]},
                        {"message":{"id":"mtrash","threadId":"trash"},"labelIds":["TRASH"]}],
                    "messagesDeleted":[{"message":{"id":"mdeleted","threadId":"deleted"}}],
                    "messagesAdded":[{"message":{"id":"new","threadId":"reply","labelIds":["INBOX"]}}]}]}
                    """.utf8)
            }
            let edits = threads.map { id in
                let message = id == "missing" ? "different" : "m" + id
                return #"{"message":{"id":"\#(message)","threadId":"\#(id)"},"labelIds":["UNREAD"]}"#
            }.joined(separator: ",")
            return Data(
                """
                {"historyId":"102","nextPageToken":"second","history":[{"labelsRemoved":[\(edits)]}]}
                """.utf8)
        })
    var delta = try await api.changes("101", known: Set(threads))
    var updated = box
    updated.rocketLabels?[.pinned] = "Label_1"
    let cached = delta.cachedUpdates(in: db, mailbox: updated, excluding: ["queued"])
    #expect(delta.ids == ["missing", "deleted", "reply", "trash", "queued"])
    #expect(cached.map(\.id) == [box.threadID("pinned")])
    db.updateMailbox(updated)
    #expect(db.merge(cached).isEmpty)
    #expect(db.items.first?.unread == true && db.items.first?.pinned == true)
    let plan = GmailImport(changes: delta, listedMarkers: [], pending: nil, known: Set(threads), limit: 1)
    #expect(plan.ids == ["reply"])
}

@Test func gmailNewestArrivalsBeatLexicographicThreadOrderAndSurviveRestart() throws {
    let arrivals = ["old": Set(["m1"]), "zzz": ["m2"], "aaa": ["m3"], "late": ["m4"]]
    let delta = GmailDelta(
        cursor: "104", ids: Set(arrivals.keys).union(["000"]), arrivals: arrivals,
        incomingOrder: ["old", "zzz", "aaa", "late"])
    let first = GmailImport(changes: delta, listedMarkers: [], pending: nil, known: [], limit: 2)
    #expect(first.ids == ["late", "aaa"])
    let pending = try #require(first.checkpoint(started: .now))
    let restored = try JSONDecoder().decode(Mailbox.Pending.self, from: JSONEncoder().encode(pending))
    #expect(restored.ids == ["zzz", "old", "000"])
    #expect(restored.arrivals == ["zzz": ["m2"], "old": ["m1"]])
}

@Test func gmailReviewQueueRechecksAccountRevisionAndExplicitChoicesBeforeWriting() async throws {
    let box = connectedMailbox()
    let other = Mailbox(email: "other@example.org", cursor: "2")
    var db = Inbox()
    db.mailboxes = [box, other]
    db.merge(try (0..<9).map { try cachedThread("a\($0)", box: box) } + [cachedThread("a0", box: other)])
    for i in db.items.indices {
        db.items[i].posts[0].date = .now.addingTimeInterval(-600)
        db.items[i].mailSignals = MailSignals(request: 0, response: 0, priority: i == 2 ? 0.1 : 0.9)
    }
    db.items[3].posts[0].date = .now.addingTimeInterval(-8 * 86400)
    db.items[4].notes = [Post("You", "Note")]
    db.items[5].priorityOverride = true
    db.items[6].historyOnly = true
    db.items[7].pinned = true
    db.items[8].mailSignals = nil
    db.migrateReviewQueues()
    let batch = try #require(db.reviewBatch(for: box))
    #expect(db.stillSharing(batch) && batch.queued.count == 3)
    #expect(batch.groups == [.priority: ["ma0", "ma1"], .other: ["ma2"]])
    #expect(db.reviewBatch(for: other)?.queued == [other.threadID("a0"): "ma0"])
    db.setPaused(true, for: box.id)
    #expect(db.reviewBatch(for: box) == nil && !db.stillSharing(batch))
    db.setPaused(false, for: box.id)
    db.items[0].priorityOverride = false
    #expect(!db.stillSharing(batch))
    db.items[1].posts[0].id = "next"
    db.items[1].revision = "next"
    db.queueReview(db.items[1])
    db.finishSharing(batch)
    let retry = try #require(db.reviewBatch(for: box))
    #expect(retry.groups == [.priority: ["next"]])
    db.removeConnection(box.id)
    #expect(!db.stillSharing(retry) && !db.hasReviewsToShare(box.id) && db.hasReviewsToShare(other.id))
}

@Test func upgradingSharesEligibleReviewsOnceAndPreservesPreviousQueues() throws {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = Persistence(url: folder.appending(path: "inbox.sqlite"))
    let legacy = connectedMailbox()
    let shared = Mailbox(email: "shared@example.org", cursor: "2")
    let done = Mailbox(email: "done@example.org", cursor: "3")
    var db = Inbox()
    db.mailboxes = [legacy, shared, done]
    db.setPaused(true, for: legacy.id)
    db.merge(
        try db.mailboxes.flatMap { box in
            try (0..<2).map { try cachedThread("a\($0)", box: box) }
        })
    for i in db.items.indices {
        db.items[i].posts[0].date = .now.addingTimeInterval(-600)
        db.items[i].mailSignals = MailSignals(request: 0, response: 0, priority: 0.9)
    }
    db.prioritySharing = [shared.id: [shared.threadID("a0"): "ma0"], done.id: [:]]
    try store.save(db)
    var upgraded = try store.load()
    #expect(upgraded.hasReviewsToShare(legacy.id) && upgraded.reviewBatch(for: legacy) == nil)
    #expect(upgraded.reviewBatch(for: shared)?.queued == [shared.threadID("a0"): "ma0"])
    #expect(upgraded.reviewBatch(for: done) == nil)
    upgraded.setPaused(false, for: legacy.id)
    let pending = try #require(upgraded.reviewBatch(for: legacy))
    #expect(pending.groups == [.priority: ["ma0", "ma1"]])
    upgraded.finishSharing(pending)
    try store.save(upgraded)
    let reopened = try store.load()
    #expect(!reopened.hasReviewsToShare(legacy.id) && !reopened.hasReviewsToShare(done.id))
    #expect(reopened.hasReviewsToShare(shared.id))
}

@Test func upgradingALargeMailboxResumesWithOnlyUnpublishedDecisions() throws {
    let box = connectedMailbox()
    var db = Inbox()
    db.mailboxes = [box]
    db.items = try (0..<120).map { try cachedThread("a\($0)", box: box) }
    for i in db.items.indices {
        db.items[i].posts[0].date = .now.addingTimeInterval(-600)
        db.items[i].mailSignals = MailSignals(request: 0, response: 0, priority: 0.9)
    }
    db.migrateReviewQueues()
    let first = try #require(db.reviewBatch(for: box))
    #expect(first.queued.count == 100)
    db.finishSharing(first)
    db.migrateReviewQueues()
    let rest = try #require(db.reviewBatch(for: box))
    #expect(rest.queued.count == 20)
    #expect(Set(first.queued.keys).isDisjoint(with: rest.queued.keys))
    db.finishSharing(rest)
    db.migrateReviewQueues()
    #expect(!db.hasReviewsToShare(box.id))
}

@Test func gmailReviewUploadsBatchByResultAndStopOnPause() async throws {
    let box = connectedMailbox()
    let batch = GmailReviewBatch(connection: box.id, queued: [:], groups: [.priority: ["m1", "m2"], .other: ["m3"]])
    let writes = Mutex<[String]>([])
    let enabled = Mutex(true)
    let service = Service(
        token: "fixture",
        transport: Transport { request in
            let url = try #require(request.url)
            if request.httpMethod == "GET" {
                #expect(url.lastPathComponent == "labels")
                return Data(
                    """
                    {"labels":[{"id":"P","name":"Rocket/Auto Priority","type":"user"},
                    {"id":"N","name":"Rocket/Auto Other","type":"user"},
                    {"id":"M","name":"Rocket/Not Priority","type":"user"}]}
                    """.utf8)
            }
            writes.withLock { $0.append(url.lastPathComponent) }
            let body = try JSONDecoder().decode([String: [String]].self, from: #require(request.httpBody))
            #expect(body == ["ids": ["m1", "m2"], "addLabelIds": ["P"], "removeLabelIds": ["N"]])
            enabled.withLock { $0 = false }
            return Data()
        })
    let result = try await service.shareReviews(batch, mailbox: box) { enabled.withLock { $0 } }
    #expect(!result)
    #expect(writes.withLock { $0 } == ["batchModify"])
}

@Test func gmailPrefetchConfirmsEightNewestArrivalsAndQueuesTheRestWithoutReadingTheInbox() async throws {
    let box = connectedMailbox()
    let downloads = Mutex<Set<String>>([])
    let service = Service(
        token: "fixture",
        transport: Transport { request in
            #expect(request.httpMethod == "GET")
            let url = try #require(request.url)
            switch url.lastPathComponent {
            case "profile": return Data(#"{"emailAddress":"owner@example.org","historyId":"102"}"#.utf8)
            case "labels": return Data("{}".utf8)
            case "history" where url.query?.contains("pageToken=second") == true:
                let messages = (0..<10).map { i in
                    #"{"message":{"threadId":"a\#(i)","id":"m\#(i)","labelIds":["INBOX"]}}"#
                }.joined(separator: ",")
                return Data(
                    """
                    {"historyId":"103","history":[{"messagesAdded":[\(messages)]}]}
                    """.utf8)
            case "history":
                return Data(
                    """
                    {"historyId":"102","nextPageToken":"second","history":[{
                     "labelsRemoved":[{"message":{"threadId":"cached","id":"mcached"},"labelIds":["UNREAD"]}],
                     "messagesDeleted":[{"message":{"threadId":"gone","id":"mgone"}}]}]}
                    """.utf8)
            default:
                let id = url.lastPathComponent
                downloads.withLock { _ = $0.insert(id) }
                let message = "m" + id.dropFirst()
                return Data(#"{"messages":[{"id":"\#(message)","labelIds":["INBOX","UNREAD"]}]}"#.utf8)
            }
        })
    let result = try await service.prefetchMail(for: box)
    let staged = try #require(result)
    #expect(downloads.withLock { $0 } == Set((2..<10).map { "a\($0)" }))
    var db = Inbox()
    db.mailboxes = [box]
    db.merge(try ["cached", "gone"].map { try cachedThread($0, box: box) })
    let batch = try #require(try staged.resolve(in: db))
    #expect(batch.arrivals == Set((2..<10).map { box.threadID("a\($0)") }))
    #expect(batch.mailbox.cursor == "103")
    #expect(batch.mailbox.pending?.ids == ["a1", "a0", "gone"])
    #expect(batch.mailbox.pending?.arrivals == ["a0": ["m0"], "a1": ["m1"]])
    #expect(batch.items.contains { $0.id == box.threadID("cached") && $0.gmailUnreadIDs.isEmpty })
    db.setPaused(true, for: box.id)
    #expect(try staged.resolve(in: db) == nil)
    db.setPaused(false, for: box.id)
    db.updateMailbox(batch.mailbox)
    #expect(try staged.resolve(in: db) == nil)
    db.mailboxes = [Mailbox(email: box.email, cursor: box.cursor)]
    #expect(try staged.resolve(in: db) == nil)
}
