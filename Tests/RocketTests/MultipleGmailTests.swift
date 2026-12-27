import Foundation
import Synchronization
import Testing

@testable import Rocket
@testable import RocketCore

private let home = "home@example.org"
private let work = "work@example.org"

@Test func mailboxLabelsDisambiguateAccountsWithoutShorteningTheReplyAddress() {
    var inbox = Inbox()
    var item = Samples.support()
    let address = "support@studio.example"
    let studio = Mailbox(email: address, cursor: "1")
    let personal = Mailbox(email: home, cursor: "2")
    inbox.mailboxes = [personal, studio]
    #expect(inbox.mailboxLabel(for: item) == nil)
    #expect(inbox.mailboxAddress(for: item) == nil)

    item.destination = .gmail(thread: "thread", to: "anna@pine.example", messageID: "id", subject: item.title)
    #expect(inbox.mailboxLabel(for: item) == "studio.example")
    #expect(inbox.mailboxAddress(for: item) == address)

    inbox.mailboxes.append(Mailbox(email: work, cursor: "3"))
    #expect(inbox.mailboxLabel(for: item) == "studio.example")
    for (account, label) in [(home, "home"), (work, "work")] {
        item.mailAccount = account
        #expect(inbox.mailboxLabel(for: item) == label)
        #expect(inbox.mailboxAddress(for: item) == account)
    }
    inbox.mailboxes.append(Mailbox(email: "work@studio.example", cursor: "4"))
    #expect(inbox.mailboxLabel(for: item) == work)
    item.mailAccount = home
    inbox.mailboxes = [personal]
    #expect(inbox.mailboxLabel(for: item) == nil)
    #expect(inbox.mailboxAddress(for: item) == nil)
}

/// Both accounts deliberately use the same thread, message and attachment IDs.
private final class FakeGmail: Sendable {
    let credentials = Mutex<[String: String]>([:])
    let requests = Mutex<[String]>([])
    let locked = Mutex<Set<String>>([])
    let sent = Mutex<Set<String>>([])

    var access: AccountAccess {
        AccountAccess(
            read: { [self] connection, interactive in
                if !interactive && locked.withLock({ $0.contains(connection.key) }) {
                    throw Vault.InteractionRequired()
                }
                guard let email = credentials.withLock({ $0[connection.key] }) else { throw SyncFailure.signIn }
                return Credential(token: email)
            },
            save: { [self] key, credential in credentials.withLock { $0[key] = credential.token } },
            backup: { [self] key in
                let original = credentials.withLock { $0[key] }
                return { [self] in credentials.withLock { $0[key] = original } }
            },
            remove: { [self] key in credentials.withLock { $0[key] = nil } },
            transport: Transport { [self] request in try respond(request) })
    }

    private func respond(_ request: URLRequest) throws -> Data {
        let url = try #require(request.url)
        let email = String((request.value(forHTTPHeaderField: "Authorization") ?? "").dropFirst(7))
        let cursor = email == home ? "101" : "202"
        let path = url.lastPathComponent
        requests.withLock { $0.append(email + "/" + path) }
        switch path {
        case "profile":
            return Data(#"{"emailAddress":"\#(email)","historyId":"\#(cursor)"}"#.utf8)
        case "labels": return Data("{}".utf8)
        case "threads":
            if url.query?.contains("before:") == true || url.query?.contains("labelIds=STARRED") == true {
                return Data("{}".utf8)
            }
            #expect(url.query?.contains("maxResults=20") == true && url.query?.contains("labelIds=INBOX") == true)
            return Data(#"{"threads":[{"id":"same"}]}"#.utf8)
        case "history":
            #expect(url.query?.contains("startHistoryId=" + cursor) == true)
            return Data(#"{"historyId":"\#(cursor)"}"#.utf8)
        case "same":
            if sent.withLock({ $0.contains(email) }) {
                return Data(
                    #"{"messages":[{"id":"out","labelIds":["SENT"],"snippet":"Sent","internalDate":"2"}]}"#.utf8)
            }
            return Data(
                """
                {"messages":[{"id":"in","labelIds":["INBOX","UNREAD"],"snippet":"Review","internalDate":"1",
                "payload":{"headers":[{"name":"From","value":"customer@example.org"},
                {"name":"To","value":"\(email)"},{"name":"Subject","value":"Project"},
                {"name":"Message-ID","value":"<original@example.org>"}],
                "parts":[{"filename":"report.txt","body":{"attachmentId":"part","size":16}}]}}]}
                """.utf8)
        case "part":
            return Data(#"{"data":"\#(Data(email.utf8).base64URL)"}"#.utf8)
        case "modify":
            #expect(url.path.hasSuffix("/messages/in/modify"))
            return Data("{}".utf8)
        case "sendAs":
            return Data(#"{"sendAs":[{"sendAsEmail":"\#(email)","isPrimary":true,"displayName":"Office"}]}"#.utf8)
        case "send":
            let body = try JSONDecoder().decode([String: String].self, from: #require(request.httpBody))
            #expect(body["threadId"] == "same")
            let raw = try #require(Data(urlEncoded: body["raw"] ?? ""))
            #expect(
                String(decoding: raw, as: UTF8.self).hasPrefix("From: Office <\(work)>\r\nTo: customer@example.org"))
            _ = sent.withLock { $0.insert(email) }
            return Data(#"{"id":"out","threadId":"same"}"#.utf8)
        default: throw Problem("Unexpected Gmail request: " + path)
        }
    }
}

@MainActor func waitForSync(_ model: Model) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while !model.syncing.isEmpty && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(model.syncing.isEmpty)
}

@MainActor private func withMailboxes(_ run: (Model, FakeGmail, Mailbox, Mailbox) async throws -> Void) async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let server = FakeGmail()
    let model = Model(folder: folder, access: server.access)
    defer {
        model.stop()
        try? FileManager.default.removeItem(at: folder)
    }
    model.db = Inbox()
    try await model.connect(credential: Credential(token: home))
    try await model.connect(credential: Credential(token: work))
    try await waitForSync(model)
    #expect(model.db.mailboxes.allSatisfy { $0.loadingRecent })
    #expect(model.nextRefresh != nil)
    model.refresh(manual: true)
    try await waitForSync(model)
    let first = try #require(model.db.mailbox(for: home))
    let second = try #require(model.db.mailbox(for: work))
    try #require(model.issues.isEmpty && model.db.items.count == 2)
    #expect(first.cursor == "101" && second.cursor == "202")
    #expect(first.id != second.id && model.db.connections == [first.id, second.id])
    #expect(!first.importing && !second.importing)
    #expect(model.nextRefresh == model.db.synced.values.min()?.addingTimeInterval(60))
    #expect(model.db.items[0].id != model.db.items[1].id)
    #expect(model.db.items.allSatisfy { $0.revision == "in" })
    #expect(model.db.synced.count == 2)
    try await run(model, server, first, second)
}

@Test @MainActor func localCatchUpTracksEachAvailableAccountAndHonorsStop() async throws {
    try await withMailboxes { model, _, first, second in
        for i in model.db.items.indices {
            model.db.items[i].posts[0].date = model.clock
        }
        for engine in [TriageEngine.api, .claude] {
            model.db.preferences.selectTriage(engine)
            model.db.preferences.triageSources = [.gmail]
            #expect(model.mailReview == nil)
            await model.prepareMail()
            #expect(model.decisions.count == 0)
        }

        model.db.preferences.selectTriage(.onDevice)
        model.db.preferences.triageSources = [.gmail]
        model.keychainRequired.insert(second.id)
        let single = try #require(model.mailReview)
        #expect(single.accounts == [first.email])
        model.keychainRequired.remove(second.id)
        #expect(model.mailReview != single)
        model.db.setPaused(true, for: second.id)
        #expect(model.mailReview == single)
        var future = try #require(model.db.items.first { $0.mailAccount == first.email })
        future.posts[0].date = model.clock + 86400
        future.destination = .gmail(thread: "future", to: future.correspondent, messageID: "", subject: future.title)
        model.merge([future], arrivals: [], initial: true)
        #expect(model.decisions.count == 0)
        // Stop on the main actor before the classifier starts.
        await model.prepareMail()
        #expect(model.decisions.count == 1)
        model.decisions.stopExistingMail()
        model.db.setPaused(false, for: second.id)
        #expect(model.mailReview?.accounts == [first.email, second.email])
        await model.prepareMail()
        #expect(model.decisions.count == 0)
    }
}

@Test @MainActor func freshInboxLeavesEarlierFilesAndCredentialsUntouched() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let files = ["inbox.sqlite", "inbox.json"].map { folder.appendingPathComponent($0) }
    let contents = Data("Private local state".utf8)
    for file in files { try contents.write(to: file) }
    let server = FakeGmail()
    server.credentials.withLock { $0["Gmail"] = home }
    let model = Model(folder: folder, access: server.access)
    defer { model.stop() }
    try #require(model.writable && model.db.connections.isEmpty)
    try await model.connect(credential: Credential(token: work))
    try await waitForSync(model)
    model.save()
    let saved = try model.store.load()
    let mailbox = try #require(saved.mailboxes.first)
    #expect(mailbox.email == work && mailbox.cursor == "202")
    #expect(server.credentials.withLock { $0 } == ["Gmail": home, mailbox.id.key: work])
    for file in files { #expect(try Data(contentsOf: file) == contents) }
}

@Test @MainActor func gmailSignInRejectsDuplicatesAndWrongReconnectWithoutOverwritingEitherToken() async throws {
    try await withMailboxes { model, server, first, second in
        let original = server.credentials.withLock { $0 }
        #expect(original == [first.id.key: home, second.id.key: work])
        await #expect(throws: Problem.self) {
            try await model.connect(credential: Credential(token: home))
        }
        await #expect(throws: Problem.self) {
            try await model.connect(
                credential: Credential(token: work), reconnecting: first.id)
        }
        #expect(server.credentials.withLock { $0 } == original)
        #expect(model.db.mailboxes == [first, second])
        model.toggleSync(first.id)
        #expect(model.nextSync(first.id) == nil)
        #expect(model.nextRefresh == model.nextSync(second.id))
        model.refresh(manual: true)
        try await waitForSync(model)
        #expect(model.db.mailbox(for: first.id) == first)
        #expect(model.db.mailbox(for: second.id)?.importing == false)
        try await model.connect(credential: Credential(token: home), reconnecting: first.id)
        try await waitForSync(model)
        #expect(model.db.mailbox(for: home)?.id == first.id)
        #expect(model.db.mailbox(for: home)?.importing == false)
        #expect(model.db.mailboxes.count == 2 && model.db.items.count == 2)
        #expect(server.requests.withLock { $0.filter { $0.hasSuffix("/same") }.count } == 2)
        #expect(server.requests.withLock { $0.filter { $0.hasSuffix("/threads") }.count } == 6)
    }
}

@Test @MainActor func gmailRelaunchAndDisconnectPreserveOtherAccountAndIndependentTimers() async throws {
    try await withMailboxes { model, server, first, second in
        var first = first
        var second = second
        first.pending = .init(ids: ["same"], initial: true, older: true, processed: 16, nextBatch: .now)
        second.pending = .init(ids: ["same"], initial: false, processed: 16, nextBatch: .now)
        model.db.updateMailbox(first)
        model.db.updateMailbox(second)
        model.retries[first.id, default: SyncRetry()].failed(SyncFailure.throttle(120), now: .now)
        #expect(model.nextRefresh == second.nextBatch)
        model.syncing.insert(second.id)
        #expect(model.nextRefresh == model.retries[first.id]?.retryAt)
        model.syncing.remove(second.id)
        model.save()
        let restored = Model(folder: model.store.url.deletingLastPathComponent(), access: server.access)
        defer { restored.stop() }
        server.locked.withLock { $0 = [first.id.key] }
        await restored.restoreGmail()
        #expect(restored.keychainRequired == [first.id])
        #expect(restored.nextRefresh == second.nextBatch)
        #expect(restored.syncStatus(first.id).contains(home))
        #expect(restored.db.mailboxes == [first, second])
        restored.refresh(manual: true, only: second.id)
        try await waitForSync(restored)
        #expect(restored.db.mailbox(for: home) == first)
        #expect(restored.db.mailbox(for: work)?.importing == false)
        for item in restored.db.items {
            var draft = try MailDraft(reply: item, from: #require(item.mailAccount), all: true)
            draft.text = "Private draft"
            restored.db.keep(draft)
            restored.db.rules.append(
                Rule(.gmail, sender: item.correspondent, bucket: .later, mailAccount: item.mailAccount))
        }
        restored.route.filters.mailAccount = home
        restored.disconnect(first.id)
        let remaining = try restored.store.load()
        #expect(restored.route.filters.mailAccount == nil && restored.keychainRequired.isEmpty)
        #expect(remaining.mailboxes.first?.id == second.id && remaining.connections == [second.id])
        #expect(remaining.items.map(\.mailAccount) == [work])
        #expect(remaining.rules.map(\.mailAccount) == [work])
        #expect(remaining.drafts.map(\.from) == [work])
        #expect(remaining.synced.count == 1 && remaining.synced[second.id] != nil)
        #expect(server.credentials.withLock { $0 } == [second.id.key: work])
        restored.refresh(manual: true)
        try await waitForSync(restored)
        #expect(restored.issues.isEmpty && restored.db.items.count == 1)
    }
}

@Test @MainActor func remainingMailboxCanGrantAndRevokeMCPWithoutEnablingTriage() async throws {
    try await withMailboxes { model, _, first, second in
        model.disconnect(first.id)
        #expect(model.db.mcpAccounts.isEmpty)
        model.db.preferences.mcpAccess = [second.id.key: .update]
        model.db.preferences.messageHooks = [second.id.key: MessageHook(agent: .codex)]
        model.save()
        let enabled = try model.store.load()
        #expect(enabled.mcpAccounts == [second.id.key: .update])
        #expect(enabled.preferences.messageHooks?[second.id.key]?.agent == .codex)
        #expect(enabled.preferences.triageSources?.contains(.gmail) != true)
        model.db.preferences.mcpAccess = nil
        model.save()
        let saved = try model.store.load()
        #expect(saved.mcpAccounts.isEmpty)
        #expect(saved.preferences.messageHooks?[second.id.key] == nil)
    }
}

@Test @MainActor func revokingMCPLeavesTriageAloneAndPausingSyncCancelsIt() async throws {
    try await withMailboxes { model, _, _, second in
        var item = try #require(model.db.items.first { $0.mailAccount == second.email })
        for engine in [TriageEngine.onDevice, .appleIntelligence, .api, .claude] {
            model.db.setPaused(false, for: second.id)
            model.db.preferences.mcpAccess = [second.id.key: .update]
            model.db.preferences.selectTriage(engine)
            model.db.preferences.triageSources = [.gmail]
            let inputs = try (0..<2).map { index in
                item.id = "mail-\(index)"
                return try #require(model.db.candidate(item))
            }
            try model.decisions.submitExistingMail(
                inputs, automatic: engine.runsOnMac, current: { _ in true }, deliver: { _, _ in })
            #expect(model.decisions.count == 2)
            model.db.preferences.mcpAccess = nil
            #expect(model.db.candidate(item) != nil)
            #expect(model.decisions.count == 2)
            model.toggleSync(second.id)
            #expect(model.db.candidate(item) == nil)
            #expect(model.decisions.count == 0)
            #expect(model.decisions.existingMail?.remaining == 0)
            model.decisions.cancel()
        }
    }
}

@Test @MainActor func repliesAttachmentsAndReadActionsUseTheOwningMailbox() async throws {
    try await withMailboxes { model, server, first, second in
        model.chooseScope(.all)
        #expect(model.rows.count == 2)
        model.route.filters.mailAccount = work
        let item = try #require(model.rows.first)
        #expect(model.rows.count == 1 && item.mailAccount == work)
        model.compose()
        #expect(model.composing?.from == work)
        model.route.filters.mailAccount = home
        let personal = try #require(model.rows.first)
        model.compose(reply: item)
        var reply = try #require(model.composing)
        #expect(reply.from == work && reply.thread == "same" && reply.cc.isEmpty)
        model.composing = nil
        reply.text = "Confirmed"
        var unrelated = try MailDraft(reply: personal, from: home, all: true)
        unrelated.text = "Different draft"
        unrelated.accepted = "out"
        unrelated.attempted = .now
        model.db.keep(unrelated)
        model.db.keep(reply)
        #expect(model.db.replyDraft(for: item) == reply && model.db.replyDraft(for: personal) == unrelated)
        let part = try #require(item.posts.last?.mail?.attachments.first)
        for box in [first, second] {
            let file = MailAttachment(account: box.email, message: "in", part: part, connection: box.id)
            let url = try await model.attachments.url(for: file)
            #expect(try Data(contentsOf: url) == Data(box.email.utf8))
        }
        model.toggleRead(item)
        try await waitForSync(model)
        #expect(model.lookup(item.id)?.unread == false && model.lookup(personal.id)?.unread == true)
        #expect(server.requests.withLock { $0.last } == work + "/modify")
        try model.queueSend(reply, delay: .zero)
        let pending = try #require(model.pendingSend)
        #expect(pending.outgoing.belongs(to: item) && !pending.outgoing.belongs(to: personal))
        await pending.job.value
        #expect(model.error == nil && model.db.drafts == [unrelated])
        #expect(server.sent.withLock { $0 } == [work])
        #expect(model.lookup(item.id)?.revision == "out")
        #expect(model.lookup(personal.id)?.revision == "in")
        #expect(model.db.items.count == 2)
    }
}

// Exercise both cached and direct downloads using the actual byte count returned by FakeGmail.
@Test(.timeLimit(.minutes(1)), arguments: [work.utf8.count - 1, work.utf8.count + 1])
@MainActor func disconnectDuringSaveOnlyInvalidatesThatAccountsAttachments(cacheLimit: Int) async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let server = FakeGmail()
    var access = server.access
    let fetch = access.transport.fetch
    let (started, signal) = AsyncStream<Void>.makeStream()
    let (resume, gate) = AsyncStream<Void>.makeStream()
    access.transport.fetch = { request in
        signal.finish()
        for await _ in resume {}
        return try await fetch(request)
    }
    let model = Model(
        folder: folder, access: access, attachments: AttachmentStore(access: access, limit: cacheLimit))
    defer {
        gate.finish()
        model.stop()
        try? FileManager.default.removeItem(at: folder)
    }
    model.db = Inbox()
    let first = try model.db.addMailbox(Mailbox(email: home, cursor: "1"))
    let second = try model.db.addMailbox(Mailbox(email: work, cursor: "2"))
    server.credentials.withLock { $0 = [first.id.key: home, second.id.key: work] }
    let cached = MailPart(id: "cached", name: "report.txt", size: 1, bytes: Data([1]))
    let old = MailAttachment(account: home, message: "in", part: cached, connection: first.id)
    let kept = MailAttachment(account: work, message: "in", part: cached, connection: second.id)
    let export = model.attachments.generation(for: home)
    let removedURL = try await model.attachments.url(for: old)
    let keptURL = try await model.attachments.url(for: kept)
    let target = folder.appendingPathComponent("report.txt")
    let download = MailAttachment(
        account: work, message: "in", part: MailPart(id: "part", name: "report.txt", size: work.utf8.count),
        connection: second.id)
    let save = Task { try await model.attachments.save(download, to: target) }
    for await _ in started {}
    model.disconnect(first.id)
    gate.finish()
    try await save.value
    #expect(try Data(contentsOf: target) == Data(work.utf8))
    #expect(!FileManager.default.fileExists(atPath: removedURL.path))
    #expect(try await model.attachments.url(for: kept) == keptURL)
    await #expect(throws: CancellationError.self) { try await model.attachments.url(for: old, generation: export) }
}

@Test @MainActor func earlierMailAndHistoryFailuresStayWithTheRequestedAccount() async throws {
    try await withMailboxes { model, server, first, second in
        // A stale token must fail profile validation before any history lookup.
        server.credentials.withLock { $0[first.id.key] = work }
        model.refresh(manual: true)
        try await waitForSync(model)
        #expect(model.issues[first.id] != nil && model.issues[second.id] == nil)
        #expect(model.db.mailbox(for: home) == first)
        let previous = try #require(model.db.mailbox(for: work))
        #expect(!previous.importing)
        server.requests.withLock { $0.removeAll() }
        model.loadEarlierMail(previous.earlierWindow, for: second.id)
        try await waitForSync(model)
        #expect(model.db.mailbox(for: work)?.earliest == previous.earlierWindow.start)
        #expect(model.db.mailbox(for: home) == first)
        #expect(server.requests.withLock { $0 } == [work + "/profile", work + "/threads", work + "/threads"])
    }
}

@Test @MainActor func googleContactsRefreshIndependentlyAndForgetOnlyDisconnectedAddress() async {
    await withInbox { model in
        for account in [home, work] {
            model.photos.refresh(
                account: account,
                credential: Credential(token: account, scopes: [GoogleAccess.contacts, GoogleAccess.profile]),
                transport: Transport { request in
                    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + account)
                    if request.url?.lastPathComponent == "me" {
                        return Data(#"{"names":[{"displayName":"Owner \#(account)"}]}"#.utf8)
                    }
                    return Data(
                        #"{"connections":[{"emailAddresses":[{"value":"friend-\#(account)"}],"names":[{"displayName":"Friend"}]}]}"#
                            .utf8)
                })
        }
        while model.photos.loading { await Task.yield() }
        #expect(model.photos.contacts.count == 2)
        #expect(model.photos.google[work]?.profile?.name == "Owner " + work)
        #expect(model.photos.google[home]?.contacts.map(\.email) == ["friend-" + home])
        model.photos.forgetGoogle(account: home)
        #expect(model.photos.google[home] == nil)
        #expect(model.photos.contacts.map(\.email) == ["friend-" + work])
    }
}

@Test @MainActor func globalPagesPreserveTheInboxAccountWithoutFilteringTheDirectory() async throws {
    try await withMailboxes { model, _, _, _ in
        model.chooseScope(.priority)
        model.filterMailbox(work)
        model.showMailboxPage(.people)
        #expect(model.route.filters.mailAccount == nil)
        model.showMailboxPage(.search, query: "Project")
        await model.runSearch()
        #expect(Set(model.rows.compactMap(\.mailAccount)) == Set([home, work]))
        model.closeSearch()
        model.showMailboxPage(.updates)
        #expect(model.route.filters.mailAccount == work)
        model.showMailboxPage(.inbox)
        #expect(model.route.filters.mailAccount == work && model.inboxScope == .priority)
        model.showMailboxPage(.archive)
        model.filterMailbox(home)
        model.showMailboxPage(.inbox)
        #expect(model.route.filters.mailAccount == home)
    }
}

@Test @MainActor func conversationNavigationRetainsTheSelectedMailbox() async throws {
    try await withMailboxes { model, _, _, _ in
        model.chooseScope(.all)
        model.filterMailbox(work)
        let row = try #require(model.rows.first)
        model.open(row.id)
        try await waitForSync(model)
        #expect(model.recentRecipients(from: home).isEmpty)
        #expect(model.recentRecipients(from: work).contains("customer@example.org"))
        model.compose()
        var draft = try #require(model.newMessage)
        draft.text = "Work in progress"
        model.db.keep(draft)
        model.filterMailbox(home)
        #expect(model.item == nil && model.newMessage == nil && model.draftRow == nil)
        model.showMailboxPage(.archive)
        #expect(model.route.filters.mailAccount == home)
        model.showMailboxPage(.later)
        model.showMailboxPage(.inbox)
        #expect(model.inboxScope == .all && model.route.filters.mailAccount == home)
        model.showMailboxPage(.archive)
        model.compose()
        #expect(model.newMessage?.from == home)
        model.startSearch()
        model.route.query = "Project"
        await model.runSearch()
        let hit = try #require(model.rows.first)
        #expect(model.rows.count == 1 && hit.mailAccount == home)
        model.open(hit.id)
        #expect(model.rows.first?.id == hit.id)
        await model.runSearch()
        #expect(model.rows.count == 1 && model.rows.first?.unread == false)
        model.filterMailbox(work)
        #expect(model.rows.isEmpty && model.draftRow == draft)
        await model.runSearch()
        #expect(model.rows.map(\.id) == [row.id])
    }
}

@Test @MainActor func automaticGmailChecksFollowActivityAndRespectPausedAccounts() async throws {
    try await withMailboxes { model, server, first, second in
        let now = Date.now
        model.db.synced = [first.id: now, second.id: now.addingTimeInterval(-2)]
        #expect(model.nextRefresh == now.addingTimeInterval(58))
        model.appActive = true
        #expect(model.nextRefresh == now.addingTimeInterval(8))
        model.refresh(manual: false)
        #expect(model.syncing.isEmpty)
        model.appActive = false

        let generation = model.dbGeneration
        server.requests.withLock { $0.removeAll() }
        model.becameActive()
        #expect(model.syncing == [first.id, second.id])
        model.wake()
        try await waitForSync(model)
        #expect(server.requests.withLock { $0.sorted() } == [home + "/profile", work + "/profile"])
        #expect(model.dbGeneration == generation)
        let checked = try #require(model.lastSync(first.id))
        #expect(checked >= now && model.nextSync(first.id) == checked.addingTimeInterval(10))

        model.appActive = false
        #expect(model.nextSync(first.id) == checked.addingTimeInterval(60))
        model.db.setPaused(true, for: second.id)
        server.requests.withLock { $0.removeAll() }
        model.wake()
        try await waitForSync(model)
        #expect(server.requests.withLock { $0 } == [home + "/profile"])
        #expect(model.nextSync(second.id) == nil)
        model.db.preferences.refreshSchedule = .minutes(10)
        model.becameActive()
        model.wake()
        #expect(model.syncing.isEmpty)
        #expect(model.nextSync(first.id) == model.lastSync(first.id)?.addingTimeInterval(600))
    }
}

@Test @MainActor func activationAndWakeRespectManualModeKeychainAndMailboxDeadlines() async throws {
    try await withMailboxes { model, server, first, second in
        server.requests.withLock { $0.removeAll() }
        model.db.preferences.refreshSchedule = .minutes(0)
        model.becameActive()
        model.wake()
        #expect(model.nextRefresh == nil && model.syncing.isEmpty)
        model.db.preferences.refreshSchedule = .automatic
        model.keychainRequired.insert(first.id)
        model.retries[second.id, default: SyncRetry()].failed(SyncFailure.throttle(120), now: .now)
        model.becameActive()
        model.wake()
        #expect(model.nextRefresh == model.retries[second.id]?.retryAt && model.syncing.isEmpty)
        model.retries[second.id]?.failed(SyncFailure.signIn, now: .now)
        model.wake()
        #expect(model.nextRefresh == nil && model.syncing.isEmpty)

        var pending = first
        pending.pending = .init(ids: ["same"], initial: false, processed: 1, nextBatch: .now.addingTimeInterval(30))
        model.db.updateMailbox(pending)
        model.keychainRequired = []
        model.becameActive()
        model.wake()
        #expect(model.nextRefresh == pending.nextBatch && model.syncing.isEmpty)
        model.retries[first.id, default: SyncRetry()].failed(URLError(.notConnectedToInternet), now: .now)
        model.wake(fromSleep: false)
        #expect(model.nextRefresh == pending.nextBatch && model.syncing.isEmpty)
        #expect(server.requests.withLock { $0.isEmpty })

        // Once due, even an unchanged profile must continue the import.
        pending.pending = .init(ids: ["same"], initial: false, processed: 1, nextBatch: .now)
        model.db.updateMailbox(pending)
        await model.waitForRefresh()
        try await waitForSync(model)
        #expect(server.requests.withLock { $0 } == [home + "/profile", home + "/history", home + "/same"])
        #expect(model.db.mailbox(for: first.id)?.importing == false)
        #expect(model.retries[first.id] == nil)
    }
}

@Test @MainActor func idleChecksCannotPostponeHistoryAndPeriodicCheckCatchesOverdueTimers() async throws {
    try await withMailboxes { model, server, first, second in
        let last = Date.now.addingTimeInterval(-600)
        model.db.synced[first.id] = last
        model.lastIdleCheck[first.id] = last.addingTimeInterval(599)
        #expect(model.nextRefresh == last.addingTimeInterval(600))
        server.requests.withLock { $0.removeAll() }
        await model.waitForRefresh()
        try await waitForSync(model)
        #expect(server.requests.withLock { $0 } == [home + "/profile", home + "/history"])
        #expect(model.lastIdleCheck[first.id] == nil)
        #expect(model.db.synced[first.id] != last)

        // Simulate the wall clock passing one account's deadline before the timer wakes.
        model.db.preferences.refreshSchedule = .minutes(60)
        model.db.synced[second.id] = .now.addingTimeInterval(-3601)
        server.requests.withLock { $0.removeAll() }
        model.periodicCheck()
        #expect(model.syncing == [second.id])
        try await waitForSync(model)
        #expect(server.requests.withLock { $0 } == [work + "/profile", work + "/history"])
    }
}

@Test @MainActor func addingAFirstMailboxCannotActivateHiddenProviderConsent() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let server = FakeGmail()
    let m = Model(folder: folder, access: server.access)
    defer {
        m.stop()
        try? FileManager.default.removeItem(at: folder)
    }
    m.db.preferences.selectTriage(.api)
    m.db.preferences.triageSources = [.gmail, .local]
    try await m.connect(credential: Credential(token: home))
    try await waitForSync(m)
    #expect(m.db.preferences.triageSources == [.local])
    m.db.preferences.triageSources = [.gmail, .local]
    try await m.connect(credential: Credential(token: work))
    try await waitForSync(m)
    #expect(m.db.preferences.triageSources == [.gmail, .local])
    #expect(m.db.mcpAccounts.isEmpty)
    let added = try #require(m.db.items.first { $0.mailAccount == work })
    #expect(m.db.candidate(added) != nil)
    var sent = added
    sent.posts.append(Post("You", "Can you confirm?", mine: true))
    sent.revision = try #require(sent.posts.last?.id)
    #expect(m.db.candidate(sent) == nil)
    #expect(m.decisions.count == 0)
}
