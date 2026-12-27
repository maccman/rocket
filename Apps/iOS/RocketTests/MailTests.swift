import Foundation
import Observation
import RocketCore
import Synchronization
import Testing

@testable import Rocket

@MainActor func waitForMailSync(_ model: Model, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    // Wait for the last checkpoint, including writes queued mid-sync. Each
    // caller has a test time limit so a stalled operation still fails.
    for await done in Observations({ model.syncing.isEmpty }) where done { break }
    try Task.checkCancellation()
    try #require(model.syncing.isEmpty && model.issues.isEmpty, sourceLocation: sourceLocation)
}

@MainActor struct MailTests {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let owner = "support@studio.example"

    private func makeModel(transport: Transport) throws -> Model {
        try LocalPaths.prepare(folder)
        let access = AccountAccess(
            read: { _, _ in Credential(token: "test") },
            save: { _, _ in Issue.record("Unexpected Keychain write") },
            remove: { _ in Issue.record("Unexpected Keychain removal") }, transport: transport,
            setLockedAccess: { _, _ in })
        let m = Model(folder: folder, contactPermission: nil, access: access)
        m.resetSamples()
        m.finishWelcome(samples: true)
        return m
    }

    private var offline: Transport {
        Transport { _ in
            Issue.record("Unexpected network access")
            throw URLError(.notConnectedToInternet)
        }
    }

    @Test(.timeLimit(.minutes(1))) func snoozeAndUndoTouchOnlyTheTimestampWhileArchiveChangesInbox() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let writes = Mutex<[[String: [String]]]>([])
        let transport = Transport { request in
            switch request.url?.lastPathComponent {
            case "profile": return Data(#"{"emailAddress":"support@studio.example","historyId":"1"}"#.utf8)
            case "invoice": return Data(#"{"messages":[{"id":"in","labelIds":["INBOX","UNREAD"]}]}"#.utf8)
            case "labels":
                return Data(
                    #"{"labels":[{"name":"Rocket/Snoozed/2099-01-02T030405Z","id":"Label_Time","type":"user"}]}"#.utf8)
            case "in": return Data(#"{"labelIds":["INBOX","UNREAD","Label_Time"]}"#.utf8)
            case "modify":
                #expect(request.url?.path.hasSuffix("/messages/in/modify") == true)
                let body = try JSONDecoder().decode([String: [String]].self, from: #require(request.httpBody))
                writes.withLock { $0.append(body) }
                return Data(#"{"id":"in"}"#.utf8)
            default: throw Problem("Unexpected Gmail request")
            }
        }
        let m = try makeModel(transport: transport)
        defer { m.stop() }
        let box = try m.db.addMailbox(Mailbox(email: owner, cursor: "1"))
        let service = Service(token: "test", transport: transport)
        let remote = try await service.thread("invoice", account: owner)
        let item = try box.localItem(#require(remote))
        m.db.items = [item]
        let wake = try Date("2099-01-02T03:04:05Z", strategy: .iso8601)
        m.snooze(item, until: wake)
        try await waitForMailSync(m)
        #expect(m.lookup(item.id)?.wake == wake && m.lookup(item.id)?.bucket == .later)
        m.undo()
        try await waitForMailSync(m)
        #expect(m.lookup(item.id)?.inInbox == true && m.lookup(item.id)?.wake == nil)
        for archived in [true, false] {
            if archived { m.move(item, to: .closed) } else { m.undo() }
            try await waitForMailSync(m)
            #expect((m.lookup(item.id)?.bucket == .closed) == archived)
        }
        #expect(
            writes.withLock { $0 } == [
                ["addLabelIds": ["Label_Time"]], ["removeLabelIds": ["Label_Time"]],
                ["removeLabelIds": ["INBOX"]], ["addLabelIds": ["INBOX"]],
            ])
    }

    @Test(.timeLimit(.minutes(1))) func openingAndPinningMailThenReceivingAnArchiveFromAnotherDevice() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let writes = Mutex<[[String: [String]]]>([])
        let transport = Transport { request in
            switch request.url?.lastPathComponent {
            case "profile": return Data(#"{"emailAddress":"support@studio.example","historyId":"2"}"#.utf8)
            case "labels":
                #expect(request.httpMethod == "GET")
                return Data(#"{"labels":[{"name":"Rocket/Pinned","id":"Label_3","type":"user"}]}"#.utf8)
            case "threads": return Data(#"{"threads":[]}"#.utf8)
            case "history":
                return Data(
                    #"{"historyId":"2","history":[{"labelsRemoved":[{"message":{"id":"m","threadId":"t"},"labelIds":["INBOX"]}]}]}"#
                        .utf8)
            case "t":
                let labels = writes.withLock { $0.isEmpty ? ["INBOX", "UNREAD"] : ["Label_3"] }
                return try JSONSerialization.data(withJSONObject: ["messages": [["id": "m", "labelIds": labels]]])
            case "modify":
                #expect(request.url?.path.hasSuffix("/messages/m/modify") == true)
                let body = try JSONDecoder().decode([String: [String]].self, from: #require(request.httpBody))
                writes.withLock { $0.append(body) }
                return Data(#"{"id":"m"}"#.utf8)
            default: throw Problem("Unexpected Gmail request")
            }
        }
        let m = try makeModel(transport: transport)
        defer { m.stop() }
        m.db = Inbox()
        let box = try m.db.addMailbox(Mailbox(email: owner, cursor: "1"))
        let service = Service(token: "test", transport: transport)
        let remote = try await service.thread("t", account: owner)
        let item = try box.localItem(#require(remote))
        m.db.items = [item]
        m.open(item.id)
        m.togglePin(item)
        try await waitForMailSync(m)
        #expect(m.lookup(item.id)?.unread == false && m.lookup(item.id)?.pinned == true)
        let batch = try await m.collectMail(#require(m.db.mailboxes.first), using: service)
        m.integrate(batch)
        #expect(batch.arrivals.isEmpty && m.lookup(item.id)?.bucket == .closed)
        #expect(m.lookup(item.id)?.pinned == nil && m.overview.unread == 0)
        #expect(writes.withLock { $0 } == [["removeLabelIds": ["UNREAD"]], ["addLabelIds": ["Label_3"]]])
    }

    @Test func forwardedMailKeepsRepliesInternalAndRevealsHiddenMatches() throws {
        let item = try #require(Samples.mail(cover: nil).first { $0.id == "sample-forward" })
        let thread = Conversation(item: item, linked: [], team: Samples.members)
        let post = try #require(thread.posts.first)
        guard case .exchange(let messages) = TeamForward(post) else {
            Issue.record("Expected three quoted emails")
            return
        }
        #expect(messages.map(\.author) == ["Jo Wilson", "Maya Chen", "Jo Wilson"])
        #expect(thread.internalOnly && thread.defaultAudience == .team)
        #expect(thread.customers.isEmpty && thread.teamRecipients == ["maya@studio.example"])
        #expect(thread.visible(to: "jo@print.example").isEmpty)
        let phrase = try #require(SearchPhrase("letterpress"))
        #expect(!post.readableText.contains("letterpress"))
        #expect(TeamForward(post, search: phrase) == nil)
        for bubble in [true, false] {
            let displayed = MailTypography.readingCopy(
                post.readableText, of: post, mentions: [], bubble: bubble, search: phrase)
            #expect(String(displayed.characters) == post.messageText)
            let compact = MailTypography.readingCopy(
                post.readableText, of: post, mentions: [], bubble: bubble, search: SearchPhrase("desk"))
            #expect(String(compact.characters) == post.readableText)
        }
    }

    @Test func teamDraftIsNotSentWithTheCustomerReply() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let m = try makeModel(transport: offline)
        defer { m.stop() }
        _ = try m.db.addMailbox(Mailbox(email: owner, cursor: "1"))
        m.db.preferences.showSample = true
        m.open("sample-support")
        let current = try #require(m.item)
        let original = m.db.conversation(for: current)
        let target = try #require(original.latestReply)
        let recipients = try #require(original.recipients(for: target, senderOnly: true))
        m.edit(current.id) {
            $0.write("Discuss with Finance", for: .team)
            $0.write("Hi Anna", for: target, recipients: recipients)
        }
        let thread = m.db.conversation(for: try #require(m.item))
        let draft = try thread.draft(for: target)
        #expect(draft.to == "anna@pine.example" && draft.cc.isEmpty && draft.bcc.isEmpty)
        #expect(draft.text == "Hi Anna")
        try m.queueSend(draft, delay: .zero)
        let pending = try #require(m.pendingSend)
        #expect(pending.sample)
        await pending.job.value
        let updated = try #require(m.item)
        #expect(updated.posts.count == current.posts.count + 1)
        #expect(updated.posts.last?.text == "Hi Anna")
        #expect(updated.text(for: .team) == "Discuss with Finance")
        #expect(updated.text(for: target).isEmpty)
    }

    @Test func suggestionInputExcludesTeamNotesAndDrafts() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let m = try makeModel(transport: offline)
        defer { m.stop() }
        var item = try #require(m.lookup("sample-support"))
        item.write("Unsent text", for: .team)
        let thread = m.db.conversation(for: item)
        let input = try #require(DeviceReply(thread, inbox: m.db))
        let encoded = String(decoding: try JSONEncoder().encode(input), as: UTF8.self)
        #expect(input.messages.count == 2)
        #expect(encoded.contains("Pine Studio LLC"))
        #expect(!encoded.contains("Unsent text"))
        #expect(!encoded.contains("check the new PDF"))
        #expect(!encoded.contains("Maya is checking"))
        #expect(!encoded.contains("@studio.example"))
        #expect(input.examples.isEmpty)
        item.write("Already writing", for: try #require(thread.latestReply))
        #expect(DeviceReply(m.db.conversation(for: item), inbox: m.db) == nil)
    }

    @Test func oldRecipientSheetCannotOverwriteNewerEdits() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let m = try makeModel(transport: offline)
        defer { m.stop() }
        m.open("sample-support")
        let item = try #require(m.item)
        let conversation = m.db.conversation(for: item)
        let target = try #require(conversation.latestReply)
        let review = InlineReply(model: m, conversation: conversation, mode: target)
        let sender = try #require(conversation.recipients(for: target, senderOnly: true))
        m.edit(item.id) { $0.write("Revised", for: target, recipients: review.recipients) }
        #expect(throws: Problem.self) { try review.address(sender) }
        #expect(m.item?.text(for: target) == "Revised")
    }

    @Test func unconfirmedGmailDeliveryStaysLockedAfterRelaunch() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let transport = Transport { request in
            let url = try #require(request.url)
            #expect(url.host == "gmail.googleapis.com")
            if url.path.hasSuffix("/settings/sendAs") {
                return Data(
                    #"{"sendAs":[{"sendAsEmail":"support@studio.example","isPrimary":true,"displayName":"Support"}]}"#
                        .utf8)
            }
            #expect(url.path.hasSuffix("/messages/send"))
            #expect(request.httpMethod == "POST")
            throw URLError(.networkConnectionLost)
        }
        let m = try makeModel(transport: transport)
        _ = try m.db.addMailbox(Mailbox(email: owner, cursor: "1"))
        var message = MailDraft()
        message.from = owner
        message.to = "customer@example.org"
        message.newMessageBcc = "maya@studio.example"
        message.subject = "Proof"
        message.text = "Please review"
        try m.queueSend(message, delay: .zero)
        let pending = try #require(m.pendingSend)
        #expect(!pending.sample)
        await pending.job.value
        #expect(m.error?.contains("Delivery unconfirmed") == true)
        m.stop()

        let reopened = Model(folder: folder, contactPermission: nil, access: m.access)
        defer { reopened.stop() }
        let record = try #require(reopened.db.drafts.first)
        #expect(record.attempted != nil)
        #expect(record.bcc == ["maya@studio.example"])
        #expect(record.id == message.id)
        #expect(!reopened.db.canQueue(message))
        #expect(throws: Problem.self) { try reopened.queueSend(message) }
    }

    @Test func attachmentsAreSnapshotsAndHaveDeviceProtection() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let m = try makeModel(transport: offline)
        defer { m.stop() }
        let data = Data("original".utf8)
        let document = folder.appending(path: "proof.txt")
        try data.write(to: document)
        let source = AttachmentSource.local(document)
        let files = try await source.load(remaining: data.count, store: m.attachments)
        try Data("change".utf8).write(to: document)
        let file = try #require(files.first)
        #expect(file.data == data)
        let attachment = MailAttachment(account: "draft", message: file.id.uuidString, part: file.part)
        let copy = try await m.attachments.url(for: attachment)
        #expect(try Data(contentsOf: copy) == data)
        let properties = try FileManager.default.attributesOfItem(atPath: copy.path)
        #expect((properties[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #if !targetEnvironment(simulator)
            // Simulator files live on the host and have no iOS data protection class.
            for url in [copy, m.store.url] {
                #expect(try url.resourceValues(forKeys: [.fileProtectionKey]).fileProtection == .complete)
            }
        #endif
        await #expect(throws: Problem.self) {
            try await source.load(remaining: 1, store: m.attachments)
        }
    }
}
