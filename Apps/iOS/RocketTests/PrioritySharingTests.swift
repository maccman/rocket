import Foundation
import RocketCore
import Synchronization
import Testing

@testable import Rocket

/// Serve only Gmail responses. There is no shared database, provider or
/// conversation ID between the Mac that wrote the labels and this phone.
private final class ReviewMailbox: Sendable {
    let version = Mutex(2)
    let downloads = Mutex<[String]>([])
    let received = Int(Date.now.timeIntervalSince1970 - 60) * 1000
    let box = Mailbox(email: "work@example.org", cursor: "1")

    var access: AccountAccess {
        AccountAccess(
            read: { [box] connection, _ in
                #expect(connection == box.id)
                return Credential(token: "phone")
            },
            transport: Transport { [self] request in
                let path = try #require(request.url?.lastPathComponent)
                let stage = version.withLock { $0 }
                #expect(request.httpMethod == "GET")
                var response: [String: Any]
                switch path {
                case "profile":
                    response = ["emailAddress": box.email, "historyId": String(stage)]
                case "labels":
                    let names = ["P": "Rocket/Auto Priority", "O": "Rocket/Auto Other", "N": "Rocket/Not Priority"]
                    response = ["labels": names.map { ["name": $0.value, "id": "Label_" + $0.key, "type": "user"] }]
                case "threads", "messages": response = [:]
                case "history":
                    let event: [String: Any]
                    switch stage {
                    case 2:
                        event = [
                            "messagesAdded": ["priority", "other", "manual", "star"].map { id in
                                ["message": self.message(thread: id)]
                            }
                        ]
                    case 3:
                        event = ["messagesAdded": [["message": self.message(thread: "priority", reply: true)]]]
                    default:
                        event = [
                            "labelsAdded": [
                                ["message": ["threadId": "priority", "id": "reply"], "labelIds": ["Label_O"]]
                            ]
                        ]
                    }
                    response = ["historyId": String(stage), "history": [event]]
                case "priority", "other", "manual", "star":
                    downloads.withLock { $0.append(path) }
                    var messages = [self.message(thread: path)]
                    if path == "priority", stage == 3 { messages.append(self.message(thread: path, reply: true)) }
                    response = ["messages": messages]
                default: throw Problem("Unexpected request")
                }
                return try JSONSerialization.data(withJSONObject: response)
            }, setLockedAccess: { _, _ in })
    }

    private func message(thread: String, reply: Bool = false) -> [String: Any] {
        var labels = ["INBOX", "UNREAD"]
        if !reply {
            switch thread {
            case "priority": labels += ["CATEGORY_UPDATES", "Label_P"]
            case "manual": labels += ["Label_P", "Label_N"]
            case "star": labels += ["Label_O", "STARRED"]
            default: labels.append("Label_O")
            }
        }
        return [
            "id": reply ? "reply" : thread, "threadId": thread, "labelIds": labels,
            "internalDate": String(received + (reply ? 1 : 0)), "snippet": reply ? "A new question?" : "Hello",
        ]
    }
}

@MainActor struct PrioritySharingTests {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)

    @Test func firstMacLabelCanAppearBetweenHistoryAndTheThreadDownload() async throws {
        let gmail = ReviewMailbox()
        let paths = Mutex<[String]>([])
        let live = Mutex(false)
        let service = Service(
            token: "phone",
            transport: Transport { request in
                let path = try #require(request.url?.lastPathComponent)
                paths.withLock { $0.append(path) }
                if !live.withLock({ $0 }) {
                    switch path {
                    case "profile": return Data(#"{"emailAddress":"work@example.org","historyId":"1"}"#.utf8)
                    case "history": return Data(#"{"historyId":"1"}"#.utf8)
                    default: return Data("{}".utf8)
                    }
                }
                if path == "history" {
                    // The first review label doesn't exist when Gmail reports this arrival.
                    return Data(
                        """
                        {"historyId":"2","history":[{"messagesAdded":[
                            {"message":{"threadId":"priority","id":"priority","labelIds":["INBOX","UNREAD"]}}
                        ]}]}
                        """.utf8)
                }
                return try await gmail.access.transport.fetch(request)
            })
        let seed = try await service.syncMail(previous: gmail.box, in: Inbox())
        var db = Inbox()
        db.mailboxes = [seed.mailbox]
        db.preferences.selectTriage(.api)
        db.preferences.triageSources = [.gmail]
        live.withLock { $0 = true }
        paths.withLock { $0.removeAll() }
        let update = try await service.pollMail(seed.mailbox, in: db, recent: .whenIdle)
        let batch = try #require(update)
        db.updateMailbox(batch.mailbox)
        db.merge(batch.items, arrivals: batch.arrivals)
        let arrival = try #require(db.items.first)
        #expect(arrival.sharedPriority == true && db.candidate(arrival) == nil)
        #expect(paths.withLock { $0 } == ["profile", "history", "priority", "labels"])
    }

    @Test func upgradeFindsPriorReviewsWithoutDownloadingCachedOrUnrelatedMail() async throws {
        let gmail = ReviewMailbox()
        let paths = Mutex<[String]>([])
        let service = Service(
            token: "phone",
            transport: Transport { request in
                let url = try #require(request.url)
                paths.withLock { $0.append(url.lastPathComponent) }
                switch url.lastPathComponent {
                case "history":
                    return Data(#"{"historyId":"2"}"#.utf8)
                case "modify":
                    #expect(request.httpMethod == "POST")
                    return Data(#"{"id":"other"}"#.utf8)
                case "messages":
                    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                    #expect(query.first { $0.name == "q" }?.value?.hasPrefix("in:inbox after:") == true)
                    let label = try #require(query.first { $0.name == "labelIds" }?.value)
                    if label == "Label_P" {
                        return Data(#"{"messages":[{"threadId":"priority","id":"priority"}]}"#.utf8)
                    }
                    #expect(label == "Label_O")
                    return Data(
                        """
                        {"messages":[{"threadId":"other","id":"other"},{"threadId":"unrelated","id":"unrelated"}]}
                        """.utf8)
                default: return try await gmail.access.transport.fetch(request)
                }
            })
        // Create the same on-disk mailbox an earlier build would have
        // stored, with a current cursor but no recognition of auto labels.
        let seeded = try await service.syncMail(previous: gmail.box, in: Inbox())
        let ready = try await service.syncMail(previous: seeded.mailbox, in: Inbox())
        var json = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(ready.mailbox)) as? [String: Any])
        var labels = try #require(json["rocketLabels"] as? [String: Any])
        labels.removeValue(forKey: "reviews")
        json["rocketLabels"] = labels
        let old = try JSONDecoder().decode(Mailbox.self, from: JSONSerialization.data(withJSONObject: json))
        var db = Inbox()
        db.mailboxes = [old]
        let cached = try await service.thread("other", account: old.email)
        db.merge([try #require(cached)], initial: true)
        #expect(db.items.first?.sharedPriority == nil)
        // A manual change can resolve label names before the upgrade poll.
        // This must not suppress discovery of reviews on other messages.
        let change = try #require(db.gmailPriorityChange(for: db.items[0], to: false))
        db.queueGmailChange(change)
        let result = try await service.applyGmailChange(change, mailbox: old) { true }
        db.finishGmailChange(change, at: 0, result: try #require(result))
        let afterWrite = try #require(db.mailbox(for: old.id))
        paths.withLock { $0.removeAll() }
        let update = try await service.pollMail(afterWrite, in: db)
        let batch = try #require(update)
        db.updateMailbox(batch.mailbox)
        db.merge(batch.items, arrivals: batch.arrivals)
        #expect(batch.arrivals.isEmpty && db.items.count == 2)
        #expect(db.items.first { $0.revision == "priority" }?.isPriority(at: .now) == true)
        #expect(db.items.first { $0.revision == "other" }?.sharedPriority == false)
        #expect(paths.withLock { $0 } == ["profile", "history", "labels", "messages", "messages", "priority"])
        paths.withLock { $0.removeAll() }
        let idle = try await service.pollMail(batch.mailbox, in: db)
        #expect(idle == nil && paths.withLock { $0 } == ["profile"])
    }

    @Test(.timeLimit(.minutes(1))) func macResultsSkipLocalAndCloudReviewsWithoutOverridingManualChoices() async throws
    {
        let gmail = ReviewMailbox()
        try LocalPaths.prepare(folder)
        let reviews = Mutex<[String]>([])
        let (requests, started) = AsyncStream.makeStream(of: Void.self)
        let queue = DecisionQueue(
            appleIntelligence: { evidence in
                reviews.withLock { $0.append(evidence.message) }
                started.yield()
                try await Task.sleep(for: .seconds(20))
                return nil
            },
            credential: { _ in
                Issue.record("A shared review must not request provider credentials")
                throw DecisionError.noKey
            })
        let m = Model(folder: folder, contactPermission: nil, access: gmail.access, decisions: queue)
        defer {
            m.stop()
            try? FileManager.default.removeItem(at: folder)
        }
        m.db = Inbox()
        m.db.mailboxes = [gmail.box]
        m.db.preferences.selectTriage(.api)
        m.db.preferences.triageSources = [.gmail]
        m.finishWelcome(samples: false)
        #expect(await m.runMailRefresh())
        #expect(m.decisions.count == 0 && m.decisions.issue == nil)
        #expect(await m.db.existingMail(contacts: []).isEmpty)
        #expect(m.badgeUnread == 2 && m.overview.unread == 4)
        #expect(m.db.priorityCorrections == nil && m.db.pendingGmailChanges == nil)
        let saved = try m.writer.load()
        let priority = gmail.box.threadID("priority")
        #expect(saved.items.first { $0.id == priority }?.sharedPriority == true)
        #expect(saved.items.first { $0.id == gmail.box.threadID("other") }?.sharedPriority == false)
        #expect(Set(saved.items.filter { $0.isPriority(at: .now) }.map(\.revision)) == ["priority", "star"])

        // Only a fresh reply should reach the selected classifier. The Mac
        // can finish its own review while the phone is still processing it.
        m.db.preferences.selectTriage(.appleIntelligence)
        m.db.preferences.triageSources = [.gmail]
        m.appActive = true
        gmail.version.withLock { $0 = 3 }
        await m.pullToRefresh(only: gmail.box.id)
        try #require(m.decisions.liveGmailIDs == [priority])
        for await _ in requests { break }
        #expect(m.lookup(priority)?.sharedPriority == nil)
        gmail.version.withLock { $0 = 4 }
        await m.pullToRefresh(only: gmail.box.id)
        #expect(m.decisions.count == 0 && m.decisions.liveGmailIDs.isEmpty)
        #expect(m.lookup(priority)?.sharedPriority == false && m.lookup(priority)?.revision == "reply")
        #expect(m.badgeUnread == 1 && m.issues.isEmpty)
        #expect(reviews.withLock { $0 } == ["A new question?"])
        #expect(gmail.downloads.withLock { $0 }.count == 5)
    }
}
