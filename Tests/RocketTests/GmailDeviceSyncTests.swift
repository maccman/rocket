import Foundation
import Testing

@testable import Rocket
@testable import RocketCore

@Test @MainActor func linkedGmailDiscussionsShareOneReadIndicatorAcrossLabelChanges() async throws {
    try await withInbox { model in
        var db = linkedInbox()
        for i in db.items.indices {
            db.items[i].unread = true
            db.items[i].posts[0].mail?.hints = MailHints(
                promoted: false, list: false, automated: false, important: false, inbox: true, unread: true)
        }
        model.db = db
        var root = db.items[0]
        var child = db.items[1]
        try #require(model.conversations.parent[child.id] == root.id)
        root.posts[0].mail?.hints?.unread = false
        model.mergeMail([root], arrivals: [])
        #expect(model.lookup(root.id)?.unread == true)
        child.posts[0].mail?.hints?.unread = false
        model.mergeMail([child], arrivals: [])
        #expect(model.lookup(root.id)?.unread == false && model.overview.unread == 0)
        child.posts[0].mail?.hints?.unread = true
        model.mergeMail([child], arrivals: [])
        #expect(model.lookup(root.id)?.unread == true && model.overview.unread == 1)
        #expect(model.db.pendingGmailChanges == nil)
    }
}

/// Two independent installations share only the responses from this mailbox.
/// The history cursor advances on each change, including our own write echoes.
private actor SharedGmail {
    nonisolated let email = "owner@example.org"
    private let start = Int(Date.now.timeIntervalSince1970 - 60) * 1000
    private var messages: [Set<String>] = [["INBOX", "UNREAD", "Label_Billing"]]
    private var labels = ["Label_Billing": "Billing"]
    private var history = [[String: Any]]()
    private var beyondFirstPage = false
    private var simultaneousCreation = false
    private(set) var writes = 0
    private var cursor: String { String(history.count + 1) }

    nonisolated var access: AccountAccess {
        AccountAccess(
            read: { _, _ in Credential(token: "test", scopes: [GoogleAccess.mail]) },
            transport: Transport { try await self.fetch($0) })
    }

    private func message(_ i: Int) -> [String: Any] {
        [
            "id": "m\(i)", "threadId": "project", "internalDate": String(start + i), "labelIds": Array(messages[i]),
            "payload": [
                "headers": [["name": "From", "value": "sam@example.org"], ["name": "Subject", "value": "Project"]]
            ],
        ]
    }

    func reply() {
        messages.append(["INBOX", "UNREAD"])
        history.append(["messagesAdded": [["message": message(messages.count - 1)]]])
    }

    func moveBeyondFirstPage() { beyondFirstPage = true }
    func raceLabelCreation() { simultaneousCreation = true }

    func set(_ label: String, on i: Int = 0, add: Bool) {
        if add { messages[i].insert(label) } else { messages[i].remove(label) }
        history.append([add ? "labelsAdded" : "labelsRemoved": [["message": message(i), "labelIds": [label]]]])
    }

    func labels(on index: Int) -> Set<String> { Set(messages[index].map { labels[$0] ?? $0 }) }

    private func fetch(_ request: URLRequest) throws -> Data {
        let url = try #require(request.url)
        #expect(url.host == "gmail.googleapis.com")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test")
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func json(_ value: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: value) }
        switch url.lastPathComponent {
        case "profile": return try json(["emailAddress": email, "historyId": cursor])
        case "history":
            let from = try #require(Int(query.first { $0.name == "startHistoryId" }?.value ?? ""))
            return try json(["historyId": cursor, "history": Array(history.dropFirst(from - 1))])
        case "threads":
            let filters = query.filter { $0.name == "labelIds" }.compactMap(\.value)
            if beyondFirstPage && filters == ["INBOX"] { return try json([:]) }
            let found = !filters.isEmpty && filters.allSatisfy { id in messages.contains { $0.contains(id) } }
            return try json(["threads": found ? [["id": "project"]] : []])
        case "project": return try json(["id": "project", "messages": messages.indices.map(message)])
        case let id
        where request.httpMethod == "GET" && url.deletingLastPathComponent().lastPathComponent == "messages":
            let i = try #require(messages.indices.first { "m\($0)" == id })
            #expect(query.contains(URLQueryItem(name: "format", value: "minimal")))
            return try json(["labelIds": Array(messages[i])])
        case "labels" where request.httpMethod == "GET":
            return try json(["labels": labels.map { ["name": $0.value, "id": $0.key, "type": "user"] }])
        case "labels":
            let body = try JSONDecoder().decode([String: String].self, from: #require(request.httpBody))
            let name = try #require(body["name"])
            #expect(!labels.values.contains(name))
            #expect(body == ["name": name, "labelListVisibility": "labelHide", "messageListVisibility": "hide"])
            let id = "Label_\(labels.count)"
            labels[id] = name
            if simultaneousCreation {
                simultaneousCreation = false
                throw Problem("Label already created on another device.")
            }
            return try json(["id": id, "name": name, "type": "user"])
        case "modify", "batchModify":
            writes += 1
            #expect(request.httpMethod == "POST" && url.path.contains("/messages/"))
            let body = try JSONDecoder().decode([String: [String]].self, from: #require(request.httpBody))
            let ids = body["ids"] ?? [url.deletingLastPathComponent().lastPathComponent]
            for id in ids {
                let i = try #require(messages.indices.first { "m\($0)" == id })
                for key in ["addLabelIds", "removeLabelIds"] {
                    for label in body[key] ?? [] {
                        #expect(label == "INBOX" || label == "UNREAD" || labels[label]?.hasPrefix("Rocket/") == true)
                        set(label, on: i, add: key == "addLabelIds")
                    }
                }
            }
            return Data()
        default: throw Problem("Unexpected Gmail request to \(url.path)")
        }
    }

    @MainActor func connect(_ model: Model) async throws -> Item {
        model.db = Inbox()
        var box = Mailbox(email: email, cursor: await cursor)
        box.needsInitialPage = true
        model.db.mailboxes = [box]
        return try await sync(model)
    }

    @MainActor @discardableResult func sync(_ model: Model) async throws -> Item {
        model.refresh(manual: true)
        try await waitForSync(model)
        try #require(model.issues.isEmpty && model.db.items.count == 1)
        return model.db.items[0]
    }
}

@Test @MainActor func gmailSnoozeRoundTripsAcrossDevicesAndLeavesGmailInboxIntact() async throws {
    let gmail = SharedGmail()
    let tomorrow = Date(timeIntervalSince1970: ceil(Date.now.timeIntervalSince1970) + 86400)
    let later = tomorrow.addingTimeInterval(3600)
    let original: Set<String> = ["INBOX", "UNREAD", "Billing", "STARRED", "Rocket/Pinned"]
    await gmail.set("STARRED", add: true)
    try await withInbox(access: gmail.access) { phone in
        let item = try await gmail.connect(phone)
        phone.togglePin(item)
        try await waitForSync(phone)
        await gmail.raceLabelCreation()
        phone.snooze(item, until: tomorrow.addingTimeInterval(-0.25))
        try await waitForSync(phone)
        #expect(phone.lookup(item.id)?.wake == tomorrow && phone.badgeUnread == 0)
        #expect(await gmail.labels(on: 0) == original.union([GmailLabels.snoozeName(tomorrow)]))
        try await withInbox(access: gmail.access) { mac in
            let copy = try await gmail.connect(mac)
            #expect(copy.wake == tomorrow && copy.bucket == .later && copy.pinned == true)
            #expect(mac.rows.isEmpty && mac.badgeUnread == 0 && mac.db.pendingGmailChanges == nil)
            mac.snooze(copy, until: later)
            try await waitForSync(mac)
            #expect(await gmail.labels(on: 0) == original.union([GmailLabels.snoozeName(later)]))
            #expect(try await gmail.sync(phone).wake == later)
            mac.undo()
            try await waitForSync(mac)
            #expect(try await gmail.sync(phone).wake == tomorrow)
            #expect(await gmail.labels(on: 0) == original.union([GmailLabels.snoozeName(tomorrow)]))

            await gmail.reply()
            let reply = try await gmail.sync(phone)
            #expect(reply.revision == "m1" && reply.bucket == .later && reply.wake == tomorrow && !reply.unread)
            #expect(await gmail.labels(on: 1) == ["INBOX", "UNREAD"])
            phone.move(reply, to: .needs)
            try await waitForSync(phone)
            let returned = try await gmail.sync(mac)
            #expect(returned.inInbox && returned.unread && returned.wake == nil && returned.pinned == true)
            #expect(await gmail.labels(on: 0) == original)
            #expect(await gmail.writes == 5)
        }
    }
}

@Test @MainActor func activeSnoozesImportBeyondFirstPageAndWakeOfflineWithoutWritingGmail() async throws {
    let gmail = SharedGmail()
    let deadline = Date(timeIntervalSince1970: ceil(Date.now.timeIntervalSince1970) + 600)
    try await withInbox(access: gmail.access) { phone in
        let item = try await gmail.connect(phone)
        phone.snooze(item, until: deadline)
        try await waitForSync(phone)
        await gmail.moveBeyondFirstPage()
        try await withInbox(access: gmail.access) { mac in
            let copy = try await gmail.connect(mac)
            #expect(copy.initialGmailImport == true && copy.confirmedArrival != true)
            #expect(copy.bucket == .later && copy.wake == deadline)
            for model in [phone, mac] {
                model.toggleSync(try #require(model.db.connections.first))
                #expect(model.nextRefresh == deadline)
                model.db.wakeDue(deadline.addingTimeInterval(-0.01))
                #expect(model.db.items[0].bucket == .later)
                model.db.wakeDue(deadline)
                #expect(model.db.items[0].inInbox && model.db.items[0].unread && model.nextRefresh == nil)
                #expect(model.db.pendingGmailChanges?.isEmpty != false)
            }
            #expect(await gmail.writes == 1)
        }
    }
}

@Test @MainActor func snoozeQueueCoalescesOfflineAndGmailArchiveWinsOverTheWakeTime() async throws {
    let gmail = SharedGmail()
    try await withInbox(access: gmail.access) { phone in
        let item = try await gmail.connect(phone)
        let box = try #require(phone.db.connections.first)
        phone.toggleSync(box)
        let first = Date.now.addingTimeInterval(300)
        let second = Date(timeIntervalSince1970: ceil(first.timeIntervalSince1970) + 1800)
        phone.snooze(item, until: first)
        phone.undo()
        #expect(phone.db.pendingGmailChanges?.isEmpty == true)
        phone.snooze(item, until: first)
        phone.snooze(try #require(phone.lookup(item.id)), until: second)
        try phone.store.save(phone.db)
        phone.db = try phone.store.load()
        #expect(phone.db.pendingGmailChanges?.map(\.wake) == [second])
        #expect(await gmail.writes == 0)
        phone.toggleSync(box)
        try await waitForSync(phone)
        #expect(await gmail.writes == 1)
        #expect(await gmail.labels(on: 0) == ["INBOX", "UNREAD", "Billing", GmailLabels.snoozeName(second)])
        await gmail.set("INBOX", add: false)
        let archived = try await gmail.sync(phone)
        #expect(archived.bucket == .closed && archived.wake == nil && archived.archivedGmailIDs == ["m0"])
        phone.db.wakeDue(second)
        #expect(phone.db.items[0].bucket == .closed && phone.db.pendingGmailChanges?.isEmpty == true)
        #expect(await gmail.writes == 1)
    }
}

@Test @MainActor func existingGmailMarkersReachANewInstallationBeyondTheFirstPage() async throws {
    let gmail = SharedGmail()
    try await withInbox(access: gmail.access) { phone in
        let item = try await gmail.connect(phone)
        await gmail.raceLabelCreation()
        phone.correctPriority(item, to: true)
        phone.togglePin(item)
        try await waitForSync(phone)
        try #require(phone.issues.isEmpty)
        #expect(await gmail.labels(on: 0) == ["INBOX", "UNREAD", "Billing", "Rocket/Pinned", "Rocket/Priority"])
        await gmail.moveBeyondFirstPage()
        try await withInbox(access: gmail.access) { mac in
            let copy = try await gmail.connect(mac)
            #expect(copy.pinned == true && copy.priorityOverride == true)
            #expect(copy.initialGmailImport == true && copy.confirmedArrival != true)
            #expect(copy.posts.first?.mail?.hints?.labelIDs?.count == 2 && copy.tags == nil)
            #expect(mac.db.priorityCorrections == nil && mac.db.pendingGmailChanges == nil)
            phone.undo()
            try await waitForSync(phone)
            let unpinned = try await gmail.sync(mac)
            #expect(unpinned.pinned == nil && unpinned.priorityOverride == true)
            phone.undo()
            try await waitForSync(phone)
            let reset = try await gmail.sync(mac)
            #expect(reset.priorityOverride == nil && mac.rows.isEmpty)
            #expect(await gmail.labels(on: 0) == ["INBOX", "UNREAD", "Billing"])
        }
    }
}

@Test @MainActor func offlineChoicesApplyToTheReviewedMessageWhileNewMailAndStarsSurvive() async throws {
    let gmail = SharedGmail()
    try await withInbox(access: gmail.access) { phone in
        let first = try await gmail.connect(phone)
        let box = try #require(phone.db.mailboxes.first)
        phone.toggleSync(box.id)
        phone.open(first.id)
        phone.correctPriority(first, to: true)
        phone.togglePin(first)
        #expect(phone.db.pendingGmailChanges?.count == 3 && phone.syncing.isEmpty)
        #expect(await gmail.writes == 0)
        await gmail.set("STARRED", add: true)
        await gmail.reply()
        phone.toggleSync(box.id)
        try await waitForSync(phone)
        let reply = try await gmail.sync(phone)
        #expect(reply.pinned == true && reply.priorityOverride == nil && reply.hasGmailStar)
        #expect(reply.unread && reply.gmailUnreadIDs == ["m1"])
        #expect(await gmail.labels(on: 0) == ["INBOX", "Billing", "STARRED", "Rocket/Pinned", "Rocket/Priority"])
        #expect(await gmail.labels(on: 1) == ["INBOX", "UNREAD"])
        #expect(phone.db.pendingGmailChanges?.isEmpty == true)
        phone.togglePin(reply)
        try await waitForSync(phone)
        await gmail.set("STARRED", add: false)
        let unstarred = try await gmail.sync(phone)
        #expect(unstarred.pinned == nil && !unstarred.hasGmailStar && unstarred.priorityOverride == nil)
    }
}

@Test @MainActor func movingToTrashWithdrawsTheCachedConversationAndRestoringItKeepsPrivateWork() async throws {
    let gmail = SharedGmail()
    try await withInbox(access: gmail.access) { model in
        let item = try await gmail.connect(model)
        model.edit(item.id) { $0.draft = "Unsent" }
        await gmail.set("INBOX", add: false)
        await gmail.set("TRASH", add: true)
        let removed = try await gmail.sync(model)
        #expect(removed.historyOnly == true && !removed.inInbox && removed.draft == "Unsent")
        #expect(model.overview.unread == 0 && removed.gmailUnreadIDs.isEmpty)
        await gmail.set("TRASH", add: false)
        await gmail.set("INBOX", add: true)
        let restored = try await gmail.sync(model)
        #expect(restored.inInbox && restored.unread && restored.draft == "Unsent")
        #expect(restored.confirmedArrival != true && model.db.pendingGmailChanges == nil)
        #expect(await gmail.writes == 0)
    }
}

@Test @MainActor func twoInstallationsShareArchiveReadAndManualPriorityThroughGmail() async throws {
    let gmail = SharedGmail()
    try await withInbox(access: gmail.access) { phone in
        try await withInbox(access: gmail.access) { mac in
            let first = try await gmail.connect(phone)
            let second = try await gmail.connect(mac)
            #expect(first.id != second.id && first.unread && second.unread)
            #expect(phone.rows.isEmpty && mac.rows.isEmpty)
            #expect(await gmail.writes == 0)
            mac.edit(second.id) {
                $0.notes = [Post("You", "Do not share")]
                $0.tags = ["agent-local"]
                $0.draft = "Private"
            }

            phone.open(first.id)
            try await waitForSync(phone)
            let read = try await gmail.sync(mac)
            #expect(!read.unread && mac.overview.unread == 0)
            mac.toggleRead(read)
            try await waitForSync(mac)
            let unread = try await gmail.sync(phone)
            #expect(unread.unread && phone.overview.unread == 1)
            mac.undo()
            try await waitForSync(mac)
            #expect(try await !gmail.sync(phone).unread)

            phone.correctPriority(first, to: true)
            try await waitForSync(phone)
            let promoted = try await gmail.sync(mac)
            #expect(promoted.priorityOverride == true && mac.db.priorityCorrections == nil)
            mac.correctPriority(promoted, to: false)
            try await waitForSync(mac)
            let demoted = try await gmail.sync(phone)
            #expect(demoted.priorityOverride == false && phone.rows.isEmpty)
            #expect(await gmail.labels(on: 0) == ["INBOX", "Billing", "Rocket/Not Priority"])

            phone.togglePin(demoted)
            try await waitForSync(phone)
            let pinned = try await gmail.sync(mac)
            #expect(pinned.pinned == true && mac.rows.map(\.id) == [second.id])
            await gmail.reply()
            let reply = try await gmail.sync(mac)
            #expect(reply.pinned == true && reply.priorityOverride == nil && reply.unread)
            #expect(reply.revision == "m1" && mac.badgeUnread == 1)
            mac.move(reply, to: .closed)
            try await waitForSync(mac)
            let archived = try await gmail.sync(phone)
            #expect(archived.bucket == .closed && phone.badgeUnread == 0 && phone.rows.isEmpty)
            #expect(archived.draft.isEmpty && archived.notes.isEmpty && archived.tags == nil)
            #expect(await gmail.labels(on: 1) == ["UNREAD"])
            #expect(await gmail.labels(on: 0) == ["Billing", "Rocket/Not Priority"])

            phone.move(archived, to: .needs)
            try await waitForSync(phone)
            let reopened = try await gmail.sync(mac)
            #expect(reopened.inInbox && reopened.priorityOverride == nil && reopened.pinned == nil)
            #expect(reopened.tags == ["agent-local"] && reopened.notes.count == 1 && reopened.draft == "Private")
            let writes = await gmail.writes
            try await gmail.sync(mac)
            try await gmail.sync(phone)
            #expect(await gmail.writes == writes)
            #expect(mac.overview == phone.overview)
        }
    }
}

@Test @MainActor func gmailPrioritySharingIsAutomaticAndTargetsOnlyTheReviewedRevision() async throws {
    let gmail = SharedGmail()
    try await withInbox(access: gmail.access) { mac in
        let first = try await gmail.connect(mac)
        let box = try #require(mac.db.mailboxes.first)
        @MainActor func review(_ item: Item, priority: Bool) throws {
            mac.db.preferences.selectTriage(.api)
            mac.db.preferences.triageSources = [.gmail]
            defer { mac.db.preferences.triageSources = nil }
            let input = try #require(mac.db.candidate(item))
            let result = InboxDecision(
                attention: .information, category: .review, confidence: 0.9, categoryConfidence: 0.9,
                signals: MailSignals(request: 0, response: 0, priority: priority ? 0.9 : 0.1))
            let applied = mac.db.apply(result, for: input)
            #expect(applied)
        }
        try review(first, priority: true)
        #expect(await gmail.writes == 0)
        #expect(mac.readyToShare == [box.id])
        try #require(mac.save())
        #expect(try mac.writer.load().hasReviewsToShare(box.id))
        await mac.sharePendingReviews()
        try await waitForSync(mac)
        #expect(!mac.db.hasReviewsToShare(box.id) && mac.sharingIssues.isEmpty)
        #expect(await gmail.labels(on: 0) == ["Billing", "INBOX", "UNREAD", "Rocket/Auto Priority"])
        let echo = try await gmail.sync(mac)
        #expect(echo.priorityOverride == nil && echo.sharedPriority == nil && echo.decision != nil)
        #expect(mac.db.priorityCorrections == nil && mac.db.pendingGmailChanges == nil)
        await gmail.reply()
        let next = try await gmail.sync(mac)
        #expect(next.revision == "m1" && next.mailSignals == nil)
        #expect(await gmail.labels(on: 1) == ["INBOX", "UNREAD"])
        try review(next, priority: false)
        #expect(mac.readyToShare == [box.id])
        mac.db.preferences.refreshSchedule = .minutes(0)
        #expect(mac.readyToShare.isEmpty)
        try await gmail.sync(mac)
        #expect(await gmail.labels(on: 1) == ["INBOX", "UNREAD", "Rocket/Auto Other"])
        #expect(await gmail.labels(on: 0) == ["Billing", "INBOX", "UNREAD", "Rocket/Auto Priority"])
        try await gmail.sync(mac)
        #expect(await gmail.writes == 2)

        await gmail.reply()
        try review(try await gmail.sync(mac), priority: true)
        #expect(mac.db.hasReviewsToShare(box.id))
        mac.toggleSync(box.id)
        try await gmail.sync(mac)
        #expect(mac.db.hasReviewsToShare(box.id) && mac.readyToShare.isEmpty)
        #expect(await gmail.labels(on: 2) == ["INBOX", "UNREAD"])
        #expect(await gmail.writes == 2)
        mac.toggleSync(box.id)
        try await waitForSync(mac)
        #expect(!mac.db.hasReviewsToShare(box.id))
        #expect(await gmail.labels(on: 2) == ["INBOX", "UNREAD", "Rocket/Auto Priority"])
        #expect(await gmail.writes == 3)
    }
}
