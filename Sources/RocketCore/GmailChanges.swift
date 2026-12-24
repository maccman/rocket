import Foundation

/// A user action targets a single Gmail field on messages the user saw.
/// nil is the absence of an explicit Priority choice.
package struct GmailChange: Codable, Sendable, Equatable {
    enum Field: String, Codable, Sendable { case inbox, unread, pin, priority }

    package let connection: Connection
    package let itemID: String
    package let messages: [String]
    let field: Field
    var previous: Bool?
    let value: Bool?
    // A missing response doesn't prove Gmail left the labels alone.
    package var attempted = false

    package var reversed: Self {
        Self(
            connection: connection, itemID: itemID, messages: messages, field: field,
            previous: value, value: previous, attempted: attempted)
    }

    package var archiving: Bool { field == .inbox && value == false }

    var marker: RocketLabel? {
        switch field {
        case .pin: value == true ? .pinned : nil
        case .priority: value.map { $0 ? .priority : .notPriority }
        case .inbox, .unread: nil
        }
    }

    func ids(in labels: GmailLabels) -> (add: [String], remove: [String]) {
        switch field {
        case .inbox, .unread:
            let id = field == .inbox ? "INBOX" : "UNREAD"
            return value == true ? ([id], []) : ([], [id])
        case .pin, .priority:
            let group: [RocketLabel] = field == .pin ? [.pinned] : [.priority, .notPriority]
            return (
                group.filter { $0 == marker }.compactMap { labels[$0] },
                group.filter { $0 != marker }.compactMap { labels[$0] }
            )
        }
    }
}

// Decode queued moves from versions that only wrote INBOX. Never encode
// another kind of label change as an archive that an old build could replay.
struct GmailArchiveChange: Codable, Sendable {
    let connection: Connection
    let itemID: String
    let messages: [String]
    let archived: Bool
    let attempted: Bool

    var change: GmailChange {
        GmailChange(
            connection: connection, itemID: itemID, messages: messages, field: .inbox,
            previous: archived, value: !archived, attempted: attempted)
    }
}

extension Inbox {
    private func gmailChange(
        for item: Item, field: GmailChange.Field, messages: [String], from previous: Bool?, to value: Bool?
    ) -> GmailChange? {
        guard !messages.isEmpty, item.source == .gmail, case .gmail(let thread, _, _, _) = item.destination,
            let box = mailbox(for: item.mailAccount), box.threadID(thread) == item.id
        else { return nil }
        return GmailChange(
            connection: box.id, itemID: item.id, messages: messages, field: field,
            previous: previous, value: value)
    }

    package func gmailArchiveChange(for item: Item, to bucket: Bucket) -> GmailChange? {
        let messages: [String]
        if bucket == .closed, item.bucket != .closed {
            // Downloads predating INBOX hints can still archive received messages.
            let pending = pendingLabels(for: item, field: .inbox)
            messages = item.posts.compactMap { post in
                (pending[post.id] ?? post.mail?.hints?.inbox ?? !post.mine) ? post.id : nil
            }
        } else if !item.inInbox, [.needs, .inbox, .active].contains(bucket) {
            if let archived = item.archivedGmailIDs {
                messages = archived
            } else {
                // An archived Search result may never have been in this
                // device's Inbox. Restore just the latest received message.
                guard item.posts.allSatisfy({ $0.mail?.hints?.inbox == false }),
                    let last = item.posts.last(where: { !$0.mine })
                else { return nil }
                messages = [last.id]
            }
        } else {
            return nil
        }
        return gmailChange(for: item, field: .inbox, messages: messages, from: bucket == .closed, to: bucket != .closed)
    }

    func pendingLabels(for item: Item, field: GmailChange.Field) -> [String: Bool] {
        var result = [String: Bool]()
        for change in pendingGmailChanges ?? [] where change.itemID == item.id && change.field == field {
            for id in change.messages { result[id] = change.value }
        }
        return result
    }

    package func gmailUnreadIDs(for item: Item) -> [String] {
        let pending = pendingLabels(for: item, field: .unread)
        return item.posts.compactMap { post in
            !post.mine && (pending[post.id] ?? post.mail?.hints?.unread) == true ? post.id : nil
        }
    }

    package func gmailReadChange(for item: Item, read: Bool) -> GmailChange? {
        let messages: [String]
        if read {
            messages = gmailUnreadIDs(for: item)
        } else {
            // A single unread message restores the dot without marking older mail unread.
            guard let last = item.posts.last(where: { !$0.mine && $0.mail?.hints != nil }),
                !gmailUnreadIDs(for: item).contains(last.id)
            else { return nil }
            messages = [last.id]
        }
        return gmailChange(for: item, field: .unread, messages: messages, from: read, to: !read)
    }

    package func gmailPinChange(for item: Item, pinned: Bool) -> GmailChange? {
        guard let first = item.posts.first(where: { $0.mail?.hints?.inbox != nil }) else { return nil }
        // A pin on one message remains part of the thread across replies.
        let labels = mailbox(for: item.mailAccount)?.rocketLabels ?? GmailLabels()
        let ids = labels.pinned(in: item)
        return gmailChange(
            for: item, field: .pin, messages: pinned || ids.isEmpty ? [first.id] : ids,
            from: !pinned, to: pinned)
    }

    package func gmailPriorityChange(for item: Item, to priority: Bool?) -> GmailChange? {
        guard let last = item.posts.last, last.mail?.hints != nil, last.id == item.revision else { return nil }
        return gmailChange(for: item, field: .priority, messages: [last.id], from: item.priorityOverride, to: priority)
    }

    package mutating func queueGmailChange(_ change: GmailChange) {
        if pendingGmailChanges == nil { pendingGmailChanges = [] }
        if let index = pendingGmailChanges?.lastIndex(where: {
            $0.itemID == change.itemID && $0.field == change.field
        }), let previous = pendingGmailChanges?[index], previous.messages == change.messages {
            guard previous.value != change.value else { return }
            if !previous.attempted && previous.previous == change.value {
                pendingGmailChanges?.remove(at: index)
            } else {
                var next = change
                next.previous = previous.previous
                next.attempted = previous.attempted
                pendingGmailChanges?[index] = next
            }
            return
        }
        pendingGmailChanges?.append(change)
    }

    package func hasGmailChanges(for connection: Connection) -> Bool {
        pendingGmailChanges?.contains { $0.connection == connection } == true
    }

    package mutating func finishGmailChange(_ change: GmailChange, at i: Int?, result: GmailChangeResult) {
        guard let index = pendingGmailChanges?.firstIndex(of: change) else { return }
        pendingGmailChanges?.remove(at: index)
        guard let i, items[i].id == change.itemID else { return }
        // A write can discover new IDs, but only a successful sync can mark
        // the initial listing of other devices' choices complete.
        if let labels = result.labels, let box = mailboxes.firstIndex(where: { $0.id == change.connection }),
            mailboxes[box].rocketLabels != nil
        {
            mailboxes[box].rocketLabels = labels
        }
        let changed = Set(change.messages)
        let (add, remove) = change.ids(in: result.labels ?? GmailLabels())
        for j in items[i].posts.indices {
            let id = items[i].posts[j].id
            guard changed.contains(id) else { continue }
            let present = !result.missing.contains(id)
            switch change.field {
            case .inbox: items[i].posts[j].mail?.hints?.inbox = change.value == true && present
            case .unread: items[i].posts[j].mail?.hints?.unread = change.value == true && present
            case .pin, .priority:
                var ids = items[i].posts[j].mail?.hints?.labelIDs ?? []
                ids.subtract(remove)
                if present { ids.formUnion(add) }
                items[i].posts[j].mail?.hints?.labelIDs = ids.isEmpty ? nil : ids
            }
        }
        if change.field == .unread { items[i].initialUnreadPostID = items[i].gmailUnreadIDs.first }
    }
}
