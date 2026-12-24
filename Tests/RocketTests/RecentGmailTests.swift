import Foundation
import Synchronization
import Testing

@testable import Rocket
@testable import RocketCore

@Test(arguments: [false, true]) @MainActor
func recentGmailResumesNewestFirstAndLetsLiveMailJumpTheQueue(triage: Bool) async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let total = 1016
    let listings = Mutex<[String]>([])
    let downloads = Mutex<[String]>([])
    let transport = Transport { request in
        let url = try #require(request.url)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func parameter(_ name: String) -> String? { query.first { $0.name == name }?.value }
        let id = url.lastPathComponent
        switch id {
        case "profile": return Data(#"{"emailAddress":"work@example.org","historyId":"51"}"#.utf8)
        case "history":
            if parameter("startHistoryId") == "51" { return Data(#"{"historyId":"52"}"#.utf8) }
            if parameter("startHistoryId") == "52" {
                return Data(
                    """
                    {"historyId":"53","history":[{"messagesAdded":[
                        {"message":{"threadId":"t998","id":"mt998","labelIds":["INBOX"]}}]}]}
                    """.utf8)
            }
            #expect(parameter("startHistoryId") == "53")
            return Data(#"{"historyId":"53"}"#.utf8)
        case "labels": return Data("{}".utf8)
        case "threads":
            if query.contains(where: { $0.value == "STARRED" }) {
                return Data(#"{"threads":[{"id":"t5"},{"id":"t45"},{"id":"old"}]}"#.utf8)
            }
            if let search = parameter("q") { listings.withLock { $0.append(search) } }
            let offset = Int(parameter("pageToken") ?? "") ?? 0
            let limit = try #require(Int(parameter("maxResults") ?? ""))
            let end = min(offset + limit, total)
            var ids = (offset..<end).map { ["id": "t" + String($0)] }
            if offset > 0 { ids.append(["id": "t" + String(offset - 1)]) }
            var page: [String: Any] = ["threads": ids]
            if end < total { page["nextPageToken"] = String(end) }
            return try JSONSerialization.data(withJSONObject: page)
        default:
            downloads.withLock { $0.append(id) }
            let number = Int(id.dropFirst()) ?? 0
            let sent = number >= 20 && number % 4 == 0
            let star = ["t5", "t45", "old"].contains(id)
            let labels = sent ? #""SENT""# : #""INBOX","UNREAD""# + (star ? #","STARRED""# : "")
            let age = id == "old" ? 86400 * 60 : id == "t998" ? 0 : number * 1500
            let date = Int(Date.now.timeIntervalSince1970) - age
            return Data(
                """
                {"messages":[{"id":"m\(id)","labelIds":[\(labels)],"internalDate":"\(date)000",
                "payload":{"headers":[{"name":"From","value":"\(sent ? "work" : "sender")@example.org"},
                {"name":"Subject","value":"Record\(id)"}]}}]}
                """.utf8)
        }
    }
    let access = AccountAccess(transport: transport)
    let model = Model(folder: folder, access: access)
    model.db = Inbox()
    var box = try await Service(token: "fixture", transport: transport).verifiedMailbox(previous: nil)
    // Include mail from the part of the last second before the sign-in cursor.
    let second = Int(Date.now.timeIntervalSince1970)
    box.syncedAt = Date(timeIntervalSince1970: Double(second) + 0.75)
    model.db.mailboxes = [box]
    @discardableResult
    func sync(_ model: Model) async throws -> MailBatch {
        let current = try #require(model.db.mailbox(for: box.id))
        let batch = try await model.collectMail(current, using: Service(token: "fixture", transport: transport))
        model.integrate(batch)
        return batch
    }
    let first = try await sync(model)
    #expect(first.items.count == 22 && first.mailbox.loadingRecent)
    #expect(listings.withLock { $0.isEmpty })
    let history = try await sync(model)
    #expect(history.arrivals.isEmpty && history.mailbox.processed == 8)
    #expect(Set(history.items.map(\.id)) == Set((20..<28).map { box.threadID("t\($0)") }))
    #expect(history.mailbox.remaining == total - 21 - 8)
    // Simulate an upgrade with an enabled provider, unsorted local mail, and
    // an unfinished 30-day download. No subsequent settings change is needed.
    if triage {
        model.db.preferences.selectTriage(.appleIntelligence)
        model.db.preferences.triageSources = [.gmail]
    }
    model.save()
    model.stop()

    let reviewed = Mutex<[String]>([])
    let queue = DecisionQueue(
        appleIntelligence: { evidence in
            reviewed.withLock { $0.append(evidence.subject) }
            let request = evidence.subject == "Recordt22"
            let initial = AppleTriage.Review(
                purpose: .correspondence, outstanding: request, attention: request ? .action : .information,
                category: "Review"
            ).decision(mail: true)
            let check: AppleTriage.Disposition = request ? .directRequest : .personalReply
            return check.verifying(initial)
        },
        credential: { _ in
            Issue.record("Unexpected cloud review")
            throw DecisionError.noKey
        })
    let restored = Model(folder: folder, access: access, decisions: queue)
    defer { restored.stop() }
    #expect(restored.mailReview == nil)
    #expect(restored.nextRefresh == nil)
    await restored.restoreGmail { _, _ in Credential(token: "fixture") }
    await restored.prepareMail()
    #expect(queue.count == (triage ? 27 : 0))
    if triage {
        #expect(queue.existingMail?.processing == 1)
        #expect(queue.existingMail?.waiting == 26)
    }
    #expect(restored.nextRefresh == history.mailbox.nextBatch)
    let mixed = try await sync(restored)
    #expect(mixed.items.first?.id == box.threadID("t998") && mixed.arrivals == [box.threadID("t998")])
    #expect(mixed.items.count == 8 && mixed.mailbox.processed == 15)
    for _ in 0..<total where restored.db.mailboxes.first?.importing == true {
        let batch = try await sync(restored)
        #expect(batch.arrivals.isEmpty && batch.items.count <= 8)
    }
    for _ in 0..<1000 where queue.count > 0 { try await Task.sleep(for: .milliseconds(10)) }
    try #require(queue.count == 0)
    let subjects = reviewed.withLock { $0 }
    let expected = Set((0..<total).filter { $0 < 20 || $0 % 4 != 0 }.map { "Recordt\($0)" })
    #expect(Set(subjects) == (triage ? expected : []))
    #expect(subjects.count == Set(subjects).count)
    await restored.prepareMail()
    #expect(queue.count == 0)
    restored.save()
    let saved = try restored.store.load()
    let complete = try #require(saved.mailboxes.first)
    #expect(!complete.importing && complete.earliest == box.earlierWindow.start)
    #expect(saved.items.count == total + 1)
    #expect(try restored.store.search("recordt1012") == [box.threadID("t1012")])
    #expect(try restored.store.search("recordt1015") == [box.threadID("t1015")])
    restored.chooseScope(.all)
    #expect(restored.rows.contains { $0.id == box.threadID("t1015") })
    #expect(!restored.rows.contains { $0.id == box.threadID("t1012") })
    restored.chooseScope(.priority)
    let priority = ["t5", "t45", "old", "t998"] + (triage ? ["t22"] : [])
    #expect(Set(restored.rows.map(\.id)) == Set(priority.map(box.threadID)))
    #expect(restored.overview.priorityUnread == priority.count)
    let historical = try #require(restored.lookup(box.threadID("t21")))
    restored.togglePin(historical)
    #expect(restored.rows.contains { $0.id == historical.id })
    let idle = try await sync(restored)
    #expect(idle.items.isEmpty && !idle.mailbox.importing)
    let dates =
        "after:\(Int(complete.earliest.timeIntervalSince1970)) before:\(second + 1)"
    #expect(listings.withLock { $0 == Array(repeating: "{in:inbox in:sent} " + dates, count: 3) })
    #expect(downloads.withLock { $0.count == total + 1 && Set($0).count == $0.count })
}

@Test @MainActor func partialGmailRefreshPersistsLiveMailAndSchedulesBackgroundRetry() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let access = AccountAccess(
        read: { _, _ in Credential(token: "fixture") },
        transport: Transport { request in
            switch request.url?.lastPathComponent {
            case "profile": return Data(#"{"emailAddress":"work@example.org","historyId":"11"}"#.utf8)
            case "history":
                return Data(
                    """
                    {"historyId":"11","history":[{"messagesAdded":[
                        {"message":{"threadId":"live","id":"new","labelIds":["INBOX"]}}]}]}
                    """.utf8)
            case "live": return Data(#"{"messages":[{"id":"new","labelIds":["INBOX"],"snippet":"Hello"}]}"#.utf8)
            case "labels": return Data("{}".utf8)
            case "background": throw SyncFailure.throttle(60)
            default: throw Problem("Unexpected request")
            }
        })
    let model = Model(folder: folder, access: access)
    defer { model.stop() }
    var box = Mailbox(email: "work@example.org", cursor: "10")
    box.starredInboxListed = true
    box.recentHistory = .init(window: box.earlierWindow, ids: ["background"], nextBatch: .now)
    let previousSync = Date(timeIntervalSince1970: 1_700_000_000)
    model.db = Inbox()
    model.db.mailboxes = [box]
    model.db.synced[box.id] = previousSync
    model.refresh(manual: true)
    try await waitForSync(model)
    #expect(model.retries[box.id]?.blockedUntil != nil && model.issues[box.id] != nil)
    model.save()
    let saved = try model.store.load()
    #expect(saved.synced[box.id] == previousSync)
    #expect(saved.mailboxes.first?.cursor == "11" && saved.mailboxes.first?.recentHistory == box.recentHistory)
    #expect(saved.items.first?.id == box.threadID("live") && saved.items.first?.confirmedArrival == true)
}
