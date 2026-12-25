import Foundation

struct GmailDelta {
    var cursor: String
    var ids = Set<String>()
    var marked = Set<String>()
    var restored = Set<String>()
    var addedLabels = [String: Set<String>]()
    var arrivals = [String: Set<String>]()
    var sent = [String: Set<String>]()
}

extension Service {
    func recentInbox() async throws -> Set<String> {
        let page = try await request(
            Self.google + "/threads", parameters: ["labelIds": "INBOX", "maxResults": String(Self.initialInboxSize)])
        return try Set(page["threads"].items.prefix(Self.initialInboxSize).map { try $0.required("id") })
    }

    func listThreads(labels: [String] = [], window: DateInterval? = nil) async throws -> [String] {
        try await threadListing(labels: labels, window: window).map(\.id)
    }

    private func threadListing(labels: [String], window: DateInterval?) async throws -> [(id: String, history: UInt64?)]
    {
        let filters = labels.map { URLQueryItem(name: "labelIds", value: $0) }
        var params = ["maxResults": labels.isEmpty ? "500" : "100", "fields": "threads(id,historyId),nextPageToken"]
        if let window {
            // The recent snapshot can include mail from the same second as
            // the profile cursor. Include that second in Gmail's exclusive bound.
            let end = window.end.timeIntervalSince1970
            let before = labels.isEmpty ? ceil(end) : end
            let dates = "after:\(Int(window.start.timeIntervalSince1970)) before:\(Int(before))"
            params["q"] = labels.isEmpty ? "{in:inbox in:sent} " + dates : dates
        }
        var threads: [(String, UInt64?)] = []
        repeat {
            try Task.checkCancellation()
            let page = try await request(Self.google + "/threads", parameters: params, additionalQuery: filters)
            for entry in page["threads"].items {
                threads.append((try entry.required("id"), UInt64(entry["historyId"].text)))
            }
            params["pageToken"] = page["nextPageToken"].text
        } while params["pageToken"] != ""
        return threads
    }

    /// A history gap can hide both new deliveries and removals. Compare a
    /// lightweight recent listing with the local inbox. Verify missing rows
    /// by fetching the thread, never by assuming absence proves an archive.
    func recoverInbox(_ previous: Mailbox, in inbox: Inbox, until end: Date) async throws -> Set<String> {
        let window = DateInterval(start: end.addingTimeInterval(-30 * 86400), end: end)
        var visible = Set(
            inbox.items.compactMap { item -> String? in
                let snoozed = (item.bucket == .later || item.reason == "Snooze ended") && item.gmailWake != nil
                guard item.mailAccount == previous.email, item.inInbox || snoozed,
                    window.contains(item.date) || item.hasGmailStar || item.pinned == true
                        || item.priorityOverride != nil || snoozed,
                    case .gmail(let id, _, _, _) = item.destination
                else { return nil }
                return id
            })
        let cursor = UInt64(previous.cursor)
        var refresh = Set<String>()
        for thread in try await threadListing(labels: ["INBOX"], window: window) {
            if visible.remove(thread.id) != nil, let cursor, let history = thread.history, history <= cursor {
                continue
            }
            refresh.insert(thread.id)
        }
        return refresh.union(visible)
    }

    func changes(_ cursor: String, known: Set<String>) async throws -> GmailDelta {
        var params = ["startHistoryId": cursor, "maxResults": "500"]
        var history = GmailHistory(cursor: cursor, known: known)
        repeat {
            try Task.checkCancellation()
            let page = try await request(Self.google + "/history", parameters: params)
            try history.read(page)
            params["pageToken"] = page["nextPageToken"].text
        } while params["pageToken"] != ""
        return history.changes
    }
}

/// An addition and its Inbox or Sent label can arrive on different history pages.
/// Match by message ID across the whole response. A split event warrants a fetch,
/// but only an explicit INBOX or SENT addition can confirm a delivery.
private struct GmailHistory {
    let known: Set<String>
    private var result: GmailDelta
    private var addedMessages = Set<String>()
    private var labeledMessages = [String: String]()

    init(cursor: String, known: Set<String>) {
        self.known = known
        result = GmailDelta(cursor: cursor)
    }

    var changes: GmailDelta {
        var changes = result
        changes.ids.formUnion(addedMessages.compactMap { labeledMessages[$0] })
        return changes
    }

    mutating func read(_ page: JSON) throws {
        for event in page["history"].items {
            for change in event["messagesAdded"].items { try addMessage(change["message"]) }
            for change in event["labelsAdded"].items { try addLabels(change) }
            for change in event["labelsRemoved"].items + event["messagesDeleted"].items {
                let id = try change["message"].required("threadId")
                if known.contains(id) { result.ids.insert(id) }
            }
        }
        result.cursor = try page.required("historyId")
    }

    private mutating func addMessage(_ message: JSON) throws {
        let id = try message.required("threadId")
        let labels = message["labelIds"].items.map(\.text)
        for label in labels where GmailLabels.isCustom(label) {
            result.addedLabels[label, default: []].insert(id)
        }
        let messageID = message["id"].text
        if labels.isEmpty || known.contains(id) || labels.contains("INBOX") || labels.contains("SENT") {
            result.ids.insert(id)
        } else if !messageID.isEmpty {
            addedMessages.insert(messageID)
        }
        guard !messageID.isEmpty else { return }
        if labels.contains("SENT") {
            result.sent[id, default: []].insert(messageID)
        } else if labels.contains("INBOX") {
            result.arrivals[id, default: []].insert(messageID)
        }
    }

    private mutating func addLabels(_ change: JSON) throws {
        let message = change["message"]
        let id = try message.required("threadId")
        let added = change["labelIds"].items.map(\.text)
        for label in added where GmailLabels.isCustom(label) {
            result.addedLabels[label, default: []].insert(id)
        }
        let labels = message["labelIds"].items.map(\.text) + added
        if known.contains(id) {
            result.ids.insert(id)
        } else if added.contains("INBOX"), !message["id"].text.isEmpty {
            // A second installation might never have seen the archived thread.
            // Fetch the current labels before putting it in Inbox, without
            // manufacturing a delivery from a Move to Inbox event.
            result.restored.insert(id)
        } else if added.contains("STARRED") || (added.contains("INBOX") && labels.contains("STARRED")) {
            // A star can be the only event for an older conversation.
            // The full thread determines whether it's still in Inbox.
            result.marked.insert(id)
        }
        if labels.contains("INBOX") || labels.contains("SENT") {
            labeledMessages[message["id"].text] = id
        }
    }
}
