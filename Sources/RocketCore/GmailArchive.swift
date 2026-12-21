import Foundation

/// A user move targets one mailbox and the messages in the displayed revision.
/// Rules, imports and local agent updates never create a Gmail write.
package struct GmailArchiveChange: Codable, Sendable, Equatable {
    package let connection: Connection
    package let itemID: String
    package let messages: [String]
    package let archived: Bool
    // After submission, a missing response doesn't prove Gmail left the labels alone.
    package var attempted = false

    package var reversed: Self {
        Self(connection: connection, itemID: itemID, messages: messages, archived: !archived, attempted: attempted)
    }
}

extension Inbox {
    package func gmailArchiveChange(for item: Item, to bucket: Bucket) -> GmailArchiveChange? {
        guard item.source == .gmail, case .gmail(let thread, _, _, _) = item.destination,
            let box = mailbox(for: item.mailAccount), box.threadID(thread) == item.id
        else { return nil }

        let messages: [String]
        if bucket == .closed, item.bucket != .closed {
            // Older downloads predate the INBOX hint. Don't put sent-only or
            // previously archived messages into Gmail's Inbox on Undo.
            var pending = [String: Bool]()
            for change in pendingGmailArchives ?? [] where change.itemID == item.id {
                for id in change.messages { pending[id] = !change.archived }
            }
            messages = item.posts.compactMap { post in
                let inInbox = pending[post.id] ?? post.mail?.hints?.inbox ?? !post.mine
                return inInbox ? post.id : nil
            }
        } else if item.bucket == .closed, [.needs, .inbox, .active].contains(bucket) {
            messages = item.archivedGmailIDs ?? []
        } else {
            return nil
        }
        guard !messages.isEmpty else { return nil }
        return GmailArchiveChange(connection: box.id, itemID: item.id, messages: messages, archived: bucket == .closed)
    }

    package mutating func queueGmailArchive(_ change: GmailArchiveChange) {
        if let index = pendingGmailArchives?.firstIndex(where: {
            $0.itemID == change.itemID && $0.messages == change.messages
        }), let previous = pendingGmailArchives?[index] {
            guard previous.archived != change.archived else { return }
            // Undo can cancel an unsent move. If a request might have reached
            // Gmail, send the inverse after the in-flight request completes.
            if previous.attempted {
                pendingGmailArchives?[index] = previous.reversed
            } else {
                pendingGmailArchives?.remove(at: index)
            }
            return
        }
        if pendingGmailArchives == nil { pendingGmailArchives = [] }
        pendingGmailArchives?.append(change)
    }

    package func hasGmailArchives(for connection: Connection) -> Bool {
        pendingGmailArchives?.contains { $0.connection == connection } == true
    }

    package mutating func finishGmailArchive(_ change: GmailArchiveChange, at i: Int?, missing: Set<String>) {
        guard let index = pendingGmailArchives?.firstIndex(of: change) else { return }
        pendingGmailArchives?.remove(at: index)
        guard let i, items[i].id == change.itemID else { return }
        let changed = Set(change.messages)
        for j in items[i].posts.indices {
            let id = items[i].posts[j].id
            guard changed.contains(id) else { continue }
            items[i].posts[j].mail?.hints?.inbox = !change.archived && !missing.contains(id)
        }
    }
}
