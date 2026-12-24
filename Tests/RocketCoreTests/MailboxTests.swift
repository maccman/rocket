import Foundation
import Testing

@testable import RocketCore

private let mailboxUser = "alex@example.org"
private func temp() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@Test func saveAndSearchSQLite() throws {
    let dir = try temp()
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("inbox.sqlite")
    var state = Inbox()
    state.items = Samples.make()
    state.items[0].notes = [Post("Assistant", "UniquePrivatePhrase")]
    state.items[0].draft = "Draft"
    state.items[0].pinned = true
    state.rules = [Rule(.gmail, phrase: "invoice", bucket: .needs)]
    let store = Persistence(url: file)
    try store.save(state)
    let saved = try store.load()
    #expect(saved.items == state.items)
    #expect(saved.rules == state.rules)
    #expect(try store.search("uniquepri") == [state.items[0].id])
    var pending = MailDraft()
    pending.to = mailboxUser
    pending.text = "Work"
    pending.files = [MailFile(name: "test.txt", data: Data("Ready".utf8))]
    state.keep(pending)
    state.items.removeFirst()
    try store.save(state)
    #expect(try store.search("uniquepri").isEmpty)
    let reloaded = try Persistence(url: file).load()
    #expect(reloaded.drafts == [pending])
    #expect(reloaded.items == state.items)
    var invalid = state
    invalid.items.append(invalid.items[0])
    #expect(throws: Problem.self) { try store.save(invalid) }
    #expect(try store.load().items == state.items)
}

@Test func addressesAttachmentsAndFrozenMessage() throws {
    let directory = try Identity.validated([
        Identity(name: "Finance", handle: "@CFO", email: "finance@example.org", kind: .agent)
    ])
    #expect(throws: Problem.self) { try Identity.validated(directory + directory) }
    #expect(throws: Problem.self) { try Address.resolve("a@example.org\r\nBcc:b@example.org", people: []) }
    #expect(throws: Problem.self) { try Address.resolve("@unknown", people: directory) }
    var draft = MailDraft()
    draft.to = "@cfo, FINANCE@example.org"
    draft.cc = "finance@example.org, cmo@example.org"
    draft.subject = "Budget 📊"
    draft.text = "Please review."
    draft.files = [MailFile(name: "file résumé.txt", data: Data("hello!".utf8))]
    let ready = try draft.prepared(people: directory, account: mailboxUser)
    #expect(ready.to == "finance@example.org" && ready.cc == "cmo@example.org")
    let bytes = try #require(Data(urlEncoded: ready.raw()))
    let raw = String(decoding: bytes, as: UTF8.self)
    #expect(raw.contains("multipart/mixed"))
    #expect(raw.contains("filename*=UTF-8''file%20r%C3%A9sum%C3%A9.txt"))
    #expect(raw.contains("aGVsbG8h"))
    #expect(raw.contains("X-Rocket-Delivery: \(draft.id.uuidString)"))
    var injected = ready
    injected.subject = "Budget\nBcc: stranger@example.org"
    #expect(throws: Problem.self) { try injected.raw() }
}

@Test func senderNameOnlyChangesTheFromHeader() throws {
    var draft = MailDraft()
    draft.to = "team@example.org"
    draft.subject = "Plan"
    draft.text = "Please review."
    let ready = try draft.prepared(people: [], account: mailboxUser)
    func wire(_ name: String?) throws -> String {
        let data = try #require(Data(urlEncoded: ready.raw(senderName: name)))
        return String(decoding: data, as: UTF8.self)
    }
    let original = try wire(nil)
    #expect(original.hasPrefix("From: \(mailboxUser)\r\n"))
    for invalid in ["   ", mailboxUser.uppercased(), "Test\r\nBcc: hidden@example.org", "Bad\u{0}Name"] {
        #expect(try wire(invalid) == original)
    }
    let name = #"Díaz, "Ana""#
    let encoded = Data(name.utf8).base64EncodedString()
    let rest = original.dropFirst("From: \(mailboxUser)".count)
    #expect(try wire(name) == "From: =?UTF-8?B?\(encoded)?= <\(mailboxUser)>" + rest)
    #expect(try wire("  Sam Taylor  ") == "From: Sam Taylor <\(mailboxUser)>" + rest)
    #expect(ready.from == mailboxUser)
}

@Test func toNamesDecorateOnlyPreparedRecipientsAndPreserveHeaderBoundaries() throws {
    var draft = MailDraft()
    draft.to = "maya@example.org, ana@example.org, unknown@example.org"
    draft.cc = "cc@example.org"
    draft.subject = "Budget"
    draft.text = "Please review"
    let ready = try draft.prepared(people: [], account: mailboxUser)
    func wire(_ names: [String: String]) throws -> String {
        let data = try #require(Data(urlEncoded: ready.raw(toNames: names)))
        return String(decoding: data, as: UTF8.self)
    }
    let name = #"Díaz, "Ana""#
    let encoded = Data(name.utf8).base64EncodedString()
    let raw = try wire([
        "ana@example.org": name, "maya@example.org": "Maya Chen",
        "cc@example.org": "CC name", "hidden@example.org": "Hidden",
    ])
    let original = try wire([:])
    #expect(
        raw
            == original.replacingOccurrences(
                of: "To: maya@example.org,\r\n ana@example.org,",
                with: "To: Maya Chen <maya@example.org>,\r\n =?UTF-8?B?\(encoded)?= <ana@example.org>,"))
    for invalid in ["Bad\r\nBcc: Test", "Not\u{202e}safe", "fake@example.org", "=?UTF-8?B?VGVzdA==?="] {
        #expect(try wire(["maya@example.org": invalid]) == original)
    }
}

private func fixture(_ id: String, sent: Bool = false) -> String {
    let labels = sent ? "SENT" : "INBOX"
    let from = sent ? mailboxUser : "person@example.org"
    return """
        {"messages":[{"id":"m\(id)","labelIds":["\(labels)"],"internalDate":"1780000000000","payload":{
        "headers":[{"name":"From","value":"\(from)"},{"name":"Subject","value":"Budget"},
        {"name":"To","value":"Alex <alex@example.org>, CFO <cfo@example.org>"},
        {"name":"Cc","value":"cmo@example.org"},{"name":"Message-ID","value":"<\(id)@example.org>"}],
        "parts":[{"mimeType":"text/html","body":{"data":"\(Data("<div>Review &amp; sign</div><script>ignored</script>".utf8).base64URL)"}},
        {"filename":"numbers.csv","body":{"attachmentId":"asset1","size":3}}]}}]}
        """
}
private func service(_ handler: @Sendable @escaping (String, [String: String]) throws -> String) -> Service {
    Service(
        token: "fixture",
        transport: Transport { request in
            let url = try #require(request.url)
            if url.lastPathComponent == "labels" { return Data("{}".utf8) }
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            return try Data(
                handler(
                    url.lastPathComponent,
                    Dictionary(query.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $0 + "," + $1 })
                ).utf8)
        })
}

@Test func closingAndReloadingAnEmptyReplyKeepsOnlyRealDrafts() async throws {
    let dir = try temp()
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("inbox.sqlite")
    var db = Inbox()
    let box = try db.addMailbox(Mailbox(email: mailboxUser, cursor: "1"))
    let api = service { path, _ in fixture(path, sent: true) }
    let item = box.localItem(try #require(await api.thread("example", account: mailboxUser)))
    db.items = [item]
    let blank = try MailDraft(reply: item, from: mailboxUser, all: true)
    var edited = blank
    edited.text = "Follow-up"
    db.keep(edited)
    #expect(db.replyDraft(for: item) == edited)
    edited.text = " \n"
    db.keep(edited)
    #expect(db.drafts.isEmpty)

    var drafts = [MailDraft]()
    func preserve(_ edit: (inout MailDraft) -> Void) {
        var draft = blank
        draft.id = UUID()
        edit(&draft)
        drafts.insert(draft, at: 0)
        db.keep(draft)
    }
    preserve { $0.to = "someone@example.org" }
    preserve { $0.cc = "" }
    preserve { $0.subject = "Different subject" }
    preserve { $0.revision = "missing" }
    preserve { $0.text = "Written reply" }
    preserve { $0.files = [MailFile(name: "report.txt", data: Data("Report".utf8))] }
    preserve { $0.record.asks = [Ask(owner: "cfo@example.org", title: "Review")] }
    preserve { $0.attempted = .now }
    preserve { $0.accepted = "sent" }
    preserve { $0.from = "second@example.org" }
    var newMessage = MailDraft()
    newMessage.to = "recipient@example.org"
    db.keep(newMessage)
    #expect(db.drafts == [newMessage] + drafts)
    // Simulate an untouched reply persisted by the previous app version.
    db.outbox?.insert(blank, at: 0)
    try Persistence(url: file).save(db)
    let restored = try Persistence(url: file).load()
    #expect(restored.drafts == [newMessage] + drafts && restored.items == [item])

    let incoming = service { path, _ in fixture(path) }
    var updated = try #require(await incoming.thread("reply", account: mailboxUser))
    updated.posts.insert(contentsOf: item.posts, at: 0)
    updated.destination = .gmail(
        thread: "example", to: "person@example.org", messageID: "<reply@example.org>", subject: "Re: Budget")
    #expect(blank.isBlankReply(to: updated))
    var addressed = blank
    addressed.to = "person@example.org"
    #expect(!addressed.isBlankReply(to: updated))
}

@Test func earlierMailPaginatesBothFoldersAndPreservesReplyDetails() async throws {
    let api = service { path, query in
        switch path {
        case "profile": return #"{"emailAddress":"alex@example.org","historyId":"550"}"#
        case "threads":
            if query["labelIds"] == "SENT" { return #"{"threads":[{"id":"out"}]}"# }
            if query["pageToken"] == "page2" { return #"{"threads":[{"id":"second"}]}"# }
            return #"{"threads":[{"id":"first"}],"nextPageToken":"page2"}"#
        case "out": return fixture(path, sent: true)
        case "first", "second", "old": return fixture(path)
        default: throw Problem("Unexpected path")
        }
    }
    let batch = try await api.syncMail(
        previous: Mailbox(email: mailboxUser, cursor: "123"), known: ["old"], older: true)
    #expect(batch.items.count == 3 && batch.items.allSatisfy { $0.historyOnly == true })
    #expect(batch.initial && batch.arrivals.isEmpty)
    #expect(batch.mailbox.cursor == "123")
    let item = try #require(batch.items.first { $0.id == batch.mailbox.threadID("out") })
    #expect(item.posts.last?.mine == true)
    let incoming = try #require(batch.items.first { $0.id == batch.mailbox.threadID("first") })
    #expect(incoming.preview == "Review & sign")
    #expect(incoming.posts.last?.mail?.attachments.first?.name == "numbers.csv")
    let reply = try MailDraft(reply: incoming, from: mailboxUser, all: true)
    #expect(reply.to == "person@example.org" && reply.cc == "cfo@example.org, cmo@example.org")
    #expect(reply.parent == "<first@example.org>")
}

@Test func expiredGmailHistoryRechecksRecentInboxAndStarsWithoutDeliveries() async throws {
    let api = service { path, query in
        switch path {
        case "threads" where query["labelIds"] == "INBOX,STARRED": return #"{"threads":[{"id":"missed-star"}]}"#
        case "threads" where query["labelIds"] == "INBOX":
            #expect(query["q"]?.hasPrefix("after:") == true)
            return #"{"threads":[{"id":"recent"}]}"#
        case "recent": return fixture(path)
        case "missed-star": return starredThread(path)
        case "profile": return #"{"emailAddress":"alex@example.org","historyId":"550"}"#
        case "history":
            if query["startHistoryId"] == "stale" { throw MailError.missing }
            #expect(query["startHistoryId"] == "550")
            return
                #"{"historyId":"551","history":[{"messagesAdded":[{"message":{"threadId":"new","id":"mnew","labelIds":["INBOX"]}}]}]}"#
        case "new": return fixture(path)
        case "threads" where query["q"]?.hasPrefix("{in:inbox in:sent}") == true: return "{}"
        default: throw Problem("Unexpected download on recovery")
        }
    }
    var stale = Mailbox(email: mailboxUser, cursor: "stale")
    stale.starredInboxListed = true
    let reset = try await api.syncMail(previous: stale, known: ["old"])
    #expect(reset.historyExpired && reset.arrivals.isEmpty && reset.mailbox.cursor == "550")
    #expect(Set(reset.items.map(\.id)) == [stale.threadID("missed-star"), stale.threadID("recent")])
    #expect(reset.items.allSatisfy { $0.initialGmailImport == true })
    #expect(reset.mailbox.loadingRecent && reset.mailbox.earlierWindow.end == reset.mailbox.syncedAt)
    let next = try await api.syncMail(previous: reset.mailbox, known: ["old"])
    #expect(!next.historyExpired && next.arrivals == [stale.threadID("new")] && next.recentError == nil)
}

@Test(arguments: [true, false])
func gmailRecoveryVerifiesMissingRowsAndSkipsUnchangedThreads(expired: Bool) async throws {
    let api = service { path, query in
        switch path {
        case "profile": return #"{"emailAddress":"alex@example.org","historyId":"250"}"#
        case "history":
            if expired { throw MailError.missing }
            return #"{"historyId":"250"}"#
        case "threads" where query["labelIds"] == "INBOX,STARRED": return "{}"
        case "threads" where query["labelIds"] == "INBOX":
            #expect(query["q"]?.hasPrefix("after:") == true)
            if query["pageToken"] == "second" {
                return #"{"threads":[{"id":"uncached","historyId":"1"},{"id":"read","historyId":"205"}]}"#
            }
            return #"{"threads":[{"id":"unchanged","historyId":"9"}],"nextPageToken":"second"}"#
        case "archived": return fixture(path).replacingOccurrences(of: #""INBOX""#, with: #""UNREAD""#)
        case "deleted": throw MailError.missing
        case "read", "stillHere", "uncached": return fixture(path)
        default: throw Problem("Unexpected download: \(path)")
        }
    }
    var box = Mailbox(email: mailboxUser, cursor: "100")
    box.starredInboxListed = true
    box.rocketLabels = expired ? GmailLabels() : nil
    box.recentHistory = .init(window: box.earlierWindow, ids: [], nextBatch: .now)
    var db = Inbox()
    db.mailboxes = [box]
    let now = String(Int(Date.now.timeIntervalSince1970 - 120) * 1000)
    for id in ["archived", "read", "stillHere", "deleted", "unchanged", "old"] {
        let message: [String: Any] = [
            "id": "m" + id, "labelIds": ["INBOX", "UNREAD"], "internalDate": id == "old" ? "1" : now,
        ]
        db.merge([try #require(Service.parseThread(JSON(["messages": [message]]), id: id, account: mailboxUser))])
    }
    let recovered = try await api.syncMail(previous: box, in: db)
    #expect(recovered.historyExpired == expired && recovered.arrivals.isEmpty)
    #expect(recovered.unavailable == [box.threadID("deleted")])
    #expect(Set(recovered.items.map(\.revision)) == ["marchived", "mread", "mstillHere", "muncached"])
    db.updateMailbox(recovered.mailbox)
    db.merge(recovered.items)
    #expect(db.items[0].bucket == .closed && !db.items[1].unread)
    #expect(db.items[2].inInbox && db.items[4].unread)
    #expect(db.items.last?.initialGmailImport == true)
    #expect(try await api.pollMail(recovered.mailbox, in: db) == nil)
}

@Test func legacyConnectionWithoutCursorCanRequestMailUpToItsFirstSuccessfulPage() async throws {
    let verified = Mailbox(email: mailboxUser, cursor: "", syncedAt: .now.addingTimeInterval(-86400))
    let api = service { path, _ in
        switch path {
        case "profile": return #"{"emailAddress":"alex@example.org","historyId":"42"}"#
        case "threads": return "{}"
        default: throw Problem("Unexpected path")
        }
    }
    let first = try await api.syncMail(previous: verified, known: [])
    #expect(first.mailbox.cursor == "42" && !first.mailbox.preparing)
    #expect(first.mailbox.earlierWindow.end == first.mailbox.syncedAt)
    #expect(first.mailbox.earliest > verified.syncedAt)
}

@Test func explicitRecoveryRefreshesCachedRepliesOnlyAcrossTheGap() async throws {
    let stale = Mailbox(email: mailboxUser, cursor: "old", syncedAt: .now.addingTimeInterval(-31 * 86400))
    let api = service { path, query in
        switch path {
        case "threads" where query["labelIds"] == "INBOX,STARRED": return "{}"
        case "profile": return #"{"emailAddress":"alex@example.org","historyId":"42"}"#
        case "history":
            if query["startHistoryId"] == "old" { throw MailError.missing }
            return #"{"historyId":"43"}"#
        case "threads" where query["q"]?.hasPrefix("{in:inbox in:sent}") == true: return "{}"
        case "threads": return #"{"threads":[{"id":"cached"},{"id":"older"}]}"#
        case "cached", "older": return fixture(path)
        default: throw Problem("Unexpected path")
        }
    }
    let reset = try await api.syncMail(previous: stale, known: ["cached"])
    let live = try await api.syncMail(previous: reset.mailbox, known: ["cached"])
    #expect(live.items.isEmpty && live.mailbox.recoveryStart == stale.syncedAt)
    let restored = try JSONDecoder().decode(Mailbox.self, from: JSONEncoder().encode(live.mailbox))
    let first = try await api.syncMail(previous: restored, known: ["cached"], older: true)
    #expect(first.mailbox.recoveryStart == stale.syncedAt && first.arrivals.isEmpty)
    #expect(first.items.filter(\.inInbox).map(\.id) == [stale.threadID("cached")])
    #expect(first.items.filter { $0.historyOnly == true }.map(\.id) == [stale.threadID("older")])
    let second = try await api.syncMail(previous: first.mailbox, known: ["cached", "older"], older: true)
    #expect(second.mailbox.recoveryStart == nil && second.items.count == 2)
    let past = try await api.syncMail(previous: second.mailbox, known: ["cached", "older"], older: true)
    #expect(past.items.isEmpty && past.mailbox.cursor == "43")
}

@Test func splitGmailEventsFetchRestoredMailWithoutConfirmingADelivery() async throws {
    let api = service { path, query in
        switch path {
        case "threads" where query["labelIds"] == "INBOX,STARRED": return "{}"
        case "profile": return #"{"emailAddress":"alex@example.org","historyId":"7"}"#
        case "history":
            if query["pageToken"] == "second" {
                return """
                    {"historyId":"8","history":[{"labelsAdded":[
                        {"message":{"threadId":"new","id":"mnew"},"labelIds":["INBOX"]},
                        {"message":{"threadId":"out","id":"mout"},"labelIds":["SENT"]},
                        {"message":{"threadId":"other","id":"old"},"labelIds":["INBOX"]}]}]}
                    """
            }
            return """
                {"historyId":"7","nextPageToken":"second","history":[{"messagesAdded":[
                    {"message":{"threadId":"new","id":"mnew","labelIds":["UNREAD"]}},
                    {"message":{"threadId":"out","id":"mout","labelIds":["IMPORTANT"]}},
                    {"message":{"threadId":"other","id":"different","labelIds":["UNREAD"]}}]}]}
                """
        case "new", "out", "other": return fixture(path, sent: path == "out")
        default: throw Problem("Unexpected historical fetch")
        }
    }
    let box = Mailbox(email: mailboxUser, cursor: "6")
    let batch = try await api.syncMail(previous: box, known: [])
    #expect(Set(batch.items.map(\.id)) == [box.threadID("new"), box.threadID("out"), box.threadID("other")])
    #expect(batch.items.first { $0.id == box.threadID("other") }?.initialGmailImport == true)
    #expect(batch.arrivals.isEmpty && batch.mailbox.cursor == "8")
}

@Test func upgradeKeepsQueuedUpdatesForCachedThreadsInTheirOwnMailbox() throws {
    let dir = try temp()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = Persistence(url: dir.appendingPathComponent("inbox.sqlite"))
    var inbox = Inbox()
    var home = Mailbox(email: mailboxUser, cursor: "5")
    var work = Mailbox(email: "work@example.org", cursor: "6")
    home.pending = .init(ids: ["cached", "unknown"], initial: true, processed: 16, nextBatch: .now)
    work.pending = home.pending
    inbox.mailboxes = [home, work]
    let cached = try #require(
        Service.parseThread(try JSON(data: Data(fixture("cached").utf8)), id: "cached", account: mailboxUser))
    inbox.merge([cached])
    try store.save(inbox)
    let restored = try store.load()
    #expect(restored.mailboxes[0].pending?.ids == ["cached"])
    #expect(!restored.mailboxes[1].importing && restored.items == inbox.items)
}

@Test func incrementalCursorSkipsDuplicatesAndRefusesAccountSwitch() async throws {
    let api = service { path, query in
        switch path {
        case "threads" where query["labelIds"] == "INBOX,STARRED": return "{}"
        case "profile": return #"{"emailAddress":"alex@example.org","historyId":"550"}"#
        case "history":
            #expect(query["startHistoryId"] == "88")
            if query["pageToken"] == "B" {
                return
                    #"{"historyId":"99","history":[{"labelsAdded":[{"message":{"threadId":"t"},"labelIds":["INBOX"]}]}]}"#
            }
            return
                #"{"historyId":"95","history":[{"messagesAdded":[{"message":{"threadId":"t","labelIds":["INBOX"]}}]}],"nextPageToken":"B"}"#
        case "t": return fixture("t")
        default: throw Problem("Unexpected path")
        }
    }
    let batch = try await api.syncMail(previous: Mailbox(email: mailboxUser, cursor: "88"), known: [])
    #expect(batch.items.count == 1 && batch.mailbox.cursor == "99")
    await #expect(throws: Problem.self) {
        try await api.syncMail(previous: Mailbox(email: "other@example.org", cursor: "88"), known: [])
    }
}

@Test func deliveryCheckOnlyMatchesASentCopy() async throws {
    var draft = MailDraft()
    draft.to = "recipient@example.org"
    draft.subject = "Budget"
    draft.text = "Review when ready"
    let mail = try draft.prepared(people: [], account: mailboxUser)
    let api = service { path, query in
        switch path {
        case "messages":
            #expect(query["q"] == "in:sent rfc822msgid:\(mail.messageID)")
            return #"{"messages":[{"threadId":"received"},{"threadId":"out"}]}"#
        case "received", "out":
            return fixture(path, sent: path == "out").replacingOccurrences(
                of: "<\(path)@example.org>", with: mail.messageID)
        default: throw Problem("Check Sent must never attempt a delivery.")
        }
    }
    let found = try await api.lookup(mail)
    #expect(found?.id == "gmail:out")
    #expect(found?.posts.first?.mine == true)
}

private actor DelayedSent {
    private(set) var attempts = 0
    private var searches = 0
    func fetch(_ request: URLRequest, draft: MailDraft) throws -> Data {
        switch request.url?.lastPathComponent {
        case "send":
            attempts += 1
            let body = try JSONDecoder().decode([String: String].self, from: #require(request.httpBody))
            let encoded = try #require(body["raw"])
            let raw = String(decoding: try #require(Data(urlEncoded: encoded)), as: UTF8.self)
            #expect(raw.contains("Message-ID: " + draft.messageID))
            // The simulated service accepted the message but the connection dropped.
            throw URLError(.networkConnectionLost)
        case "messages":
            searches += 1
            let response = searches == 1 ? "{}" : #"{"messages":[{"threadId":"out"}]}"#
            return Data(response.utf8)
        case "out":
            return Data(
                fixture("out", sent: true).replacingOccurrences(of: "<out@example.org>", with: draft.messageID).utf8)
        default: throw Problem("Unexpected request.")
        }
    }
}

@Test func lostDeliveryResponseAndLateSentIndexDoNotCauseAnotherSend() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("inbox.sqlite")
    var value = MailDraft()
    value.to = "contact@example.org"
    value.subject = "Budget"
    value.text = "Please review."
    value.attempted = Date()
    let draft = try value.prepared(people: [], account: mailboxUser)
    var db = Inbox()
    db.keep(draft)
    try InboxWriter(url: file).save(db)
    let delayed = DelayedSent()
    let api = Service(
        token: "fixture", transport: Transport { request in try await delayed.fetch(request, draft: draft) })
    await #expect(throws: URLError.self) { try await api.deliver(draft, senderName: nil) }
    let restarted = InboxWriter(url: file)
    var stored = try #require(restarted.load().drafts.first)
    #expect(stored.attempted != nil)
    #expect(try await api.lookup(stored) == nil)
    stored.missingFromSentAt = .now
    db.keep(stored)
    try restarted.save(db)
    let found = try await api.lookup(stored)
    #expect(found?.id == "gmail:out" && stored.attempted != nil)
    #expect(await delayed.attempts == 1)
}

@Test func incrementalSavesKeepMetadataSearchAndRemovalsInSync() throws {
    let dir = try temp()
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("inbox.sqlite")
    var inbox = Inbox()
    inbox.items = Array(Samples.make().prefix(3))
    inbox.items[0].draft = "persistedtoken"
    inbox.items[1].draft = "outdatedtoken"
    inbox.items[2].draft = "removedtoken"
    try Persistence(url: file).save(inbox)

    // A new writer has to establish its baseline even if save precedes load.
    let writer = Persistence(url: file)
    inbox.items[0].unread.toggle()
    inbox.items[0].pinned = true
    inbox.items[1].draft = "replacementtoken"
    inbox.items[2].id = "new-id"
    inbox.items[2].draft = "insertedtoken"
    try writer.save(inbox)
    #expect(try writer.search("persistedtoken") == [inbox.items[0].id])
    #expect(try writer.search("replacementtoken") == [inbox.items[1].id])
    #expect(try writer.search("insertedtoken") == ["new-id"])
    #expect(try writer.search("removedtoken").isEmpty)
    #expect(try writer.search("outdatedtoken").isEmpty)
    #expect(try Persistence(url: file).load().items == inbox.items)
    inbox.items = []
    try writer.save(inbox)
    #expect(try writer.search("persistedtoken").isEmpty)
    #expect(try writer.load().items.isEmpty)
}

@Test func failedEncodingRollsBackTheBatchAndItsBaseline() throws {
    let dir = try temp()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = Persistence(url: dir.appendingPathComponent("inbox.sqlite"))
    var inbox = Inbox()
    inbox.items = Array(Samples.make().prefix(3))
    try store.save(inbox)
    var changed = inbox
    changed.items.removeLast()
    changed.items[0].draft = "rollbacktoken"
    changed.items[1].wake = Date(timeIntervalSince1970: .infinity)
    #expect(throws: EncodingError.self) { try store.save(changed) }
    #expect(try Persistence(url: store.url).load().items == inbox.items)
    #expect(try store.search("rollbacktoken").isEmpty)
    changed.items[1].wake = nil
    try store.save(changed)
    #expect(try store.search("rollbacktoken") == [changed.items[0].id])
    #expect(try store.load().items == changed.items)
}

@Test func gmailProfileValidationIsIndependentOfTheFirstImport() async throws {
    let api = service { path, _ in
        if path == "profile" { return #"{"emailAddress":"alex@example.org","historyId":"500"}"# }
        throw SyncFailure.throttle(60)
    }
    let verified = try await api.verifiedMailbox(previous: nil)
    #expect(verified.email == mailboxUser && verified.cursor == "500" && verified.preparing)
    await #expect(throws: SyncFailure.self) { try await api.syncMail(previous: verified, known: []) }
    var previous = Mailbox(email: mailboxUser, cursor: "42")
    previous.pending = .init(ids: ["to-download"], initial: true, older: true, processed: 1, nextBatch: .now)
    let reconnected = try await api.verifiedMailbox(previous: previous)
    #expect(reconnected == previous)
    await #expect(throws: Problem.self) {
        try await api.verifiedMailbox(previous: Mailbox(email: "someone@example.org", cursor: "42"))
    }
}

@Test func largeGmailImportsResumeFromDiskAndPrioritizeNewMail() async throws {
    let count = Service.mailBatchSize + 2
    let ids = (0..<count).map { #"{"id":"t\#($0)"}"# }.joined(separator: ",")
    let api = service { path, query in
        switch path {
        case "threads" where query["labelIds"] == "INBOX,STARRED": return "{}"
        case "profile": return #"{"emailAddress":"alex@example.org","historyId":"500"}"#
        case "threads":
            if query["labelIds"] == "SENT" { return #"{"threads":[{"id":"t0"}]}"# }
            return #"{"threads":[\#(ids)]}"#
        case "history":
            #expect(query["startHistoryId"] == "500")
            return
                #"{"historyId":"501","history":[{"messagesAdded":[{"message":{"id":"marrival","threadId":"arrival","labelIds":["INBOX"]}}]}]}"#
        default: return fixture(path)
        }
    }
    let previous = Mailbox(email: mailboxUser, cursor: "500")
    let first = try await api.syncMail(previous: previous, known: [], older: true)
    #expect(first.initial && first.items.count == Service.mailBatchSize)
    #expect(first.arrivals.isEmpty)
    #expect(first.mailbox.remaining == 2 && first.mailbox.cursor == "500")
    let dir = try temp()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = Persistence(url: dir.appendingPathComponent("inbox.sqlite"))
    var inbox = Inbox()
    inbox.items = first.items
    inbox.mailboxes = [first.mailbox]
    try store.save(inbox)
    let paused = try #require(try store.load().mailboxes.first)
    let slow = service { path, _ in
        switch path {
        case "profile": return #"{"emailAddress":"alex@example.org","historyId":"502"}"#
        case "history": return #"{"historyId":"502"}"#
        default: throw SyncFailure.throttle(60)
        }
    }
    await #expect(throws: SyncFailure.self) { try await slow.syncMail(previous: paused, known: []) }
    let checkpoint = try #require(try store.load().mailboxes.first)
    #expect(checkpoint == first.mailbox)
    let last = try await api.syncMail(previous: checkpoint, known: [])
    #expect(last.initial && last.mailbox.remaining == 0)
    #expect(last.mailbox.cursor == "501")
    #expect(last.arrivals == [last.mailbox.threadID("arrival")])
    #expect(last.items.count == 3 && last.items.contains { $0.id == last.mailbox.threadID("arrival") })
    #expect(Set((first.items + last.items).map(\.id)).count == count + 1)
}

@Test func historicalLabelChangesAndOlderRevisionsDoNotEnterTriage() async throws {
    var mailbox = Mailbox(email: mailboxUser, cursor: "9")
    mailbox.pending = .init(
        ids: ["older", "labeled", "new"], initial: true, arrivals: ["new": ["mnew"]], processed: 1, nextBatch: .now)
    let stored = try JSONDecoder().decode(Mailbox.self, from: JSONEncoder().encode(mailbox))
    let api = service { path, _ in
        switch path {
        case "profile": return #"{"emailAddress":"alex@example.org","historyId":"10"}"#
        case "history":
            return """
                {"historyId":"10","history":[{
                  "messagesAdded":[{"message":{"threadId":"older","id":"different","labelIds":["INBOX"]}}],
                  "labelsAdded":[{"message":{"threadId":"labeled","id":"mlabeled"},"labelIds":["INBOX"]}]
                }]}
                """
        default: return fixture(path)
        }
    }
    let batch = try await api.syncMail(previous: stored, known: [])
    #expect(!batch.initial && Set(batch.items.map(\.id)) == Set(["older", "labeled", "new"].map(mailbox.threadID)))
    #expect(batch.items.first { $0.id == mailbox.threadID("labeled") }?.initialGmailImport == true)
    #expect(batch.arrivals == [batch.mailbox.threadID("new")])
}

@Test func incrementalHistoryConfirmsOnlyDeliveredRevisionsAcrossPagesAndCheckpoints() async throws {
    let added = (0...Service.mailBatchSize).map { index in
        #"{"message":{"threadId":"t\#(index)","id":"mt\#(index)","labelIds":["INBOX"]}}"#
    }.joined(separator: ",")
    let api = service { path, query in
        switch path {
        case "profile": return #"{"emailAddress":"alex@example.org","historyId":"12"}"#
        case "history":
            if query["startHistoryId"] == "11" { return #"{"historyId":"12"}"# }
            if query["pageToken"] == "second" {
                return #"{"historyId":"11","history":[{"messagesAdded":[\#(added)]}]}"#
            }
            return """
                {"historyId":"10","nextPageToken":"second","history":[{
                  "labelsAdded":[{"message":{"threadId":"added","id":"madded"},"labelIds":["INBOX"]}],
                  "labelsRemoved":[{"message":{"threadId":"removed","id":"mremoved"},"labelIds":["STARRED"]}],
                  "messagesAdded":[{"message":{"threadId":"changed","id":"previous","labelIds":["INBOX"]}}]
                }]}
                """
        default: return fixture(path)
        }
    }
    let box = Mailbox(email: mailboxUser, cursor: "9")
    let first = try await api.syncMail(previous: box, known: ["removed", "added"])
    #expect(!first.initial && first.mailbox.remaining > 0)
    let checkpoint = try JSONDecoder().decode(Mailbox.self, from: JSONEncoder().encode(first.mailbox))
    let rest = try await api.syncMail(previous: checkpoint, known: [])
    let all = first.items + rest.items
    #expect(all.count == Service.mailBatchSize + 4)
    #expect(all.contains { $0.id == box.threadID("removed") })
    #expect(first.arrivals.isDisjoint(with: rest.arrivals))
    #expect(first.arrivals.union(rest.arrivals) == Set((0...Service.mailBatchSize).map { box.threadID("t\($0)") }))
}

@Test func historyConfirmationAfterListingIsOncePerMailboxAndRevision() throws {
    let boxes = [Mailbox(email: mailboxUser, cursor: "10"), Mailbox(email: "work@example.org", cursor: "10")]
    var db = Inbox()
    db.mailboxes = boxes
    db.preferences.selectTriage(.api)
    db.preferences.triageSources = [.gmail]
    let items = try boxes.map { box in
        try box.localItem(
            #require(Service.parseThread(JSON(data: Data(fixture("same").utf8)), id: "same", account: box.email)))
    }
    db.merge(items)
    for item in items {
        db = try JSONDecoder().decode(Inbox.self, from: JSONEncoder().encode(db))
        #expect(db.merge([item], arrivals: [item.id]) == [item.id])
        #expect(db.items.filter { $0.id == item.id }.compactMap(db.candidate).count == 1)
        db = try JSONDecoder().decode(Inbox.self, from: JSONEncoder().encode(db))
        #expect(db.merge([item], arrivals: [item.id]).isEmpty)
    }
    var next = items[0]
    next.revision = "next"
    next.posts[0].id = "next"
    #expect(db.merge([next]) == [next.id])
    #expect(db.merge([next], arrivals: [next.id]) == [next.id])
}

@Test func connectionLoadsOnlyTheNewestInboxPageAndReplaysFromSignIn() async throws {
    let verified = try await service { path, _ in
        #expect(path == "profile")
        return #"{"emailAddress":"alex@example.org","historyId":"500"}"#
    }.verifiedMailbox(previous: nil)
    let signedIn = try JSONDecoder().decode(Mailbox.self, from: JSONEncoder().encode(verified))
    let ids = (1...21).map { #"{"id":"t\#($0)"}"# }.joined(separator: ",")
    let api = service { path, query in
        switch path {
        case "threads" where query["labelIds"] == "INBOX,STARRED": return "{}"
        case "profile": return #"{"emailAddress":"alex@example.org","historyId":"501"}"#
        case "threads":
            #expect(query == ["labelIds": "INBOX", "maxResults": "20"])
            return #"{"threads":[\#(ids)],"nextPageToken":"unused"}"#
        default: return fixture(path)
        }
    }
    let first = try await api.syncMail(previous: signedIn, known: [])
    #expect(first.initial && first.arrivals.isEmpty)
    #expect(Set(first.items.map(\.id)) == Set((1...20).map { signedIn.threadID("t\($0)") }))
    #expect(first.mailbox.loadingRecent && first.mailbox.nextBatch != nil && first.mailbox.cursor == "500")
    #expect(first.mailbox.earlierWindow.end == signedIn.syncedAt)
    let checkpoint = try JSONDecoder().decode(Mailbox.self, from: JSONEncoder().encode(first.mailbox))
    let live = service { path, query in
        switch path {
        case "profile": return #"{"emailAddress":"alex@example.org","historyId":"502"}"#
        case "history":
            #expect(query["startHistoryId"] == "500")
            return """
                {"historyId":"502","history":[{
                    "messagesAdded":[{"message":{"threadId":"now","id":"mnow","labelIds":["INBOX"]}},
                        {"message":{"threadId":"sent","id":"msent","labelIds":["SENT"]}}],
                    "labelsAdded":[{"message":{"threadId":"unseen"},"labelIds":["INBOX"]},
                        {"message":{"threadId":"unknown"},"labelIds":[]}]
                }]}
                """
        case "now", "sent": return fixture(path, sent: path == "sent")
        case "threads" where query["q"]?.hasPrefix("{in:inbox in:sent}") == true: return "{}"
        default: throw Problem("Unexpected historical download")
        }
    }
    let rest = try await live.syncMail(previous: checkpoint, known: ["t1"])
    #expect(Set(rest.items.map(\.id)) == [signedIn.threadID("now"), signedIn.threadID("sent")])
    #expect(!rest.initial && rest.arrivals == [signedIn.threadID("now"), signedIn.threadID("sent")])
    #expect(!rest.mailbox.importing && rest.mailbox.cursor == "502")
    #expect(rest.mailbox.id == signedIn.id)
    #expect(rest.mailbox.earliest == first.mailbox.earlierWindow.start)
}

private func starredThread(_ id: String) -> String {
    // Old star, different Inbox message, and a sent reply at the end.
    """
    {"messages":[{"id":"s\(id)","labelIds":["STARRED"],"internalDate":"1000"},
      {"id":"m\(id)","labelIds":["INBOX"],"internalDate":"2000"},
      {"id":"r\(id)","labelIds":["SENT"],"internalDate":"3000"}]}
    """
}

@Test func gmailStarsPaginateIndependentlyAndResumeBehindLiveMail() async throws {
    let recent = (1...20).map { #"{"id":"t\#($0)"}"# }.joined(separator: ",")
    let stars = (1...9).map { #"{"id":"old\#($0)"}"# }.joined(separator: ",")
    let api = service { path, query in
        switch path {
        case "profile": return #"{"emailAddress":"alex@example.org","historyId":"21"}"#
        case "threads" where query["labelIds"] == "INBOX":
            #expect(query["pageToken"] == nil && query["maxResults"] == "20")
            return #"{"threads":[\#(recent)],"nextPageToken":"unused"}"#
        case "threads":
            #expect(query["labelIds"] == "INBOX,STARRED" && query["q"] == nil)
            if query["pageToken"] == "more" {
                return #"{"threads":[{"id":"old9"},{"id":"removed"},{"id":"archived"}]}"#
            }
            return #"{"threads":[{"id":"t1"},\#(stars)],"nextPageToken":"more"}"#
        default: return path == "t1" || path.hasPrefix("old") ? starredThread(path) : fixture(path)
        }
    }
    let first = try await api.syncMail(previous: nil, known: [])
    #expect(first.initial && first.arrivals.isEmpty)
    #expect(first.items.count == 28 && first.mailbox.remaining == 3)
    let dir = try temp()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = Persistence(url: dir.appendingPathComponent("inbox.sqlite"))
    var db = Inbox()
    db.mailboxes = [first.mailbox]
    db.merge(first.items, initial: first.initial)
    try store.save(db)
    db = try store.load()
    let box = try #require(db.mailboxes.first)
    #expect(db.items.filter { $0.isPriority(at: .now) }.count == 9)
    let live = service { path, query in
        switch path {
        case "profile": return #"{"emailAddress":"alex@example.org","historyId":"22"}"#
        case "history":
            #expect(query["startHistoryId"] == "21")
            return """
                {"historyId":"22","history":[{"messagesAdded":[
                  {"message":{"threadId":"live","id":"mlive","labelIds":["INBOX"]}}]}]}
                """
        case "threads" where query["q"]?.hasPrefix("{in:inbox in:sent}") == true: return "{}"
        case "live", "removed": return fixture(path)
        case "archived": return #"{"messages":[{"id":"a","labelIds":["STARRED"]}]}"#
        case "old9": return starredThread(path)
        default: throw Problem("Unexpected second listing or duplicate download")
        }
    }
    let rest = try await live.syncMail(previous: box, known: db.gmailThreadIDs(for: box))
    #expect(!rest.mailbox.importing && rest.arrivals == [box.threadID("live")])
    #expect(Set(rest.items.map(\.id)) == [box.threadID("live"), box.threadID("old9")])
    db.merge(rest.items, arrivals: rest.arrivals, initial: rest.initial)
    #expect(db.items.count == 30 && db.items.filter { $0.isPriority(at: .now) }.count == 10)
    #expect(db.items.first { $0.id == box.threadID("old9") }?.initialGmailImport == true)
}

@Test func upgradingExistingGmailFetchesStarsOnceAndKeepsLocalMoves() async throws {
    let old = Mailbox(email: mailboxUser, cursor: "1")
    var db = Inbox()
    db.mailboxes = [old]
    for id in ["cached", "closed", "snoozed"] {
        var item = try #require(Service.parseThread(JSON(data: Data(fixture(id).utf8)), id: id, account: mailboxUser))
        item.historyOnly = id == "cached"
        db.merge([item])
    }
    db.items[1].move(to: .closed)
    db.items[2].move(to: .later, until: .distantFuture)
    let known = db.gmailThreadIDs(for: old)
    let failed = service { path, _ in
        if path == "profile" { return #"{"emailAddress":"alex@example.org","historyId":"2"}"# }
        if path == "history" { return #"{"historyId":"2"}"# }
        throw SyncFailure.throttle(60)
    }
    await #expect(throws: SyncFailure.self) { try await failed.syncMail(previous: old, known: known) }
    let api = service { path, query in
        switch path {
        case "profile": return #"{"emailAddress":"alex@example.org","historyId":"2"}"#
        case "history":
            #expect(query["startHistoryId"] == "1")
            return #"{"historyId":"2"}"#
        case "threads":
            #expect(query["labelIds"] == "INBOX,STARRED" && query["q"] == nil)
            return #"{"threads":[{"id":"cached"},{"id":"closed"},{"id":"snoozed"},{"id":"outside"}]}"#
        default: return fixture(path).replacingOccurrences(of: #""INBOX""#, with: #""INBOX","STARRED""#)
        }
    }
    let batch = try await api.syncMail(previous: old, known: known)
    #expect(batch.arrivals.isEmpty && batch.mailbox.earliest == old.earliest)
    db.merge(batch.items, arrivals: batch.arrivals, initial: batch.initial)
    #expect(db.items.count == 4)
    #expect(
        Set(db.items.filter { $0.isPriority(at: .now) }.map(\.id)) == [old.threadID("cached"), old.threadID("outside")])
    #expect(db.items[1].bucket == .closed && db.items[2].bucket == .later)
    let restored = try JSONDecoder().decode(Mailbox.self, from: JSONEncoder().encode(batch.mailbox))
    let idle = service { path, query in
        if path == "threads", query["q"]?.hasPrefix("{in:inbox in:sent}") == true {
            return #"{"threads":[{"id":"cached"},{"id":"closed"},{"id":"snoozed"},{"id":"outside"}]}"#
        }
        if path == "profile" { return #"{"emailAddress":"alex@example.org","historyId":"3"}"# }
        if path == "history" { return #"{"historyId":"3"}"# }
        throw Problem("Unexpected second backfill")
    }
    let next = try await idle.syncMail(previous: restored, known: db.gmailThreadIDs(for: restored))
    #expect(next.items.isEmpty && next.mailbox.cursor == "3" && !next.mailbox.importing)
}

@Test func starringAnOlderInboxThreadImportsItWithoutConfirmingDelivery() async throws {
    var box = Mailbox(email: mailboxUser, cursor: "10")
    box.starredInboxListed = true
    let api = service { path, query in
        switch path {
        case "profile": return #"{"emailAddress":"alex@example.org","historyId":"12"}"#
        case "history":
            #expect(query["startHistoryId"] == "10")
            return """
                {"historyId":"11","history":[{"labelsAdded":[
                  {"message":{"threadId":"old","id":"sold"},"labelIds":["STARRED"]},
                  {"message":{"threadId":"old","id":"mold"},"labelIds":["STARRED"]},
                  {"message":{"threadId":"archive","id":"a"},"labelIds":["STARRED"]},
                  {"message":{"threadId":"spam","id":"b"},"labelIds":["STARRED"]},
                  {"message":{"threadId":"ignore","id":"other"},"labelIds":["IMPORTANT"]}]}]}
                """
        case "old": return starredThread(path)
        case "archive": return #"{"messages":[{"id":"a","labelIds":["STARRED"]}]}"#
        case "spam": return #"{"messages":[{"id":"b","labelIds":["STARRED","SPAM","INBOX"]}]}"#
        default: throw Problem("Unexpected historical download")
        }
    }
    let first = try await api.syncMail(previous: box, known: [])
    #expect(first.arrivals.isEmpty && first.items.map(\.id) == [box.threadID("old")])
    var db = Inbox()
    db.mailboxes = [first.mailbox]
    db.merge(first.items, arrivals: first.arrivals, initial: first.initial)
    #expect(db.items.first?.isPriority(at: .now) == true && db.items.first?.confirmedArrival != true)
    let remove = service { path, query in
        switch path {
        case "threads" where query["q"]?.hasPrefix("{in:inbox in:sent}") == true: return "{}"
        case "profile": return #"{"emailAddress":"alex@example.org","historyId":"12"}"#
        case "history":
            return
                #"{"historyId":"12","history":[{"labelsRemoved":[{"message":{"threadId":"old"},"labelIds":["STARRED"]}]}]}"#
        case "old": return starredThread(path).replacingOccurrences(of: "STARRED", with: "IMPORTANT")
        default: throw Problem("Unexpected second listing")
        }
    }
    let second = try await remove.syncMail(previous: first.mailbox, known: ["old"])
    #expect(second.arrivals.isEmpty && second.recentError == nil)
    db.merge(second.items, arrivals: second.arrivals, initial: second.initial)
    #expect(db.items.count == 1 && !db.items[0].isPriority(at: .now))
}

@Test func emptyInboxLoadsSentMailOnlyInTheBackground() async throws {
    let api = service { path, query in
        switch path {
        case "threads" where query["labelIds"] == "INBOX,STARRED": return "{}"
        case "profile": return #"{"emailAddress":"alex@example.org","historyId":"5"}"#
        case "threads" where query["q"]?.hasPrefix("{in:inbox in:sent}") == true:
            return #"{"threads":[{"id":"out"}]}"#
        case "out": return fixture(path, sent: true)
        case "threads":
            #expect(query == ["labelIds": "INBOX", "maxResults": "20"])
            return "{}"
        case "history": return #"{"historyId":"6"}"#
        default: throw Problem("Unexpected fetch")
        }
    }
    let first = try await api.syncMail(previous: nil, known: [])
    #expect(first.initial && first.mailbox.loadingRecent && first.items.isEmpty)
    let second = try await api.syncMail(previous: first.mailbox, known: [])
    #expect(!second.initial && second.mailbox.cursor == "6" && !second.mailbox.importing)
    #expect(second.arrivals.isEmpty && second.items.first?.historyOnly == true)
    // The listing may see a sent message before its exact history event.
    var db = Inbox()
    db.mailboxes = [second.mailbox]
    db.merge(second.items, arrivals: second.arrivals)
    let sent = try #require(second.items.first)
    #expect(db.items.first?.inInbox == false)
    db.merge([sent], arrivals: [sent.id])
    #expect(db.items.first?.historyOnly == nil && db.items.first?.confirmedArrival == true)
}

@Test func expiredCursorDuringRecentImportSavesRecoveryBeforeRetryingHistory() async throws {
    var box = Mailbox(email: mailboxUser, cursor: "old", syncedAt: .now.addingTimeInterval(-10 * 86400))
    box.starredInboxListed = true
    box.recentHistory = .init(window: box.earlierWindow, ids: ["older"], nextBatch: .now)
    let api = service { path, query in
        switch path {
        case "profile": return #"{"emailAddress":"alex@example.org","historyId":"101"}"#
        case "history" where query["startHistoryId"] == "old": throw MailError.missing
        case "threads" where query["labelIds"] == "INBOX,STARRED": return "{}"
        case "threads" where query["labelIds"] == "INBOX": return "{}"
        case "older": throw SyncFailure.throttle(60)
        default: throw Problem("Unexpected request during recovery")
        }
    }
    let reset = try await api.syncMail(previous: box, known: [])
    #expect(reset.historyExpired && reset.mailbox.cursor == "101" && reset.recentError == nil)
    #expect(reset.mailbox.recoveryStart == box.syncedAt && reset.mailbox.remaining == 1)
    let restored = try JSONDecoder().decode(Mailbox.self, from: JSONEncoder().encode(reset.mailbox))
    let resume = service { path, query in
        switch path {
        case "profile": return #"{"emailAddress":"alex@example.org","historyId":"102"}"#
        case "history" where query["startHistoryId"] == "101":
            return
                #"{"historyId":"102","history":[{"messagesAdded":[{"message":{"threadId":"new","id":"mnew","labelIds":["INBOX"]}}]}]}"#
        case "new", "older": return fixture(path)
        default: throw Problem("Unexpected request after recovery")
        }
    }
    let next = try await resume.syncMail(previous: restored, known: [])
    #expect(next.arrivals == [box.threadID("new")] && next.items.count == 2)
    #expect(!next.mailbox.importing && next.mailbox.earliest == reset.mailbox.syncedAt)
}

@Test func recentGmailRetriesWithoutLosingLiveChangesOrRepeatingOlderImports() async throws {
    var box = Mailbox(email: mailboxUser, cursor: "10")
    box.starredInboxListed = true
    box.historyStart = box.syncedAt.addingTimeInterval(-60 * 86400)
    let api = service { path, query in
        switch path {
        case "profile": return #"{"emailAddress":"alex@example.org","historyId":"11"}"#
        case "history" where query["startHistoryId"] == "10": return #"{"historyId":"11"}"#
        case "history" where query["startHistoryId"] == "11":
            return
                #"{"historyId":"12","history":[{"messagesAdded":[{"message":{"threadId":"new","id":"mnew","labelIds":["INBOX"]}}]}]}"#
        case "threads" where query["q"]?.hasPrefix("{in:inbox in:sent}") == true:
            return #"{"threads":[{"id":"cached"},{"id":"old"}]}"#
        case "new": return fixture(path)
        case "old": throw SyncFailure.throttle(60)
        default: throw Problem("Unexpected request")
        }
    }
    let scheduled = try await api.syncMail(previous: box, known: ["cached"])
    #expect(scheduled.mailbox.loadingRecent && scheduled.items.isEmpty)
    let partial = try await api.syncMail(previous: scheduled.mailbox, known: ["cached"])
    #expect(partial.arrivals == [box.threadID("new")] && partial.mailbox.cursor == "12")
    #expect(partial.recentError is SyncFailure && partial.mailbox.recentHistory == scheduled.mailbox.recentHistory)
    let resume = service { path, query in
        switch path {
        case "profile": return #"{"emailAddress":"alex@example.org","historyId":"13"}"#
        case "history" where query["startHistoryId"] == "12": return #"{"historyId":"13"}"#
        case "threads" where query["q"]?.hasPrefix("{in:inbox in:sent}") == true:
            return #"{"threads":[{"id":"cached"},{"id":"new"},{"id":"old"},{"id":"archived"}]}"#
        case "archived": return fixture(path).replacingOccurrences(of: "INBOX", with: "IMPORTANT")
        case "old": return fixture(path)
        default: throw Problem("Unexpected repeat download")
        }
    }
    let next = try await resume.syncMail(previous: partial.mailbox, known: ["cached", "new"])
    #expect(!next.mailbox.importing && next.mailbox.earlierWindow == box.earlierWindow)
    #expect(next.items.map(\.id) == [box.threadID("old")] && next.items.first?.initialGmailImport == true)
    #expect(next.arrivals.isEmpty && next.mailbox.cursor == "13")
}

@Test func upgradeReplacesLegacyHistoryAndKeepsConfirmedDeliveriesAcrossRestarts() async throws {
    let dir = try temp()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = Persistence(url: dir.appendingPathComponent("inbox.sqlite"))
    var inbox = Inbox()
    var old = Mailbox(email: mailboxUser, cursor: "7")
    old.historyStart = old.syncedAt.addingTimeInterval(-30 * 86400)
    let live = (1...10).map { "new\($0)" }
    old.pending = .init(
        ids: (1...1000).map { "old\($0)" } + live, initial: true,
        arrivals: Dictionary(uniqueKeysWithValues: live.map { ($0, Set(["m" + $0])) }),
        processed: 16, nextBatch: .now)
    var listing = Mailbox(email: "work@example.org", cursor: "8")
    listing.pending = .init(ids: [], initial: true, needsListing: true, processed: 16, nextBatch: .now)
    inbox.mailboxes = [old, listing]
    try store.save(inbox)
    inbox = try store.load()
    #expect(!inbox.mailboxes[1].importing && inbox.mailboxes[1].cursor == "8")
    let resumed = inbox.mailboxes[0]
    #expect(resumed.pending?.ids == live && resumed.processed == 0 && !resumed.preparing)
    #expect(resumed.earlierWindow.end == old.syncedAt)
    let api = service { path, query in
        switch path {
        case "threads" where query["labelIds"] == "INBOX,STARRED": return "{}"
        case "profile": return #"{"emailAddress":"alex@example.org","historyId":"9"}"#
        case "history": return #"{"historyId":"9"}"#
        case "threads" where query["q"]?.hasPrefix("{in:inbox in:sent}") == true: return "{}"
        default:
            guard live.contains(path) else { throw Problem("Unexpected backfill") }
            return fixture(path)
        }
    }
    let batch = try await api.syncMail(previous: resumed, known: [])
    #expect(batch.mailbox.remaining == 2 && !batch.initial)
    inbox.mailboxes[0] = batch.mailbox
    inbox.merge(batch.items, arrivals: batch.arrivals)
    try store.save(inbox)
    let restored = try store.load()
    #expect(restored.items.count == 8)
    let rest = try await api.syncMail(previous: restored.mailboxes[0], known: Set(live.prefix(8)))
    #expect(rest.arrivals.union(batch.arrivals) == Set(live.map { old.threadID($0) }))
    #expect(!rest.mailbox.importing && rest.mailbox.pending == nil)
}

@Test func earlierMailStaysInSearchAndPreservesLiveCursor() async throws {
    let mailbox = Mailbox(email: mailboxUser, cursor: "42")
    let window = mailbox.earlierWindow
    #expect(window.end == mailbox.syncedAt && window.duration == 30 * 86400)
    let ids = (1...17).map { #"{"id":"old\#($0)"}"# }.joined(separator: ",")
    let api = service { path, query in
        switch path {
        case "threads" where query["labelIds"] == "INBOX,STARRED": return "{}"
        case "profile": return #"{"emailAddress":"alex@example.org","historyId":"45"}"#
        case "threads":
            #expect(
                query["q"]
                    == "after:\(Int(window.start.timeIntervalSince1970)) before:\(Int(window.end.timeIntervalSince1970))"
            )
            return #"{"threads":[{"id":"known"},\#(ids)]}"#
        case "history":
            #expect(query["startHistoryId"] == "42")
            return
                #"{"historyId":"46","history":[{"messagesAdded":[{"message":{"threadId":"now","id":"mnow","labelIds":["INBOX"]}}]}]}"#
        default: return fixture(path)
        }
    }
    let first = try await api.syncMail(previous: mailbox, known: ["known"], older: true)
    #expect(first.initial && first.items.count == 16)
    #expect(first.mailbox.cursor == "42" && first.mailbox.remaining == 1)
    #expect(first.mailbox.loadingOlder && first.mailbox.earliest == window.start)
    #expect(first.items.allSatisfy { $0.historyOnly == true && !$0.inInbox })
    var db = Inbox()
    db.merge(first.items)
    #expect(db.filtered(search: "Budget").count == 16)
    let index = ConversationIndex(items: db.items, team: db.team)
    #expect(InboxOverview(inbox: db, index: index, now: .now).unread == 0)
    let known = Set((1...16).map { "old\($0)" }).union(["known"])
    let rest = try await api.syncMail(previous: first.mailbox, known: known)
    #expect(rest.initial && rest.arrivals == [rest.mailbox.threadID("now")])
    #expect(rest.mailbox.cursor == "46" && !rest.mailbox.importing)
    #expect(rest.mailbox.earlierWindow.end == window.start)
    #expect(rest.items.filter { $0.historyOnly == true }.map(\.id) == [rest.mailbox.threadID("old17")])
    #expect(rest.items.filter(\.inInbox).map(\.id) == [rest.mailbox.threadID("now")])
    var reply = try #require(first.items.first)
    reply.revision += "-reply"
    reply.historyOnly = nil
    db.merge([reply])
    #expect(db.items.filter(\.inInbox).map(\.id) == [reply.id])
}

@Test func newDeliveryQueuedBehindOtherLiveMailStillSurfacesDuringEarlierImport() async throws {
    var mailbox = Mailbox(email: mailboxUser, cursor: "77")
    mailbox.pending = .init(
        ids: ["deferred", "old"], initial: true, arrivals: ["deferred": ["mdeferred"]], older: true, processed: 1,
        nextBatch: .now)
    let api = service { path, _ in
        switch path {
        case "profile": return #"{"emailAddress":"alex@example.org","historyId":"78"}"#
        case "history":
            return
                #"{"historyId":"78","history":[{"labelsAdded":[{"message":{"threadId":"old","id":"mold","labelIds":["INBOX"]}}]}]}"#
        default: return fixture(path)
        }
    }
    let batch = try await api.syncMail(previous: mailbox, known: [])
    #expect(batch.arrivals == [batch.mailbox.threadID("deferred")])
    #expect(batch.items.filter(\.inInbox).map(\.id) == [batch.mailbox.threadID("deferred")])
    #expect(batch.items.filter { $0.historyOnly == true }.map(\.id) == [batch.mailbox.threadID("old")])
}

@Test func importResumesWithDurableProgressAndFinishes() async throws {
    var mailbox = Mailbox(email: mailboxUser, cursor: "7")
    mailbox.pending = .init(ids: (0..<19).map { "p\($0)" }, initial: true, older: true, processed: 2, nextBatch: .now)
    let api = service { path, _ in
        switch path {
        case "profile": return #"{"emailAddress":"alex@example.org","historyId":"8"}"#
        case "history": return #"{"historyId":"8"}"#
        default: return fixture(path)
        }
    }
    let known: Set<String> = ["existing", "other"]
    let start = Date.now
    let first = try await api.syncMail(previous: mailbox, known: known)
    #expect(first.mailbox.processed == 10 && first.mailbox.remaining == 11)
    let next = try #require(first.mailbox.nextBatch)
    #expect(next.timeIntervalSince(start) >= Service.continuationInterval)
    let restored = try JSONDecoder().decode(Mailbox.self, from: JSONEncoder().encode(first.mailbox))
    let second = try await api.syncMail(previous: restored, known: known)
    #expect(second.mailbox.processed == 18 && second.mailbox.remaining == 3)
    let final = try await api.syncMail(previous: second.mailbox, known: known)
    #expect(!final.mailbox.importing && !final.mailbox.preparing && final.mailbox.nextBatch == nil)
    #expect(Set((first.items + second.items + final.items).map(\.id)).count == 19)
}

@Test func sentMailRequiresMatchingHistoryEventEvenAcrossImportCheckpoints() async throws {
    let added = (0...Service.mailBatchSize).map { index in
        #"{"message":{"threadId":"t\#(index)","id":"mt\#(index)","labelIds":["SENT"]}}"#
    }.joined(separator: ",")
    let api = service { path, query in
        switch path {
        case "profile": return #"{"emailAddress":"alex@example.org","historyId":"11"}"#
        case "history":
            if query["startHistoryId"] == "11" { return #"{"historyId":"12"}"# }
            return """
                {"historyId":"11","history":[{
                  "messagesAdded":[\(added),{"message":{"threadId":"older","id":"different","labelIds":["SENT"]}},
                  {"message":{"threadId":"mismatch","id":"mmismatch","labelIds":["INBOX"]}}],
                  "labelsAdded":[{"message":{"threadId":"label","id":"mlabel"},"labelIds":["SENT"]}]
                }]}
                """
        default: return fixture(path, sent: true)
        }
    }
    let box = Mailbox(email: mailboxUser, cursor: "9")
    let first = try await api.syncMail(previous: box, known: [])
    let checkpoint = try JSONDecoder().decode(Mailbox.self, from: JSONEncoder().encode(first.mailbox))
    let rest = try await api.syncMail(previous: checkpoint, known: [])
    #expect(!rest.arrivals.isEmpty)
    #expect(first.arrivals.union(rest.arrivals) == Set((0...Service.mailBatchSize).map { box.threadID("t\($0)") }))
}
