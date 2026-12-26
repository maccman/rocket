import Foundation

struct GmailDelta {
    var cursor: String
    var ids = Set<String>()
    var marked = Set<String>()
    var restored = Set<String>()
    var addedLabels = [String: Set<String>]()
    var arrivals = [String: Set<String>]()
    var sent = [String: Set<String>]()
    var incomingOrder = [String]()
    var edits = [String: [LabelEdit]]()

    struct LabelEdit {
        let message: String
        let labels: [String]
        let add: Bool
    }

    mutating func includeMarkers(_ labels: GmailLabels) {
        var markers = labels.inboxMarkers(at: .now)
        #if os(iOS)
            if let positive = labels.id(named: GmailReview.priority.rawValue) { markers.append(positive) }
        #endif
        for id in markers {
            if let added = addedLabels[id] { marked.formUnion(added) }
        }
    }

    /// History is chronological. Apply label-only changes to complete cached
    /// messages without spending a thread download or a slot in the live batch.
    /// Any ambiguity in a thread falls back to fetching the whole conversation.
    mutating func cachedUpdates(in inbox: Inbox, mailbox: Mailbox, excluding queued: Set<String>) -> [Item] {
        guard !edits.isEmpty else { return [] }
        let markers = Set(mailbox.rocketLabels?.all ?? [])
        let positions = inbox.itemPositions
        var updated = [Item]()
        for (thread, changes) in edits {
            guard !ids.contains(thread), !queued.contains(thread), !restored.contains(thread),
                let position = positions[mailbox.threadID(thread)],
                let item = applying(
                    changes, to: inbox.items[position], markers: markers, mailbox: mailbox, thread: thread)
            else {
                ids.insert(thread)
                continue
            }
            marked.remove(thread)
            updated.append(item)
        }
        return updated
    }

    private func applying(
        _ changes: [LabelEdit], to cached: Item, markers: Set<String>, mailbox: Mailbox, thread: String
    ) -> Item? {
        guard !cached.sample, cached.mailAccount == mailbox.email,
            case .gmail(let id, _, _, _) = cached.destination, id == thread,
            cached.posts.last?.id == cached.revision, cached.posts.last?.mail?.hints?.inbox != nil
        else { return nil }
        var item = cached
        for change in changes {
            guard !change.message.isEmpty, !change.labels.isEmpty,
                let i = item.posts.firstIndex(where: { $0.id == change.message }),
                var hints = item.posts[i].mail?.hints, hints.inbox != nil
            else { return nil }
            for label in change.labels {
                switch label {
                case "INBOX": hints.inbox = change.add
                case "UNREAD": hints.unread = change.add
                case _ where markers.contains(label):
                    var labels = hints.labelIDs ?? []
                    if change.add { labels.insert(label) } else { labels.remove(label) }
                    hints.labelIDs = labels.isEmpty ? nil : labels
                default:
                    // Stars, categories, snoozes, spam and trash can change
                    // derived hints, visibility or the set of readable posts.
                    return nil
                }
            }
            item.posts[i].mail?.hints = hints
        }
        return item
    }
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
        try await readHistory(cursor, known: known, keepPages: false).changes
    }

    func readHistory(_ cursor: String, known: Set<String>, keepPages: Bool) async throws -> GmailHistory {
        var params = ["startHistoryId": cursor, "maxResults": "500"]
        var history = GmailHistory(cursor: cursor, known: known)
        repeat {
            try Task.checkCancellation()
            let data = try await fetch(Self.google + "/history", parameters: params)
            let page = try JSON(data: data)
            if keepPages { history.pages.append(data) }
            try history.read(page)
            params["pageToken"] = page["nextPageToken"].text
        } while params["pageToken"] != ""
        return history
    }
}

/// An addition and its Inbox or Sent label can arrive on different history pages.
/// Match by message ID across the whole response. A split event warrants a fetch,
/// but only an explicit INBOX or SENT addition can confirm a delivery.
struct GmailHistory {
    let known: Set<String>
    var pages = [Data]()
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
            for change in event["labelsAdded"].items { try editLabels(change, add: true) }
            for change in event["labelsRemoved"].items { try editLabels(change, add: false) }
            for change in event["messagesDeleted"].items {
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
            result.incomingOrder.append(id)
        }
    }

    private mutating func editLabels(_ change: JSON, add: Bool) throws {
        let message = change["message"]
        let id = try message.required("threadId")
        let added = change["labelIds"].items.map(\.text)
        if known.contains(id) {
            result.edits[id, default: []].append(.init(message: message["id"].text, labels: added, add: add))
        }
        guard add else { return }
        for label in added where GmailLabels.isCustom(label) {
            result.addedLabels[label, default: []].insert(id)
        }
        let labels = message["labelIds"].items.map(\.text) + added
        if labels.contains("INBOX") || labels.contains("SENT") {
            labeledMessages[message["id"].text] = id
        }
        guard !known.contains(id) else { return }
        if added.contains("INBOX"), !message["id"].text.isEmpty {
            // A second installation might never have seen the archived thread.
            // Fetch the current labels before putting it in Inbox, without
            // manufacturing a delivery from a Move to Inbox event.
            result.restored.insert(id)
        } else if added.contains("STARRED") || (added.contains("INBOX") && labels.contains("STARRED")) {
            // A star can be the only event for an older conversation.
            // The full thread determines whether it's still in Inbox.
            result.marked.insert(id)
        }
    }
}
