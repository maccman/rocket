import Foundation
import Synchronization
import Testing

@testable import Rocket
@testable import RocketCore

@Test func refreshSchedulePreservesLegacyAndExplicitSettings() throws {
    var preferences = Inbox().preferences
    func roundTrip() throws -> Preferences {
        try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(preferences))
    }
    #expect(try roundTrip().refreshSchedule == .automatic)
    for minutes in [0, 1, 5, 30, 60] {
        preferences.refreshMinutes = minutes
        #expect(try roundTrip().refreshSchedule == .minutes(minutes))
    }
    preferences.refreshSchedule = .minutes(10)
    #expect(try roundTrip().refreshSchedule == .minutes(10))
    preferences.refreshSchedule = .automatic
    #expect(try roundTrip().refreshSchedule == .automatic)
    #expect(try roundTrip().refreshMinutes == 10)
}

@Test @MainActor func pollingPicksUpNewMailAndRefreshesOncePerGrant() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let grant = Mutex("first")
    let history = Mutex("100")
    let requests = Mutex<[String]>([])
    let access = AccountAccess(
        read: { _, interactive in
            #expect(!interactive)
            return Credential(
                token: "expired", clientID: "example", secret: "fixture", refresh: grant.withLock { $0 },
                expiresAt: .distantPast)
        },
        transport: Transport { request in
            let url = try #require(request.url)
            let id = url.lastPathComponent
            requests.withLock { $0.append(id) }
            let current = grant.withLock { $0 }
            if id == "token" {
                #expect(
                    String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains("refresh_token=" + current))
                return Data(#"{"access_token":"\#(current)-access","expires_in":3600}"#.utf8)
            }
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + current + "-access")
            switch id {
            case "profile":
                let cursor = history.withLock { $0 }
                return Data(#"{"emailAddress":"me@example.org","historyId":"\#(cursor)"}"#.utf8)
            case "history":
                #expect(url.query?.contains("startHistoryId=100") == true)
                return Data(
                    """
                    {"historyId":"104","history":[{"messagesAdded":[
                        {"message":{"threadId":"delivery","id":"new","labelIds":["INBOX"]}}]}]}
                    """.utf8)
            case "delivery":
                return Data(
                    """
                    {"messages":[{"id":"new","labelIds":["INBOX","UNREAD"],"internalDate":"\(Int(Date.now.timeIntervalSince1970) * 1000)",
                    "snippet":"New mail","payload":{"headers":[{"name":"From","value":"friend@example.org"},
                    {"name":"Subject","value":"Dinner tonight?"}]}}]}
                    """.utf8)
            default: throw Problem("Unexpected request: " + id)
            }
        })
    let model = Model(folder: folder, access: access)
    let notifications = MailNotificationRecorder(model)
    defer {
        model.stop()
        try? FileManager.default.removeItem(at: folder)
    }
    model.db = Inbox()
    var box = Mailbox(email: "me@example.org", cursor: "100")
    box.starredInboxListed = true
    box.rocketLabels = GmailLabels()
    box.recentHistory = .init(window: DateInterval(start: .now, duration: 1), ids: [], nextBatch: .now)
    model.db.mailboxes = [box]
    model.db.synced[box.id] = .now.addingTimeInterval(-10)
    model.appActive = true

    await model.waitForRefresh()
    try await waitForSync(model)
    #expect(model.issues.isEmpty)
    #expect(requests.withLock { $0 } == ["token", "profile"])
    history.withLock { $0 = "104" }
    model.becameActive()
    try await waitForSync(model)
    #expect(model.issues.isEmpty)
    #expect(requests.withLock { $0 } == ["token", "profile", "profile", "history", "delivery"])
    #expect(model.db.items.map(\.id) == [box.threadID("delivery")])
    #expect(model.db.items.first?.unread == true)
    await notifications.finish(model)
    #expect(notifications.posted.map(\.identifier) == [box.threadID("delivery")])
    #expect(model.badgeUnread == 1)
    model.save()
    let saved = try model.store.load()
    #expect(saved.mailboxes.first?.cursor == "104" && saved.items.first?.revision == "new")

    grant.withLock { $0 = "second" }
    model.wake()
    try await waitForSync(model)
    #expect(model.issues.isEmpty)
    #expect(requests.withLock { $0.suffix(2) } == ["token", "profile"])
    #expect(model.db.items.count == 1)
    #expect(notifications.posted.count == 1)
}

@Test func syncTokenRejectsMissingExpiryAndRenewsBeforeExpiration() throws {
    let grant = Credential(token: "old", clientID: "client", secret: "fixture", refresh: "grant")
    var response = Credential(token: "new")
    #expect(SyncToken(grant, refreshed: response) == nil)
    response.expiresAt = .now.addingTimeInterval(60)
    let expiring = try #require(SyncToken(grant, refreshed: response))
    #expect(expiring.validToken(for: grant) == nil)
}
