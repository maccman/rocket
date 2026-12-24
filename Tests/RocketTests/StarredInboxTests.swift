import Foundation
import Synchronization
import Testing

@testable import Rocket
@testable import RocketCore

@Test @MainActor func starredInboxSurvivesRelaunchAndKeepsMailboxesIndependent() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let account = "work@example.org"
    let other = Mailbox(email: "home@example.org", cursor: "50")
    let listings = Mutex(0)
    let downloads = Mutex<[String: Int]>([:])
    let total = 207
    let transport = Transport { request in
        let url = try #require(request.url)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let id = url.lastPathComponent
        switch id {
        case "profile": return Data(#"{"emailAddress":"work@example.org","historyId":"51"}"#.utf8)
        case "history": return Data(#"{"historyId":"52"}"#.utf8)
        case "labels": return Data("{}".utf8)
        case "threads":
            if let search = query.first(where: { $0.name == "q" })?.value {
                #expect(search.hasPrefix("{in:inbox in:sent} after:"))
                return Data("{}".utf8)
            }
            let labels = query.filter { $0.name == "labelIds" }.compactMap(\.value)
            let starred = labels.contains("STARRED")
            #expect(labels.contains("INBOX"))
            if starred { listings.withLock { $0 += 1 } }
            let offset = Int(query.first { $0.name == "pageToken" }?.value ?? "") ?? 0
            let limit = try #require(Int(query.first { $0.name == "maxResults" }?.value ?? ""))
            let end = min(offset + limit, total)
            let ids = (offset..<end).map { index in
                // Only the first star overlaps the recent page.
                let prefix = starred && index > 0 ? "old" : "new"
                return ["id": prefix + String(index)]
            }
            var page: [String: Any] = ["threads": ids]
            if end < total { page["nextPageToken"] = String(end) }
            return try JSONSerialization.data(withJSONObject: page)
        default:
            try #require(id.hasPrefix("new") || id.hasPrefix("old"))
            downloads.withLock { $0[id, default: 0] += 1 }
            let star = id.hasPrefix("old") || id == "new0" ? #","STARRED""# : ""
            return Data(
                """
                {"messages":[{"id":"m\(id)","labelIds":["INBOX","UNREAD"\(star)],"internalDate":"1700000000000",
                 "payload":{"headers":[{"name":"From","value":"sender@example.org"},{"name":"Subject","value":"Update \(id)"}]}}]}
                """.utf8)
        }
    }
    let access = AccountAccess(transport: transport)
    let model = Model(folder: folder, access: access)
    model.db = Inbox()
    let box = try await Service(token: "fixture", transport: transport).verifiedMailbox(previous: nil)
    model.db.mailboxes = [other, box]
    func sync(_ model: Model) async throws {
        let current = try #require(model.db.mailbox(for: box.id))
        let batch = try await model.collectMail(current, using: Service(token: "fixture", transport: transport))
        #expect(batch.arrivals.isEmpty)
        model.integrate(batch)
    }
    try await sync(model)
    #expect(model.db.mailbox(for: account)?.importing == true)
    model.save()
    model.stop()
    let restored = Model(folder: folder, access: access)
    defer { restored.stop() }
    for _ in 0..<total where restored.db.mailbox(for: account)?.importing == true {
        try await sync(restored)
    }
    try await sync(restored)
    restored.save()
    let saved = try restored.store.load()
    #expect(saved.mailbox(for: other.id) == other)
    #expect(saved.mailbox(for: box.id)?.importing == false)
    #expect(saved.items.count == total + 19 && saved.items.allSatisfy { $0.mailAccount == account })
    #expect(listings.withLock { $0 } == 3)
    #expect(downloads.withLock { $0.values.allSatisfy { $0 == 1 } })
    restored.chooseScope(.priority)
    #expect(restored.rows.count + restored.priorityRemainder == total)
    #expect(restored.overview.priorityUnread == total && restored.overview.unread == total + 19)
}
