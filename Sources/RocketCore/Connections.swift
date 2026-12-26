import Foundation

/// A connection owns one credential and sync schedule.
package enum Connection: Hashable, Identifiable, Codable, Sendable {
    case gmail(UUID)

    package var id: Self { self }
    package var key: String {
        switch self {
        case .gmail(let id): "Gmail:" + id.uuidString
        }
    }
}

extension Mailbox: Identifiable {
    package var id: Connection { .gmail(connectionID) }

    /// Gmail IDs are local to a mailbox. Keep remote IDs in Destination,
    /// drafts and history requests and scope the local key to this account.
    package func threadID(_ thread: String) -> String {
        "gmail:" + connectionID.uuidString + ":" + thread
    }

    package func localItem(_ item: Item) -> Item {
        guard case .gmail(let thread, _, _, _) = item.destination, item.mailAccount == email else { return item }
        var result = item
        result.id = threadID(thread)
        // Only Rocket markers need to be cached. Other user labels belong to Gmail.
        for i in result.posts.indices {
            guard let labels = result.posts[i].mail?.hints?.labelIDs else { continue }
            if let wake = labels.compactMap({ rocketLabels?.snoozes?[$0] }).max() {
                result.posts[i].mail?.hints?.snoozedUntil = wake
            }
            let markers = labels.intersection(rocketLabels?.all ?? [])
            result.posts[i].mail?.hints?.labelIDs = markers.isEmpty ? nil : markers
        }
        return result
    }
}

extension Inbox {
    package var connections: [Connection] {
        mailboxes.map(\.id)
    }

    package func mailbox(for email: String?) -> Mailbox? {
        mailboxes.first { $0.email == email }
    }

    package func mailbox(for connection: Connection) -> Mailbox? {
        mailboxes.first { $0.id == connection }
    }

    package func gmailThreadIDs(for box: Mailbox) -> Set<String> {
        Set(
            items.compactMap { item -> String? in
                guard !item.sample, item.mailAccount == box.email,
                    case .gmail(let thread, _, _, _) = item.destination
                else { return nil }
                return thread
            })
    }

    package func threadID(for draft: MailDraft) -> String? {
        guard let thread = draft.thread else { return nil }
        return mailbox(for: draft.from)?.threadID(thread)
    }

    package func paused(_ connection: Connection) -> Bool {
        preferences.pausedConnections.contains(connection)
    }

    package mutating func setPaused(_ paused: Bool, for connection: Connection) {
        if paused {
            preferences.pausedConnections.insert(connection)
        } else {
            preferences.pausedConnections.remove(connection)
        }
    }

    package var activeMailboxes: [Mailbox] { mailboxes.filter { !paused($0.id) } }

    package mutating func addMailbox(_ verified: Mailbox) throws -> Mailbox {
        guard mailbox(for: verified.email) == nil else {
            throw Problem("This Gmail account is already connected. Choose Manage → Reconnect to update it.")
        }
        mailboxes.append(verified)
        return verified
    }

    package mutating func updateMailbox(_ updated: Mailbox) {
        guard let i = mailboxes.firstIndex(where: { $0.id == updated.id && $0.email == updated.email }) else { return }
        mailboxes[i] = updated
    }

    package mutating func removeConnection(_ connection: Connection) {
        prioritySharing?[connection] = nil
        preferences.mcpAccess?[connection.key] = nil
        preferences.messageHooks?[connection.key] = nil
        setPaused(false, for: connection)
        synced[connection] = nil
        guard let previous = mailbox(for: connection) else { return }
        mailboxes.removeAll { $0.id == connection }
        items.removeAll { !$0.sample && $0.source == .gmail && $0.mailAccount == previous.email }
        rules.removeAll { $0.source == .gmail && $0.mailAccount == previous.email }
        priorityCorrections?.removeAll { $0.account == previous.email }
        outbox?.removeAll { $0.from == previous.email }
        pendingGmailChanges?.removeAll { $0.connection == connection }
    }
}
