import AppKit
import SwiftUI
import Testing
import UserNotifications

@testable import Rocket
@testable import RocketCore

@MainActor final class MailNotificationRecorder {
    var allowed = true
    var authorizations = 0
    var posted = [UNNotificationRequest]()
    var removed = [String]()

    init(_ model: Model) {
        model.mailNotifications = MailNotifications(
            model: model,
            authorize: {
                self.authorizations += 1
                return self.allowed
            },
            post: { self.posted.append($0) },
            remove: { self.removed += $0 })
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
        "internalDate": "1700000000000",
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
        model.openMailNotification(next.id)
        #expect(model.item?.id == next.id && model.composing == nil)
        #expect(try model.writer.load().replyDraft(for: original) == draft)
        #expect(model.db.replyDraft(for: next) == nil && model.delivery == nil)
    }
}

@Test @MainActor func dockCountsRealUnreadRootsAndOnlyEnabledAgentReports() async throws {
    try await withInbox { model in
        #expect(model.overview.unread > 0 && model.overview.dockUnread == 0)
        #expect(!model.canNotifyAboutMail)
        model.db = linkedInbox()
        let root = model.db.items[0]
        let report = try AgentNotice.parse(["notify", "Ready", "Done"]) { Data() }.item()
        model.db.receive([report])
        model.route = Route(page: .search, query: "unrelated")
        #expect(model.overview.dockUnread == 2)
        model.showsAgentNotifications = false
        #expect(model.overview.dockUnread == 1)
        model.open(root.id)
        #expect(model.overview.dockUnread == 0)
        model.toggleRead(try #require(model.item))
        #expect(model.overview.dockUnread == 1)
        model.move(try #require(model.item), to: .closed)
        #expect(model.overview.dockUnread == 0)
        model.undo()
        #expect(model.overview.dockUnread == 1)
        model.showsAgentNotifications = true
        #expect(model.overview.dockUnread == 2)
        model.db.removeConnection(model.db.mailboxes[0].id)
        #expect(model.overview.dockUnread == 1)
    }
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
        #expect(model.overview.dockUnread == 1 && center.authorizations == 0)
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
        model.mailNotifications?.removeRead()
        #expect(model.item?.id == item.id && model.overview.dockUnread == 0)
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
        model.snooze(history, until: .distantFuture)
        let reply = try mail(box, thread: "history", revision: "reply")
        model.mergeMail([reply], arrivals: [reply.id])
        await center.finish(model)
        #expect(center.posted.isEmpty && center.authorizations == 0)
        #expect(model.lookup(reply.id)?.bucket == .later && model.lookup(hidden.id)?.bucket == .hidden)
        #expect(model.overview.dockUnread == 2)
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
        #expect(center.posted.isEmpty && model.overview.dockUnread == 1 && model.error == nil)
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
        #expect(center.authorizations == 3)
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

@Test @MainActor func linkedTeamArrivalAlertsAndOpensTheVisibleParent() async throws {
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
        model.mergeMail([child], arrivals: [child.id])
        await center.finish(model)
        #expect(model.overview.dockUnread == 1)
        #expect(center.posted.map(\.identifier) == [root.id])
        model.route = Route(page: .archive, filters: InboxFilters(source: .local))
        model.openMailNotification(root.id)
        #expect(model.item?.id == root.id && model.route.page == .inbox)
        #expect(model.overview.dockUnread == 0)
    }
}

@Test @MainActor func liveDockBadgeFollowsTheInboxAcrossAccounts() async throws {
    _ = NSApplication.shared
    try await withInbox { model in
        let notifications = MailNotificationRecorder(model)
        model.db = Inbox()
        model.db.preferences.refreshSchedule = .minutes(0)
        model.db.preferences.useMacPhotos = false
        model.automaticSummaries = false
        let tile = NSApp.dockTile
        let previous = tile.badgeLabel
        let window = ComposerWindow(hosting: RootView(model: model).environment(model.photos))
        defer {
            window.close()
            tile.badgeLabel = previous
        }
        @MainActor func waitForBadge(_ expected: String?) async throws {
            for _ in 0..<80 where tile.badgeLabel != expected {
                try await Task.sleep(for: .milliseconds(25))
            }
            try #require(tile.badgeLabel == expected)
        }
        try await Task.sleep(for: .milliseconds(80))
        #expect(notifications.authorizations == 0)
        let first = Mailbox(email: "home@example.org", cursor: "1")
        let second = Mailbox(email: "work@example.org", cursor: "2")
        model.db.mailboxes = [first, second]
        let a = try mail(first)
        let b = try mail(second)
        model.mergeMail([a], initial: true)
        try await waitForBadge("1")
        #expect(notifications.authorizations == 1 && notifications.posted.isEmpty)
        model.mergeMail([b], arrivals: [b.id])
        await notifications.finish(model)
        try await waitForBadge("2")
        #expect(notifications.posted.map(\.identifier) == [b.id])
        model.filterMailbox(first.email)
        model.openMailNotification(b.id)
        let older = try mail(first, thread: "older", revision: "old")
        model.mergeMail([older], initial: true)
        for _ in 0..<80 where notifications.removed.isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(tile.badgeLabel == "2")
        #expect(model.item?.mailAccount == second.email && notifications.removed == [b.id])
        model.open(a.id)
        try await waitForBadge("1")
        model.open(older.id)
        try await waitForBadge(nil)
    }
}
