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
