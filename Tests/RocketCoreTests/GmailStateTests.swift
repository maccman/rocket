import Foundation
import Testing

@testable import RocketCore

private let owner = Mailbox(email: "me@example.org", cursor: "12")

private func conversation(_ labels: [[String]], in box: Mailbox = owner, id: String = "t") throws -> Item {
    let messages = labels.enumerated().map { index, labels in
        ["id": "m\(index)", "labelIds": labels, "internalDate": String(index + 1)] as [String: Any]
    }
    let item = try #require(Service.parseThread(JSON(["messages": messages]), id: id, account: box.email))
    return box.localItem(item)
}

@Test func upgradeRepairsConsumedMovesAndMigratesUnfinishedArchivesExactlyOnce() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appendingPathComponent("inbox.sqlite")
    var db = Inbox()
    db.mailboxes = [owner]
    db.items = try [
        conversation([["UNREAD"]], id: "archived"), conversation([["INBOX", "UNREAD"]], id: "restored"),
        conversation([["INBOX"]], id: "local"), conversation([["INBOX"]], id: "pending"),
        conversation([[]], id: "reopening"),
    ]
    db.items[0].draft = "Not sent"
    for i in [1, 2, 3] { db.items[i].move(to: .closed) }
    for i in [1, 3] { db.items[i].archivedGmailIDs = ["m0"] }
    db.pendingGmailArchives = [
        .init(connection: owner.id, itemID: db.items[3].id, messages: ["m0"], archived: true, attempted: true),
        .init(connection: owner.id, itemID: db.items[4].id, messages: ["m0"], archived: false, attempted: false),
    ]
    let store = Persistence(url: url)
    try store.save(db)
    let loaded = try store.load()
    #expect(loaded.items.map(\.inInbox) == [false, true, false, false, true])
    #expect(loaded.items[0].draft == "Not sent" && loaded.items[0].archivedGmailIDs == ["m0"])
    #expect(loaded.items[1].unread && loaded.items[1].archivedGmailIDs == nil)
    #expect(loaded.pendingGmailArchives == nil)
    #expect(loaded.pendingGmailChanges == db.pendingGmailArchives?.map(\.change))
    try store.save(loaded)
    let again = try Persistence(url: url).load()
    #expect(again.items == loaded.items && again.pendingGmailChanges == loaded.pendingGmailChanges)
}

@Test func queuedChangesCoverOnlyMessagesSeenBeforeANewReply() throws {
    var db = Inbox()
    db.mailboxes = [owner]
    let initial = try conversation([["INBOX", "UNREAD"], ["INBOX", "UNREAD"]])
    db.items = [initial]
    let read = try #require(db.gmailReadChange(for: initial, read: true))
    let archive = try #require(db.gmailArchiveChange(for: initial, to: .closed))
    db.items[0].move(to: .closed)
    db.items[0].archivedGmailIDs = archive.messages
    db.queueGmailChange(read)
    db.queueGmailChange(archive)
    db.merge([initial])
    #expect(!db.items[0].inInbox && !db.items[0].unread)
    let reply = try conversation([["INBOX", "UNREAD"], ["INBOX", "UNREAD"], ["INBOX", "UNREAD"]])
    db.merge([reply], arrivals: [reply.id])
    #expect(db.items[0].inInbox && db.items[0].unread)
    #expect(db.gmailUnreadIDs(for: db.items[0]) == ["m2"])
    #expect(db.items[0].initialUnreadPostID == "m2")
    #expect(db.gmailArchiveChange(for: db.items[0], to: .closed)?.messages == ["m2"])
    for change in [read, archive] {
        db.finishGmailChange(change, at: 0, result: .init(missing: [], labels: nil))
    }
    #expect(db.items[0].gmailUnreadIDs == ["m2"] && db.items[0].inInbox)
    #expect(db.pendingGmailChanges?.isEmpty == true)
}

@Test func gmailMovesFollowTheLastInboxLabelAndKeepLocalWork() throws {
    let other = Mailbox(email: "home@example.org", cursor: "12")
    var db = Inbox()
    db.mailboxes = [owner, other]
    let initial = [[], ["INBOX", "UNREAD"], ["INBOX", "STARRED"], ["SENT"]]
    db.merge([try conversation(initial), try conversation(initial, in: other)])
    let untouched = db.items[1]
    db.items[0].draft = "Unsent"
    db.items[0].notes = [Post("You", "Private note")]
    db.items[0].tags = ["billing"]
    db.items[0].pinned = true
    let before = db.items[0]
    var labels = initial
    labels[1] = ["UNREAD"]
    #expect(try db.merge([conversation(labels)]).isEmpty)
    #expect(db.items[0].inInbox)
    labels[2] = ["STARRED"]
    #expect(try db.merge([conversation(labels)]).isEmpty)
    let archived = db.items[0]
    #expect(archived.bucket == .closed && !archived.inInbox && archived.pinned == nil)
    #expect(archived.archivedGmailIDs == ["m2"])
    #expect(db.gmailArchiveChange(for: archived, to: .needs)?.messages == ["m2"])
    #expect(archived.draft == before.draft && archived.notes == before.notes && archived.tags == before.tags)
    #expect(archived.hasGmailStar && archived.posts[1].mail?.hints?.unread == true)
    #expect(try db.merge([conversation(labels)]).isEmpty)
    #expect(db.items[0] == archived)
    labels[2] = ["INBOX", "STARRED"]
    #expect(try db.merge([conversation(labels)]).isEmpty)
    #expect(db.items[0].inInbox && db.items[0].archivedGmailIDs == nil)
    #expect(db.items[0].draft == before.draft && db.items[1] == untouched)
}

@Test func gmailLabelOnlyReadAndUnreadChangeTheDotWithoutDeliveringMail() throws {
    var db = Inbox()
    db.mailboxes = [owner]
    let read = try conversation([["INBOX"], ["SENT"]])
    let unread = try conversation([["INBOX", "UNREAD"], ["SENT"]])
    db.merge([unread])
    db.items[0].priorityOverride = false
    db.items[0].lastReadPostID = "m1"
    for snapshot in [read, unread] {
        let changed = db.merge([snapshot]) { _ in Issue.record("Unexpected delivery") }
        #expect(changed.isEmpty)
        #expect(db.items[0].unread == snapshot.unread)
        #expect(db.items[0].priorityOverride == false && db.items[0].lastReadPostID == "m1")
    }
}

@Test func localRoutingAndHistorySurviveUnrelatedLabelUpdates() throws {
    var db = Inbox()
    db.mailboxes = [owner]
    let original = try conversation([["INBOX"]])
    let refreshed = try conversation([["INBOX", "IMPORTANT"]])
    for bucket in [Bucket.hidden, .promotions, .later, .closed] {
        db.items = [original]
        db.items[0].move(to: bucket, until: bucket == .later ? .distantFuture : nil)
        #expect(db.merge([refreshed]).isEmpty && db.items[0].bucket == bucket)
    }
    db.items = [original]
    db.items[0].historyOnly = true
    #expect(db.merge([refreshed]).isEmpty && db.items[0].historyOnly == true)
    let archived = try conversation([[]])
    db.items = [archived]
    db.items[0].historyOnly = true
    #expect(db.gmailArchiveChange(for: db.items[0], to: .needs)?.messages == ["m0"])
    #expect(db.merge([original]).isEmpty && db.items[0].inInbox)
}

@Test func remotePriorityChoicesCanRestoreAutomaticallyFilteredMailButRespectManualHides() throws {
    var box = owner
    var labels = GmailLabels()
    labels[.notPriority] = "Label_N"
    box.rocketLabels = labels
    var db = Inbox()
    db.mailboxes = [box]
    let initial = try conversation([["INBOX"]], in: box)
    let marked = try conversation([["INBOX", "Label_N", "Label_Billing"]], in: box)
    for reason in [Triage.automated, Triage.moved] {
        db.items = [initial]
        db.items[0].bucket = .hidden
        db.items[0].reason = reason
        #expect(db.merge([marked]).isEmpty)
        let item = db.items[0]
        #expect(item.inInbox == (reason == Triage.automated))
        #expect(!item.isPriority(at: .now) && item.posts.last?.mail?.hints?.labelIDs == ["Label_N"])
    }
}

@Test func alreadyArchivedDeliveryDoesNotReopenOrAlert() throws {
    var db = Inbox()
    db.mailboxes = [owner]
    let before = try conversation([["INBOX"]])
    let incoming = try conversation([[], ["UNREAD"]])
    for initial in [[], [before]] {
        db.items = initial
        db.merge([incoming], arrivals: [incoming.id]) { _ in Issue.record("Archived delivery") }
        #expect(!db.items[0].inInbox && db.items[0].mailNotificationSubject == nil)
        #expect(db.items[0].revision == "m1")
    }
}
