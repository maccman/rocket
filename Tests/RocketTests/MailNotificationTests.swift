import AppKit
import SwiftUI
import Testing
import UserNotifications

@testable import Rocket
@testable import RocketCore

@MainActor final class MailNotificationRecorder {
    var allowed = true
    var authorizations = 0
    var prompts = 0
    var onNextAuthorization: (() -> Void)?
    var posted = [UNNotificationRequest]()
    var removed = [String]()

    init(_ model: Model, setBadge: @escaping (Int?) async throws -> Void = { _ in }) {
        MailNotifications(
            authorize: { prompt in
                if prompt { self.prompts += 1 }
                self.authorizations += 1
                self.onNextAuthorization?()
                self.onNextAuthorization = nil
                return .init(alerts: self.allowed, badges: self.allowed)
            },
            post: { self.posted.append($0) },
            remove: { self.removed += $0 }, setBadge: setBadge
        )
        .attach(to: model)
    }

    func finish(_ model: Model) async {
        guard let notifications = model.mailNotifications else { return }
        for task in notifications.pending.values { await task.value }
        #expect(notifications.pending.isEmpty)
    }
}

private func mail(
    _ box: Mailbox, thread: String = "dinner", revision: String = "first",
    subject: String = "Dinner tonight?", labels: [String] = ["INBOX", "UNREAD"]
) throws -> Item {
    let message: [String: Any] = [
        "id": revision, "labelIds": labels, "snippet": "Private message body",
        "internalDate": String(Int(Date.now.timeIntervalSince1970 - 60) * 1000),
        "payload": [
            "headers": [
                ["name": "From", "value": "Anna <anna@example.org>"],
                ["name": "To", "value": box.email],
                ["name": "Message-ID", "value": "<\(revision)@example.org>"],
                ["name": "Subject", "value": subject],
            ]
        ],
    ]
    return box.localItem(
        try #require(Service.parseThread(JSON(["messages": [message]]), id: thread, account: box.email)))
}

@Test @MainActor func openingAMailAlertKeepsAnUnsentReplyWithItsOriginalConversation() async throws {
    try await withInbox { model in
        let box = Mailbox(email: "me@example.org", cursor: "1")
        model.db = Inbox()
        model.db.mailboxes = [box]
        let original = try mail(box)
        let next = try mail(box, thread: "other", revision: "another")
        model.mergeMail([original, next])
        model.open(original.id)
        model.compose(reply: original)
        model.composing?.text = "Let’s meet at seven."
        let draft = try #require(model.composing)
        model.delivery = .checkingSent(draft.id)
        model.notificationThread = next.id
        #expect(model.notificationToOpen == nil)
        model.delivery = nil
        #expect(model.notificationToOpen == next.id)
        model.openMailNotification(next.id)
        #expect(model.item?.id == next.id && model.composing == nil)
        #expect(try model.writer.load().replyDraft(for: original) == draft)
        #expect(model.db.replyDraft(for: next) == nil && model.delivery == nil)
    }
}

@Test @MainActor func dockCountsRealUnreadRootsAndOnlyEnabledAgentReports() async throws {
    try await withInbox { model in
        #expect(model.overview.unread > 0 && model.badgeUnread == 0)
        #expect(model.inboxUnread(.priority) == model.overview.priorityUnread)
        #expect(model.inboxUnread(.all) == model.overview.unread)
        #expect(!model.canNotifyAboutMail)
        model.db = linkedInbox()
        let root = model.db.items[0]
        let report = try AgentNotice.parse(["notify", "Ready", "Done"]) { Data() }.item()
        let fyi = try AgentNotice.parse(["notify", "--attention", "fyi", "FYI", "Done"]) { Data() }.item()
        model.db.receive([report, fyi])
        model.route = Route(page: .search, query: "unrelated")
        #expect(model.overview.unread == 3)
        #expect(model.badgeUnread == 2)
        model.showsAgentNotifications = false
        #expect(model.badgeUnread == 1)
        model.open(root.id)
        #expect(model.badgeUnread == 0)
        model.toggleRead(try #require(model.item))
        #expect(model.badgeUnread == 1)
        model.move(try #require(model.item), to: .closed)
        #expect(model.badgeUnread == 0)
        model.undo()
        #expect(model.badgeUnread == 1)
        model.showsAgentNotifications = true
        #expect(model.badgeUnread == 2)
        model.db.removeConnection(model.db.mailboxes[0].id)
        #expect(model.badgeUnread == 1)
    }
}

@Test @MainActor func onlyPriorityUpdatesTheDockAndAlertsRegardlessOfTheSelectedView() async throws {
    try await withInbox { model in
        let center = MailNotificationRecorder(model)
        let box = Mailbox(email: "me@example.org", cursor: "1")
        model.db = Inbox()
        model.db.mailboxes = [box]
        model.chooseScope(.all)
        let routine = try mail(box, thread: "routine", labels: ["INBOX", "UNREAD", "CATEGORY_UPDATES"])
        let personal = try mail(box, thread: "personal")
        model.mergeMail([routine, personal], arrivals: [routine.id, personal.id])
        await center.finish(model)
        #expect(model.overview.unread == 2 && model.badgeUnread == 1)
        #expect(model.inboxUnread(.priority) == 1 && model.inboxUnread(.all) == 2)
        model.route.filters.unreadOnly = true
        #expect(model.inboxUnread(.priority) == 1 && model.inboxUnread(.all) == 2)
        model.route.filters = InboxFilters()
        #expect(center.posted.map(\.identifier) == [personal.id])
        model.correctPriority(try #require(model.lookup(personal.id)), to: false)
        model.mailNotifications?.removeStale()
        #expect(model.badgeUnread == 0 && center.removed == [personal.id])
        model.correctPriority(try #require(model.lookup(routine.id)), to: true)
        #expect(model.badgeUnread == 1)

        let older = try (1...12).map { i in
            try mail(box, thread: "old-\(i)", labels: ["INBOX", "UNREAD", "STARRED"])
        }
        model.mergeMail(older, arrivals: [], initial: true)
        model.chooseScope(.priority)
        #expect(model.rows.count == 12 && model.priorityRemainder == 1)
        #expect(model.overview.priorityUnread == 13 && model.badgeUnread == 13)
        await center.finish(model)
        #expect(center.posted.count == 1)
    }
}

@Test @MainActor func priorityAlertsWaitForSortingIncludingAnAlreadyListedDelivery() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let queue = DecisionQueue(
        onDevice: { evidence in
            try await Task.sleep(for: .milliseconds(20))
            if evidence.subject == "Unavailable" { throw Problem("Offline") }
            return InboxDecision(
                attention: .information, category: .other, confidence: 1, categoryConfidence: 1,
                signals: MailSignals(request: 0, response: 0, priority: evidence.subject == "Important" ? 1 : 0),
                actionProbability: 0)
        },
        credential: { _ in
            Issue.record("Unexpected cloud review")
            throw DecisionError.noKey
        })
    let model = Model(folder: folder, contactPermission: nil, decisions: queue)
    defer {
        model.stop()
        try? FileManager.default.removeItem(at: folder)
    }
    let center = MailNotificationRecorder(model)
    let box = Mailbox(email: "me@example.org", cursor: "1")
    model.db = Inbox()
    model.db.mailboxes = [box]
    model.db.preferences.selectTriage(.onDevice)
    model.db.preferences.triageSources = [.gmail]
    let personal = try mail(box)
    let update = try mail(
        box, thread: "update", subject: "Important", labels: ["INBOX", "UNREAD", "CATEGORY_UPDATES"])
    model.mergeMail([update], arrivals: [], initial: true)
    #expect(queue.existingMail?.processing == 1)
    model.mergeMail([personal, update], arrivals: [personal.id, update.id])
    #expect(queue.liveGmailIDs == [personal.id, update.id] && queue.count == 2)
    #expect(model.overview.priorityUnread == 1 && model.badgeUnread == 0)
    #expect(model.inboxUnread(.priority) == 0)
    await center.finish(model)
    #expect(queue.count == 0 && queue.existingMail?.sorted == 1)
    #expect(model.badgeUnread == 1 && model.overview.unread == 2)
    #expect(center.posted.map(\.identifier) == [update.id])
    model.clock = .now.addingTimeInterval(8 * 86400)
    model.mailNotifications?.removeStale()
    #expect(model.badgeUnread == 0 && center.removed == [update.id])

    // A failed review falls back to the same local rules as the Priority list.
    model.clock = .now
    let fallback = try mail(box, thread: "fallback", subject: "Unavailable")
    model.mergeMail([fallback], arrivals: [fallback.id])
    await center.finish(model)
    #expect(queue.issue == "Offline" && model.badgeUnread == 2)
    #expect(center.posted.map(\.identifier) == [update.id, fallback.id])

    // Retrying a skipped review while the notification prompt is up can
    // overturn the local guess before the alert goes out.
    let retry = try mail(box, thread: "retry", subject: "Routine")
    center.onNextAuthorization = {
        model.classify(Set(queue.takeSkipped().filter { $0.id == retry.id }.map(\.id)))
    }
    model.mergeMail([retry], arrivals: [retry.id])
    await center.finish(model)
    #expect(queue.count == 0 && model.badgeUnread == 2)
    #expect(center.posted.count == 2)
}

@Test @MainActor func confirmedMailAlertsOnceEvenWhenListedFirstAndReplayedAfterRelaunch() async throws {
    try await withInbox { model in
        let center = MailNotificationRecorder(model)
        let box = Mailbox(email: "me@example.org", cursor: "1")
        model.db = Inbox()
        model.db.mailboxes = [box]
        model.showsAgentNotifications = false
        let item = try mail(box)
        model.integrate(MailBatch(mailbox: box, items: [item], initial: true))
        #expect(model.badgeUnread == 0 && center.authorizations == 0)
        let batch = MailBatch(mailbox: box, items: [item], initial: false, arrivals: [item.id])
        model.integrate(batch)
        await center.finish(model)
        let request = try #require(center.posted.first)
        #expect(request.identifier == item.id && request.trigger == nil)
        #expect(request.content.title == "Anna" && request.content.body == "Dinner tonight?")
        #expect(request.content.userInfo.isEmpty && request.content.badge == nil)
        model.save()
        model.db = try model.writer.load()
        model.integrate(batch)
        model.openMailNotification(request.identifier)
        model.mailNotifications?.removeStale()
        #expect(model.item?.id == item.id && model.badgeUnread == 0)
        #expect(center.removed == [item.id])
        model.toggleRead(try #require(model.item))
        model.mergeMail([item], arrivals: [])
        await center.finish(model)
        #expect(center.posted.count == 1)
    }
}

@Test @MainActor func mailAlertsIgnoreSentReadFilteredAndHistoricalMessages() async throws {
    try await withInbox { model in
        let center = MailNotificationRecorder(model)
        let box = Mailbox(email: "me@example.org", cursor: "1")
        model.db = Inbox()
        model.db.mailboxes = [box]
        let old = try mail(box)
        var read = try mail(box, revision: "read", labels: ["INBOX"])
        read.posts.insert(old.posts[0], at: 0)
        read.unread = true
        let sent = try mail(box, thread: "sent", labels: ["SENT"])
        let archived = try mail(box, thread: "archived", labels: ["UNREAD"])
        let hidden = try mail(box, thread: "hidden", subject: "Filtered")
        let history = try mail(box, thread: "history")
        model.db.rules = [Rule(.gmail, phrase: "Filtered", bucket: .hidden, mailAccount: box.email)]
        let batch = [read, sent, archived, hidden]
        model.mergeMail(batch + [history], arrivals: Set(batch.map(\.id)), initial: true)
        model.toggleSync(box.id)
        model.snooze(history, until: .distantFuture)
        let reply = try mail(box, thread: "history", revision: "reply")
        model.mergeMail([reply], arrivals: [reply.id])
        await center.finish(model)
        #expect(center.posted.isEmpty && center.authorizations == 0)
        #expect(model.lookup(reply.id)?.bucket == .later && model.lookup(hidden.id)?.bucket == .hidden)
        #expect(model.lookup(archived.id)?.bucket == .closed)
        #expect(model.badgeUnread == 1)
    }
}

@Test @MainActor func mailAlertsRecheckAccessAndTheLatestUnreadRevisionAfterPermission() async throws {
    try await withInbox { model in
        let center = MailNotificationRecorder(model)
        let box = Mailbox(email: "me@example.org", cursor: "1")
        model.db = Inbox()
        model.db.mailboxes = [box]
        let first = try mail(box)
        center.allowed = false
        model.mergeMail([first], arrivals: [first.id])
        await center.finish(model)
        #expect(center.posted.isEmpty && model.badgeUnread == 1 && model.error == nil)
        center.allowed = true
        let next = try mail(box, revision: "next")
        model.mergeMail([next], arrivals: [next.id])
        model.open(next.id)
        await center.finish(model)
        #expect(center.posted.isEmpty)

        let third = try mail(box, revision: "third")
        let fourth = try mail(box, revision: "fourth", subject: "Your verification code is 456789")
        model.mergeMail([third], arrivals: [third.id])
        model.mergeMail([fourth], arrivals: [fourth.id])
        await center.finish(model)
        #expect(center.authorizations == 2)
        #expect(center.posted.map(\.content.body) == ["New message"])
        let last = try mail(box, revision: "last")
        model.mergeMail([last], arrivals: [last.id])
        model.db.removeConnection(box.id)
        await center.finish(model)
        #expect(center.posted.count == 1)
        model.openMailNotification(last.id)
        #expect(model.item == nil)
    }
}

@Test(arguments: [false, true]) @MainActor func linkedTeamArrivalAlertsAndOpensTheVisibleParent(
    newerSentCopy: Bool
) async throws {
    try await withInbox { model in
        let center = MailNotificationRecorder(model)
        model.db = linkedInbox()
        let root = model.db.items[0]
        var child = model.db.items[1]
        model.open(root.id)
        var reply = child.posts[0]
        reply.id = "team-reply"
        reply.date = child.date.addingTimeInterval(5)
        reply.mail?.hints = try mail(model.db.mailboxes[0]).posts[0].mail?.hints
        child.posts.append(reply)
        child.revision = reply.id
        var batch = [child]
        if newerSentCopy {
            var parent = root
            var sent = parent.posts[0]
            sent.mine = true
            sent.id = "sent"
            sent.date = reply.date.addingTimeInterval(1)
            parent.revision = sent.id
            parent.posts.append(sent)
            batch.append(parent)
        }
        model.mergeMail(batch, arrivals: Set(batch.map(\.id)))
        await center.finish(model)
        #expect(model.badgeUnread == 1)
        #expect(center.posted.map(\.identifier) == [root.id])
        model.route = Route(page: .archive, filters: InboxFilters(source: .local))
        model.openMailNotification(root.id)
        #expect(model.item?.id == root.id && model.route.page == .inbox)
        #expect(model.badgeUnread == 0)
    }
}

@Test @MainActor func aSupersededTeamReplyDoesNotCancelAnUnreadCustomerAlert() async throws {
    try await withInbox { model in
        let center = MailNotificationRecorder(model)
        model.db = linkedInbox()
        var parent = model.db.items[0]
        var team = model.db.items[1]
        let hints = try mail(model.db.mailboxes[0]).posts[0].mail?.hints
        let posts = Samples.support().posts
        var customer = posts[3]
        customer.date = team.date.addingTimeInterval(1)
        customer.mail?.hints = hints
        parent.posts.append(customer)
        parent.revision = customer.id
        model.mergeMail([parent], arrivals: [parent.id])

        var reply = posts[2]
        reply.date = customer.date.addingTimeInterval(1)
        reply.mail?.hints = hints
        team.posts.append(reply)
        team.revision = reply.id
        model.mergeMail([team], arrivals: [team.id])
        var sent = posts[4]
        sent.date = reply.date.addingTimeInterval(1)
        team.posts.append(sent)
        team.revision = sent.id
        model.mergeMail([team], arrivals: [team.id])

        try #require(model.conversations.parent[team.id] == parent.id)
        await center.finish(model)
        #expect(model.badgeUnread == 1)
        #expect(center.posted.map(\.identifier) == [parent.id])
        #expect(center.posted.map(\.content.body) == [parent.title])
    }
}

@Test @MainActor func liveDockBadgeFollowsTheInboxAcrossAccounts() async throws {
    _ = NSApplication.shared
    try await withInbox { model in
        let notifications = MailNotificationRecorder(model, setBadge: MailNotifications.setSystemBadge)
        model.db = Inbox()
        model.db.preferences.refreshSchedule = .minutes(0)
        model.db.preferences.useMacPhotos = false
        model.automaticSummaries = false
        let tile = NSApp.dockTile
        let previous = tile.badgeLabel
        tile.badgeLabel = "99"
        let window = ComposerWindow(hosting: RootView(model: model).environment(model.photos))
        defer {
            window.close()
            tile.badgeLabel = previous
        }
        @MainActor func waitForBadge(_ expected: String?, and ready: () -> Bool = { true }) async throws {
            for _ in 0..<120 where tile.badgeLabel != expected || !ready() {
                try await Task.sleep(for: .milliseconds(25))
            }
            try #require(tile.badgeLabel == expected)
            try #require(ready())
        }
        try await waitForBadge(nil)
        #expect(notifications.prompts == 0)
        model.appActive = true
        let first = Mailbox(email: "home@example.org", cursor: "1")
        let second = Mailbox(email: "work@example.org", cursor: "2")
        model.db.mailboxes = [first, second]
        let a = try mail(first, labels: ["INBOX", "UNREAD", "STARRED"])
        let b = try mail(second)
        model.mergeMail([a], initial: true)
        try await waitForBadge("1")
        #expect(notifications.prompts == 1)
        #expect(notifications.posted.isEmpty)
        let routine = try mail(second, thread: "routine", labels: ["INBOX", "UNREAD", "CATEGORY_UPDATES"])
        model.mergeMail([b, routine], arrivals: [b.id, routine.id])
        await notifications.finish(model)
        try await waitForBadge("2")
        #expect(notifications.posted.map(\.identifier) == [b.id])
        // Changing the system permission while Rocket is inactive should
        // update the Dock even when the number of unread threads is unchanged.
        model.appActive = false
        notifications.allowed = false
        await model.mailNotifications?.updateBadge().value
        try await waitForBadge(nil)
        notifications.allowed = true
        model.appActive = true
        try await waitForBadge("2")
        #expect(model.notificationAccess == .init(alerts: true, badges: true))
        #expect(notifications.posted.count == 1)
        model.filterMailbox(first.email)
        #expect(model.inboxUnread(.priority) == 0 && model.inboxUnread(.all) == 0)
        #expect(model.badgeUnread == 2)
        model.openMailNotification(b.id)
        let older = try mail(first, thread: "older", revision: "old", labels: ["INBOX", "UNREAD", "STARRED"])
        model.mergeMail([older], initial: true)
        try await waitForBadge("2") { !notifications.removed.isEmpty }
        #expect(model.item?.mailAccount == second.email && notifications.removed == [b.id])
        model.open(a.id)
        try await waitForBadge("1")
        model.open(older.id)
        try await waitForBadge(nil)
        #expect(model.overview.unread == 1 && model.lookup(routine.id)?.unread == true)
    }
}
