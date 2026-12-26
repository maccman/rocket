import Foundation

/// A thread is in Gmail's inbox as long as any of its messages is there.
/// Use the fetched messages, not the cached transcript, which can include
/// messages that have since been trashed. Pending edits own only their IDs.
struct GmailState {
    private let inInbox: Bool
    private let posts: [Post]
    private let unread: [String]
    private let labels: GmailLabels
    private let pinned: Bool
    private let priority: Bool?
    private let pendingPriority: Bool
    private let wake: Date?
    private let pendingSnooze: Bool

    init?(_ item: Item, in db: Inbox, mailbox: Mailbox) {
        guard case .gmail(let thread, _, _, _) = item.destination, mailbox.threadID(thread) == item.id,
            item.posts.last?.mail?.hints?.inbox != nil
        else { return nil }
        let moves = db.pendingLabels(for: item, field: .inbox)
        posts = item.posts
        inInbox = posts.contains { (moves[$0.id] ?? $0.mail?.hints?.inbox) == true }
        unread = db.gmailUnreadIDs(for: item)
        labels = mailbox.rocketLabels ?? GmailLabels()
        let changes = db.pendingGmailChanges?.filter { $0.itemID == item.id } ?? []
        pinned = changes.last { $0.field == .pin }?.value ?? !labels.pinned(in: item).isEmpty
        let snooze = changes.last { $0.field == .snooze }
        pendingSnooze = snooze != nil && (snooze?.expiredSnooze != true || item.gmailWake == snooze?.previousWake)
        wake = pendingSnooze ? snooze?.wake : item.gmailWake
        if let change = changes.last(where: { $0.field == .priority && $0.messages.contains(item.revision) }) {
            pendingPriority = true
            priority = change.value
        } else {
            pendingPriority = false
            priority = labels.priority(in: item)
        }
    }

    /// Apply a snapshot without going through the user action path. A label
    /// change must never schedule another write, delivery or classification.
    func reconcile(_ item: inout Item, previous old: Item?) {
        #if os(iOS)
            item.sharedPriority = labels.review(in: item).map { $0 == .priority }
        #endif
        let wasInInbox = old?.posts.filter { $0.mail?.hints?.inbox == true }.map(\.id) ?? []
        let wasShared = old?.gmailWake != nil || pendingSnooze
        if !inInbox {
            // A team reply can surface a locally linked parent whose own
            // messages were already archived before this update.
            guard item.inInbox || item.automaticallyFiltered || (item.bucket == .later && wasShared),
                !wasInInbox.isEmpty || item.reason != "Team reply"
            else { return }
            let remaining = Set(posts.map(\.id))
            let removed = wasInInbox.filter(remaining.contains)
            let restore = removed.isEmpty ? posts.last(where: { !$0.mine }).map { [$0.id] } : removed
            // Sent-only threads never in Inbox have no archive to undo.
            guard let restore else { return }
            item.move(to: .closed)
            item.reason = "Archived in Gmail"
            // An older client may already have consumed the removal. Only
            // restore the latest incoming message when the exact set is unknown.
            item.archivedGmailIDs = restore
            return
        }
        if item.bucket == .closed, item.archivedGmailIDs != nil {
            item.move(to: .needs)
            item.archivedGmailIDs = nil
            item.unread = !unread.isEmpty
        } else if item.historyOnly == true, old?.historyOnly == true,
            wasInInbox.isEmpty || item.hasInboxMarker(labels)
        {
            item.historyOnly = nil
            item.initialGmailImport = true
        }
        if item.automaticallyFiltered && (pinned || priority != nil || item.sharedPriority == true) {
            // Both manual choices keep a conversation in All. Explicit
            // hides, user rules and snoozes still take precedence.
            MailRoute.sort(&item, protected: item.knownCorrespondent == true)
        }
        if let wake, wake > .now {
            if item.inInbox || item.automaticallyFiltered || item.bucket == .later {
                if item.wake != wake || item.bucket != .later { item.move(to: .later, until: wake) }
                item.unread = false
            }
        } else if item.bucket == .later && wasShared {
            // A removed marker means early return. Expiry uses the same local
            // reminder as the timer, without writing UNREAD back to Gmail.
            if wake != nil {
                item.endSnooze()
            } else {
                item.move(to: .needs)
                item.unread = !unread.isEmpty
            }
        }
        guard item.inInbox || (item.bucket == .later && wake != nil) else { return }
        if let old, item.inInbox, unread != old.gmailUnreadIDs {
            item.unread = !unread.isEmpty
            item.initialUnreadPostID = unread.first
        }
        // Keep legacy local choices until Gmail actually supplies or removes
        // the corresponding marker. Feedback history remains device-local.
        if pinned || old.map({ !labels.pinned(in: $0).isEmpty }) == true {
            item.pinned = pinned ? true : nil
        }
        if priority != nil || pendingPriority || old.flatMap(labels.priority) != nil {
            item.priorityOverride = priority
        }
    }
}

extension Item {
    /// Gmail returned 404 or only drafts, spam or trash. Keep the cached
    /// conversation and all private work available in local search.
    package mutating func withdrawGmail() {
        guard case .gmail = destination else { return }
        if bucket == .later { move(to: .needs) }
        historyOnly = true
        sharedPriority = nil
        unread = false
        initialUnreadPostID = nil
        for i in posts.indices { posts[i].clearGmailLabels() }
    }

    var gmailUnreadIDs: [String] {
        posts.compactMap { !$0.mine && $0.mail?.hints?.unread == true ? $0.id : nil }
    }
}

extension Post {
    mutating func clearGmailLabels() {
        mail?.hints?.inbox = nil
        mail?.hints?.unread = false
        mail?.hints?.starred = false
        mail?.hints?.labelIDs = nil
        mail?.hints?.snoozedUntil = nil
    }
}

extension Inbox {
    /// Previous releases advanced the history cursor and saved fresh INBOX
    /// hints without changing the folder. Repair those rows before the first
    /// label listing so they don't depend on another event for the same thread.
    mutating func reconcileStoredGmail() {
        for box in mailboxes where box.rocketLabels == nil {
            for i in items.indices where items[i].mailAccount == box.email {
                let item = items[i]
                guard item.historyOnly != true, item.reason != "Team reply",
                    item.inInbox || item.archivedGmailIDs != nil,
                    let state = GmailState(item, in: self, mailbox: box)
                else { continue }
                state.reconcile(&items[i], previous: item)
            }
        }
    }
}
