import Foundation
import Synchronization
import Testing

@testable import Rocket
@testable import RocketCore

private final class ArchiveMailbox: Sendable {
    let box = Mailbox(email: "work@example.org", cursor: "1")
    let writes = Mutex<[[String: [String]]]>([])
    let failure = Mutex<(any Error)?>(nil)
    let scope = Mutex(true)
    let otherAccount = Mutex(false)
    let onRequest = Mutex<(@MainActor @Sendable (String) -> Void)?>(nil)

    var access: AccountAccess {
        AccountAccess(
            read: { [self] id, _ in
                #expect(id == box.id)
                return Credential(token: "work", scopes: scope.withLock { $0 } ? [GoogleAccess.mail] : [])
            },
            remove: { _ in },
            transport: Transport { [self] request in
                let url = try #require(request.url)
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer work")
                #expect(url.host == "gmail.googleapis.com")
                let callback = onRequest.withLock { $0 }
                switch url.lastPathComponent {
                case "profile":
                    await callback?("profile")
                    let email = otherAccount.withLock { $0 } ? "someone@example.org" : box.email
                    return Data(#"{"emailAddress":"\#(email)","historyId":"1"}"#.utf8)
                case "history":
                    await callback?("history")
                    return Data(#"{"historyId":"1"}"#.utf8)
                case "threads": return Data("{}".utf8)
                case "labels":
                    #expect(request.httpMethod == "GET")
                    await callback?("labels")
                    return Data(#"{"labels":[{"name":"Rocket/Pinned","id":"Label_P","type":"user"}]}"#.utf8)
                case "batchModify":
                    let body = try JSONDecoder().decode([String: [String]].self, from: #require(request.httpBody))
                    writes.withLock { $0.append(body) }
                    await callback?("batchModify")
                    if let error = failure.withLock({ $0 }) { throw error }
                    return Data()
                case "modify":
                    let id = url.deletingLastPathComponent().lastPathComponent
                    var body = try JSONDecoder().decode([String: [String]].self, from: #require(request.httpBody))
                    body["ids"] = [id]
                    writes.withLock { $0.append(body) }
                    if id == "first" { throw MailError.missing }
                    return Data(#"{"id":"\#(id)"}"#.utf8)
                default:
                    Issue.record("Unexpected request to \(url.path)")
                    throw Problem("Unexpected Gmail request")
                }
            })
    }

    func item(in owner: Mailbox? = nil, reply: Bool = false) throws -> Item {
        let mailbox = owner ?? box
        var messages: [[String: Any]] = [
            ["id": "old", "labelIds": [], "internalDate": "1"],
            ["id": "first", "labelIds": ["INBOX", "STARRED", "UNREAD"], "internalDate": "2"],
            ["id": "sent", "labelIds": ["SENT"], "internalDate": "3"],
            ["id": "last", "labelIds": ["INBOX", "UNREAD"], "internalDate": "4"],
        ]
        if reply { messages.append(["id": "reply", "labelIds": ["INBOX", "UNREAD"], "internalDate": "5"]) }
        let thread = JSON(["messages": messages])
        return try mailbox.localItem(#require(Service.parseThread(thread, id: "same", account: mailbox.email)))
    }

    @MainActor func withInbox(_ run: (Model, Item) async throws -> Void) async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let model = Model(folder: folder, contactPermission: nil, access: access)
        defer {
            onRequest.withLock { $0 = nil }
            model.stop()
            try? FileManager.default.removeItem(at: folder)
        }
        let home = Mailbox(email: "home@example.org", cursor: "1")
        model.db = Inbox()
        model.db.mailboxes = [home, box]
        let work = try item()
        model.db.items = [try item(in: home), work]
        try await run(model, work)
    }
}

private let archive = ["ids": ["first", "last"], "removeLabelIds": ["INBOX"]]
private let reopen = ["ids": ["first", "last"], "addLabelIds": ["INBOX"]]

@Test @MainActor func gmailArchiveReopenAndUndoUseOnlyTheOwningMailbox() async throws {
    let gmail = ArchiveMailbox()
    try await gmail.withInbox { model, work in
        let personal = model.db.items[0]
        model.db.preferences.refreshMinutes = 0
        let generation = model.semanticGeneration
        model.move(work, to: .closed)
        #expect(model.lookup(work.id)?.bucket == .closed)
        try await waitForSync(model)
        #expect(gmail.writes.withLock { $0 } == [archive])
        #expect(model.semanticGeneration == generation)
        #expect(model.issues.isEmpty && model.db.synced.isEmpty)
        let closed = try #require(model.lookup(work.id))
        #expect(closed.posts.allSatisfy { $0.mail?.hints?.inbox == false })
        #expect(closed.posts.last?.mail?.hints?.unread == true)
        #expect(closed.posts[1].mail?.hints?.starred == true)
        let saved = try model.store.load()
        #expect(saved.pendingGmailChanges?.isEmpty == true)
        #expect(saved.items.last == closed)
        // A subsequent Gmail refresh reports no INBOX labels. Reopen must
        // still know which messages this client removed from the inbox.
        var remote = try gmail.item()
        for i in remote.posts.indices { remote.posts[i].mail?.hints?.inbox = false }
        model.mergeMail([remote])
        model.move(try #require(model.lookup(work.id)), to: .needs)
        try await waitForSync(model)
        model.undo()
        try await waitForSync(model)
        #expect(model.lookup(work.id)?.bucket == .closed)
        model.undo()
        try await waitForSync(model)
        #expect(gmail.writes.withLock { $0 } == [archive, reopen, archive, reopen])
        #expect(model.lookup(work.id) == work)
        #expect(model.lookup(personal.id) == personal)
    }
}

@Test @MainActor func gmailArchiveUndoDuringWriteWinsAndKeepsLocalEdits() async throws {
    let gmail = ArchiveMailbox()
    try await gmail.withInbox { model, work in
        gmail.onRequest.withLock {
            $0 = { path in
                guard path == "batchModify", gmail.writes.withLock({ $0.count }) == 1 else { return }
                model.edit(work.id) { $0.draft = "Keep this edit" }
                model.undo()
            }
        }
        model.move(work, to: .closed)
        try await waitForSync(model)
        #expect(gmail.writes.withLock { $0 } == [archive, reopen])
        #expect(model.lookup(work.id)?.draft == "Keep this edit")
        #expect(model.lookup(work.id)?.bucket == work.bucket)
        #expect(model.db.pendingGmailChanges?.isEmpty == true)
    }
}

@Test @MainActor func gmailArchiveDuringSyncDrainsAfterCollection() async throws {
    let gmail = ArchiveMailbox()
    try await gmail.withInbox { model, work in
        gmail.onRequest.withLock {
            $0 = { path in
                if path == "history" { model.move(work, to: .closed) }
            }
        }
        model.refresh(manual: true, only: gmail.box.id)
        try await waitForSync(model)
        #expect(gmail.writes.withLock { $0 } == [archive])
        #expect(model.lookup(work.id)?.bucket == .closed)
        #expect(model.issues.isEmpty)
    }
}

@Test @MainActor func gmailArchiveRetriesAfterRelaunchWithoutArchivingNewReplies() async throws {
    let gmail = ArchiveMailbox()
    try await gmail.withInbox { model, work in
        gmail.failure.withLock { $0 = SyncFailure.throttle(60) }
        model.move(work, to: .closed)
        try await waitForSync(model)
        #expect(model.issues[gmail.box.id]?.contains("pending") == true)
        #expect(model.retries[gmail.box.id]?.blockedUntil != nil)
        model.refresh(manual: true, only: gmail.box.id)
        #expect(model.syncing.isEmpty)
        #expect(try model.store.load().pendingGmailChanges?.count == 1)
        model.stop()
        gmail.failure.withLock { $0 = nil }
        let restored = Model(
            folder: model.store.url.deletingLastPathComponent(), contactPermission: nil, access: gmail.access)
        defer { restored.stop() }
        restored.mergeMail([try gmail.item(reply: true)])
        restored.refresh(manual: true, only: gmail.box.id)
        try await waitForSync(restored)
        #expect(gmail.writes.withLock { $0 } == [archive, archive])
        let latest = try #require(restored.lookup(work.id))
        #expect(latest.revision == "reply" && latest.inInbox && latest.unread)
        #expect(latest.posts.last?.mail?.hints?.inbox == true)
        #expect(try restored.store.load().pendingGmailChanges?.isEmpty == true)
    }
}

@Test @MainActor func gmailArchiveRejectsWrongAccountsAndInsufficientGrants() async throws {
    let gmail = ArchiveMailbox()
    try await gmail.withInbox { model, work in
        gmail.otherAccount.withLock { $0 = true }
        model.move(work, to: .closed)
        try await waitForSync(model)
        #expect(model.issues[gmail.box.id] != nil && gmail.writes.withLock { $0.isEmpty })
        gmail.otherAccount.withLock { $0 = false }
        gmail.scope.withLock { $0 = false }
        model.refresh(manual: true, only: gmail.box.id)
        try await waitForSync(model)
        #expect(model.issues[gmail.box.id]?.contains("Reconnect") == true)
        #expect(model.retries[gmail.box.id] == nil && model.nextSync(gmail.box.id) != nil)
        #expect(gmail.writes.withLock { $0.isEmpty })
        #expect(model.db.pendingGmailChanges?.count == 1)
        gmail.scope.withLock { $0 = true }
        model.refresh(manual: true, only: gmail.box.id)
        try await waitForSync(model)
        #expect(gmail.writes.withLock { $0 } == [archive])
        #expect(model.issues.isEmpty)
    }
}

@Test @MainActor func pausingDuringGmailLabelLookupKeepsThePinQueuedForResume() async throws {
    let gmail = ArchiveMailbox()
    try await gmail.withInbox { model, work in
        gmail.onRequest.withLock {
            $0 = { path in
                if path == "labels" { model.toggleSync(gmail.box.id) }
            }
        }
        model.togglePin(work)
        try await waitForSync(model)
        #expect(model.paused(gmail.box.id) && gmail.writes.withLock { $0.isEmpty })
        #expect(try model.store.load().pendingGmailChanges?.count == 1)
        gmail.onRequest.withLock { $0 = nil }
        model.toggleSync(gmail.box.id)
        try await waitForSync(model)
        #expect(model.db.pendingGmailChanges?.isEmpty == true && model.lookup(work.id)?.pinned == true)
        #expect(gmail.writes.withLock { $0 } == [["ids": ["old"], "addLabelIds": ["Label_P"]]])
    }
}

@Test @MainActor func gmailArchiveUndoBeforeSubmissionCancelsTheWrite() async throws {
    let gmail = ArchiveMailbox()
    try await gmail.withInbox { model, work in
        model.toggleSync(gmail.box.id)
        model.move(work, to: .closed)
        model.undo()
        #expect(model.db.pendingGmailChanges?.isEmpty == true)
        model.toggleSync(gmail.box.id)
        try await waitForSync(model)
        #expect(model.lookup(work.id) == work && gmail.writes.withLock { $0.isEmpty })

        gmail.onRequest.withLock {
            $0 = { path in
                if path == "profile" { model.undo() }
            }
        }
        model.move(work, to: .closed)
        try await waitForSync(model)
        #expect(model.db.pendingGmailChanges?.isEmpty == true)
        #expect(model.lookup(work.id) == work && gmail.writes.withLock { $0.isEmpty })
    }
}

@Test @MainActor func gmailArchiveUndoAfterTimeoutStillRestoresInbox() async throws {
    let gmail = ArchiveMailbox()
    try await gmail.withInbox { model, work in
        gmail.failure.withLock { $0 = URLError(.timedOut) }
        model.move(work, to: .closed)
        try await waitForSync(model)
        try #require(model.issues[gmail.box.id] != nil)
        model.undo()
        gmail.failure.withLock { $0 = nil }
        model.refresh(manual: true, only: gmail.box.id)
        try await waitForSync(model)
        #expect(gmail.writes.withLock { $0 } == [archive, reopen])
        #expect(model.issues.isEmpty && model.lookup(work.id) == work)
    }
}

@Test @MainActor func gmailArchiveUndoOfNewerReplyKeepsEarlierOfflineArchive() async throws {
    let gmail = ArchiveMailbox()
    try await gmail.withInbox { model, work in
        model.toggleSync(gmail.box.id)
        model.move(work, to: .closed)
        model.mergeMail([try gmail.item(reply: true)])
        let latest = try #require(model.lookup(work.id))
        model.move(latest, to: .closed)
        #expect(model.db.pendingGmailChanges?.map(\.messages) == [["first", "last"], ["reply"]])
        model.undo()
        model.toggleSync(gmail.box.id)
        try await waitForSync(model)
        #expect(gmail.writes.withLock { $0 } == [archive])
        #expect(model.lookup(work.id)?.posts.last?.mail?.hints?.inbox == true)
        #expect(model.lookup(work.id)?.inInbox == true)
    }
}

@Test @MainActor func gmailArchiveSkipsDeletedMailAndFinishesTheQueue() async throws {
    let gmail = ArchiveMailbox()
    try await gmail.withInbox { model, work in
        model.toggleSync(gmail.box.id)
        model.move(work, to: .closed)
        model.mergeMail([try gmail.item(reply: true)])
        model.move(try #require(model.lookup(work.id)), to: .closed)
        gmail.failure.withLock { $0 = MailError.missing }
        model.toggleSync(gmail.box.id)
        try await waitForSync(model)
        let singles = ["first", "last", "reply"].map { ["ids": [$0], "removeLabelIds": ["INBOX"]] }
        #expect(gmail.writes.withLock { $0 } == [archive] + singles)
        #expect(model.db.pendingGmailChanges?.isEmpty == true && model.issues.isEmpty)
        #expect(model.message?.contains("no longer available") == true)
    }
}

@Test @MainActor func gmailArchiveRespectsPauseAndDisconnect() async throws {
    let gmail = ArchiveMailbox()
    try await gmail.withInbox { model, work in
        model.toggleSync(gmail.box.id)
        model.move(work, to: .closed)
        #expect(model.syncing.isEmpty && model.db.pendingGmailChanges?.count == 1)
        model.toggleSync(gmail.box.id)
        try await waitForSync(model)
        #expect(gmail.writes.withLock { $0 } == [archive])
        model.toggleSync(gmail.box.id)
        model.undo()
        #expect(model.db.pendingGmailChanges?.count == 1)
        model.disconnect(gmail.box.id)
        #expect(try model.store.load().pendingGmailChanges?.isEmpty == true)
        #expect(gmail.writes.withLock { $0 } == [archive])
    }
}

@Test @MainActor func gmailArchiveIgnoresLocalMovesAndStaleUndo() async throws {
    let gmail = ArchiveMailbox()
    try await gmail.withInbox { model, work in
        model.toggleSync(gmail.box.id)
        model.snooze(work, until: Date.now.addingTimeInterval(3600))
        model.move(try #require(model.lookup(work.id)), to: .needs)
        model.move(work, to: .hidden)
        model.move(work, to: .inbox)
        model.toggleRead(work)
        #expect(model.syncing.isEmpty && model.db.pendingGmailChanges?.isEmpty == true)
        model.toggleSync(gmail.box.id)
        try await waitForSync(model)
        model.move(work, to: .closed)
        try await waitForSync(model)
        model.mergeMail([try gmail.item(reply: true)])
        model.undo()
        model.move(work, to: .closed)
        try await waitForSync(model)
        #expect(model.lookup(work.id)?.inInbox == true)
        #expect(gmail.writes.withLock { $0 } == [archive])
    }
}
