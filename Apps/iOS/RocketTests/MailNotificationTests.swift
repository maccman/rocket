import Foundation
import RocketCore
import Testing
import UserNotifications

@testable import Rocket

@MainActor struct MailNotificationTests {
    private let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    private let box = Mailbox(email: "home@example.org", cursor: "100")

    @MainActor private final class Center {
        var access = MailNotifications.Access(alerts: true, badges: true)
        var prompts = [Bool]()
        var posted = [UNNotificationRequest]()
        var removed = [String]()
        var badges = [Int?]()
        var onBadge: (() -> Void)?

        func makeNotifications() -> MailNotifications {
            MailNotifications(
                authorize: { prompt in
                    self.prompts.append(prompt)
                    return self.access
                },
                post: { self.posted.append($0) },
                remove: { self.removed += $0 },
                setBadge: { count in
                    self.onBadge?()
                    self.onBadge = nil
                    await Task.yield()
                    self.badges.append(count)
                })
        }
    }

    private var transport: Transport {
        Transport { request in
            let url = try #require(request.url)
            if url.path.hasSuffix("/messages/reply/modify") {
                #expect(request.httpMethod == "POST")
                let body = try JSONDecoder().decode([String: [String]].self, from: #require(request.httpBody))
                #expect(body == ["removeLabelIds": ["UNREAD"]])
                return Data(#"{"id":"reply"}"#.utf8)
            }
            #expect(request.httpMethod == "GET")
            switch url.lastPathComponent {
            case "profile":
                return Data(#"{"emailAddress":"home@example.org","historyId":"101"}"#.utf8)
            case "labels": return Data("{}".utf8)
            case "threads":
                return Data("{}".utf8)
            case "history":
                #expect(url.query?.contains("startHistoryId=100") == true)
                return Data(
                    """
                    {"historyId":"101","history":[{"messagesAdded":[
                    {"message":{"threadId":"dinner","id":"reply","labelIds":["INBOX"]}},
                    {"message":{"threadId":"receipt","id":"update","labelIds":["INBOX"]}}]}]}
                    """.utf8)
            case "dinner", "receipt":
                let routine = url.lastPathComponent == "receipt"
                let message = routine ? "update" : "reply"
                let labels = routine ? #""INBOX","UNREAD","CATEGORY_UPDATES""# : #""INBOX","UNREAD""#
                return Data(
                    """
                    {"messages":[{"id":"\(message)","labelIds":[\(labels)],
                    "internalDate":"\(Int(Date.now.timeIntervalSince1970 - 60) * 1000)","snippet":"Private body",
                    "payload":{"headers":[{"name":"From","value":"Anna <anna@example.org>"},
                    {"name":"Subject","value":"Dinner tonight?"}]}}]}
                    """.utf8)
            default: throw Problem("Unexpected request")
            }
        }
    }

    private func makeModel(transport: Transport) throws -> Model {
        try LocalPaths.prepare(folder)
        let access = AccountAccess(
            read: { [box] connection, interactive in
                #expect(connection == box.id && !interactive)
                return Credential(token: "fixture")
            },
            save: { _, _ in Issue.record("Unexpected Keychain write") },
            remove: { _ in Issue.record("Unexpected Keychain removal") }, transport: transport,
            setLockedAccess: { _, _ in })
        return Model(folder: folder, contactPermission: nil, access: access)
    }

    @Test func coldBackgroundRefreshChecksOnlyEligibleMailAndPersistsTheAlertTarget() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let seed = try makeModel(transport: transport)
        let paused = Mailbox(email: "work@example.org", cursor: "200")
        seed.db.mailboxes = [box, paused]
        seed.db.setPaused(true, for: paused.id)
        seed.finishWelcome(samples: false)
        seed.stop()

        let m = try makeModel(transport: transport)
        defer { m.stop() }
        let center = Center()
        center.makeNotifications().attach(to: m)
        #expect(m.restoringGmail && !m.appActive)
        #expect(await m.runMailRefresh())
        let thread = box.threadID("dinner")
        #expect(m.overview.unread == 2 && m.badgeUnread == 1)
        #expect(center.badges == [1] && !center.prompts.contains(true))
        #expect(center.posted.map(\.identifier) == [thread])
        let alert = try #require(center.posted.first)
        #expect(alert.trigger == nil && alert.content.title == "Anna")
        #expect(alert.content.body == "Dinner tonight?" && alert.content.userInfo.isEmpty)
        #expect(alert.content.badge == nil && alert.content.sound != nil)
        let saved = try m.writer.load()
        #expect(saved.items.contains { $0.id == thread })
        #expect(saved.mailbox(for: box.id)?.cursor == "101" && saved.mailbox(for: paused.id)?.cursor == "200")
        #expect(m.photos.google.isEmpty && m.syncing.isEmpty)
        #expect(m.db.pendingGmailChanges == nil)

        m.openMailNotification(thread)
        m.mailNotifications?.removeStale()
        await m.mailNotifications?.updateBadge().value
        #expect(m.item?.id == thread && center.removed == [thread] && center.badges == [1, 0])
        #expect(m.overview.unread == 1)
    }

    @Test(.timeLimit(.minutes(1))) func tapBeforeInboxLoadPreservesAnUnsentDraftAndClearsTheOtherAccountFilter()
        async throws
    {
        defer { try? FileManager.default.removeItem(at: folder) }
        let m = try makeModel(transport: transport)
        defer { m.stop() }
        let other = Mailbox(email: "work@example.org", cursor: "200")
        m.db.mailboxes = [box, other]
        m.finishWelcome(samples: false)
        let service = Service(token: "fixture", transport: transport)
        let item = try await service.thread("dinner", account: box.email)
        let mail = try box.localItem(#require(item))
        m.mergeMail([mail], arrivals: [mail.id])
        let notifications = Center().makeNotifications()
        notifications.open(mail.id)
        notifications.attach(to: m)
        m.filterMailbox(other.email)
        m.compose()
        m.composing?.text = "Keep this draft."
        let draft = try #require(m.composing)
        m.delivery = .checkingSent(draft.id)
        #expect(m.notificationToOpen == nil)
        m.delivery = nil
        m.openMailNotification(try #require(m.notificationToOpen))
        try await waitForMailSync(m)
        #expect(m.composing == nil && m.route.thread == mail.id && m.route.filters.mailAccount == nil)
        #expect(try m.writer.load().drafts.contains { $0.id == draft.id && $0.text == draft.text })
    }

    @Test(.timeLimit(.minutes(1))) func permissionChangesAndOverlappingBadgeWritesUseTheLatestCount() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let m = try makeModel(transport: transport)
        defer { m.stop() }
        let center = Center()
        let notifications = center.makeNotifications()
        notifications.attach(to: m)
        m.appActive = true
        m.finishWelcome(samples: true)
        await notifications.updateBadge().value
        #expect(center.prompts == [false] && center.badges == [0])
        m.db.mailboxes = [box]
        let service = Service(token: "fixture", transport: transport)
        let item = try await service.thread("dinner", account: box.email)
        let mail = try box.localItem(#require(item))
        center.access = .init(alerts: false, badges: false)
        m.mergeMail([mail], arrivals: [mail.id])
        await notifications.updateBadge().value
        for task in notifications.pending.values { await task.value }
        #expect(center.posted.isEmpty && center.prompts.last == true && center.badges == [0, nil])
        center.access = .init(alerts: false, badges: true)
        center.onBadge = {
            m.open(mail.id)
            notifications.updateBadge()
        }
        await notifications.updateBadge().value
        #expect(center.badges == [0, nil, 1, 0])
        #expect(m.notificationAccess == center.access && center.posted.isEmpty)
        try await waitForMailSync(m)
    }

    @Test func aLockedKeychainDoesNotDisableTheNextAutomaticCheck() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try LocalPaths.prepare(folder)
        let access = AccountAccess(
            read: { _, interactive in
                #expect(!interactive)
                throw Vault.InteractionRequired()
            },
            transport: Transport { _ in throw Problem("Unexpected network access") }, setLockedAccess: { _, _ in })
        let m = Model(folder: folder, contactPermission: nil, access: access)
        defer { m.stop() }
        m.db.mailboxes = [box]
        m.finishWelcome(samples: false)
        #expect(await m.runMailRefresh() == false)
        #expect(m.keychainRequired.isEmpty && m.issues.isEmpty && m.retries.isEmpty)
        #expect(m.syncing.isEmpty && m.nextSync(box.id) != nil)
        #expect(m.db.mailbox(for: box.id)?.cursor == "100")
    }

    @Test(.timeLimit(.minutes(1))) func automaticRefreshHonorsManualModePausesAndExpiration() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (requests, started) = AsyncStream.makeStream(of: Void.self)
        let m = try makeModel(
            transport: Transport { _ in
                started.yield()
                try await Task.sleep(for: .seconds(10))
                throw Problem("Request should have been cancelled")
            })
        defer { m.stop() }
        m.finishWelcome(samples: true)
        #expect(!m.backgroundMailEnabled)
        m.db.mailboxes = [box]
        m.db.preferences.refreshSchedule = .minutes(0)
        #expect(!m.backgroundMailEnabled)
        m.db.preferences.refreshSchedule = .automatic
        m.db.setPaused(true, for: box.id)
        #expect(!m.backgroundMailEnabled)
        m.db.setPaused(false, for: box.id)
        #expect(m.backgroundMailEnabled)
        let refresh = Task { await m.runMailRefresh() }
        for await _ in requests { break }
        refresh.cancel()
        #expect(await refresh.value == false)
        #expect(m.syncing.isEmpty && m.issues.isEmpty && m.retries.isEmpty)
        #expect(m.db.mailbox(for: box.id)?.cursor == "100")
    }
}
