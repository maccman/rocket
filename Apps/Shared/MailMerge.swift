import Foundation
import RocketCore

extension Model {
    var canPrepareMail: Bool {
        writable && !restoringGmail && !photos.loading
            && db.activeMailboxes.contains { !keychainRequired.contains($0.id) }
    }

    struct MailReview: Equatable {
        let engine: TriageEngine
        let accounts: Set<String>

        func includes(_ item: Item, in window: ClosedRange<Date>) -> Bool {
            guard let account = item.mailAccount else { return false }
            return accounts.contains(account) && window.contains(item.date)
        }
    }

    // A full scan is needed on launch, enable, resume or recovery, even if Gmail
    // has no changes. Ordinary imports append just their new rows below.
    var mailReview: MailReview? {
        #if os(iOS)
            // Mobile users opt in to an explicit batch before processing older mail.
            return nil
        #else
            guard canPrepareMail, db.preferences.triage.runsOnMac, db.canTriageExistingMail,
                decisions.retryAfter <= clock
            else { return nil }
            let ready = db.activeMailboxes.filter { !keychainRequired.contains($0.id) }
            return MailReview(engine: db.preferences.triage, accounts: Set(ready.map(\.email)))
        #endif
    }

    // A batch can arrive between UI clock ticks. Capture the actual end once
    // per scan so newly downloaded threads qualify, but future timestamps don't.
    private var reviewWindow: ClosedRange<Date> {
        let end = Date.now
        return end.addingTimeInterval(-30 * 86400)...end
    }

    func prepareMail() async {
        // Stop must survive a new sync. Starting a manual subset must not
        // change the task identity and enqueue the rest of the inbox.
        guard let review = mailReview, decisions.existingMail?.stopped != true else { return }
        let window = reviewWindow
        let inputs = await db.existingMail(contacts: [], automaticSince: window.lowerBound)
        guard !Task.isCancelled, review == mailReview else { return }
        let eligible = inputs.filter { input in
            guard let item = lookup(input.id) else { return false }
            return review.includes(item, in: window)
        }
        if !eligible.isEmpty { try? triageExistingMail(eligible, automatic: true) }
    }

    func integrate(_ batch: MailBatch) {
        let mailbox = batch.mailbox
        guard db.mailbox(for: mailbox.id)?.email == mailbox.email else { return }
        db.updateMailbox(mailbox)
        for id in batch.unavailable {
            guard let item = lookup(id), item.mailAccount == mailbox.email else { continue }
            decisions.cancel(id: id)
            edit(id) { $0.withdrawGmail() }
        }
        mergeMail(batch.items, arrivals: batch.arrivals, initial: batch.initial)
    }

    @discardableResult
    func mergeSentCopy(_ item: Item, of draft: MailDraft) -> Bool {
        let latest = item.posts.last.map(draft.matches) == true
        mergeMail([item], arrivals: latest ? [item.id] : [])
        return latest
    }

    func mergeMail(_ items: [Item], arrivals: Set<String>? = nil, initial: Bool = false) {
        let confirmed = db.confirmedDeliveries(in: items)
        if !confirmed.isEmpty {
            let ids = Set(confirmed.map { $0.draft.id })
            db.outbox?.removeAll { ids.contains($0.id) }
        }
        for (draft, threadID) in confirmed {
            let root = draft.intent?.root ?? threadID
            edit(root) { $0.clearReply(matching: draft) }
            // Sync can find the sent copy before the delivery request returns.
            if var outgoing = delivering, outgoing.message.id == draft.id {
                outgoing.reconciled = true
                delivery = .sending(outgoing)
                if draft.intent != nil { continueWriting(after: outgoing, in: root) }
            }
        }
        merge(items, arrivals: arrivals, initial: initial)
        // Merging a new revision can reopen a thread. Archive only if the confirmed
        // send is still the last message, including any linked team discussion.
        for (draft, threadID) in confirmed where draft.archiveAfterSend == true {
            let id = draft.intent?.root ?? db.threadID(for: draft) ?? threadID
            guard let root = lookup(id), root.mailAccount == draft.from,
                let latest = conversations.latest(in: root), draft.matches(latest)
            else { continue }
            archiveSent(root)
            if firstMessage?.message.id == draft.id { notify("Sent and archived") }
        }
    }

    func merge(_ items: [Item], arrivals: Set<String>? = nil, initial: Bool = false) {
        let contacts = items.contains { $0.source == .gmail } ? Set(photos.contacts.map(\.email)) : []
        // A reply can be scored before the teammate is added. Confirming its
        // delivery should surface the parent without queuing a second review.
        let listedArrivals = (arrivals ?? []).filter { lookup($0)?.initialGmailImport == true }
        let changedReadStatus =
            db.team.isEmpty
            ? []
            : items.compactMap { incoming -> String? in
                guard incoming.source == .gmail, let old = lookup(incoming.id), old.revision == incoming.revision,
                    db.gmailUnreadIDs(for: old) != db.gmailUnreadIDs(for: incoming)
                else { return nil }
                return old.id
            }
        var confirmed = [String]()
        let changed = Set(
            db.merge(items, contacts: contacts, arrivals: arrivals ?? [], initial: initial) {
                confirmed.append($0)
            })
        #if os(iOS)
            // A Mac result can arrive while a local job is queued or in flight.
            // Invalidate its callback before evaluating badges and alerts.
            if decisions.count > 0 || decisions.skippedCount > 0 {
                for item in items where lookup(item.id)?.sharedPriority != nil {
                    decisions.cancel(id: item.id)
                }
            }
        #endif
        #if os(macOS)
            // A listing may have been classified before Gmail history confirmed its delivery.
            if !confirmed.isEmpty { messageHooks.enqueue(confirmed, in: self) }
        #endif
        // Resolve links and queue triage first, even when confirmation is the only change.
        defer { if !confirmed.isEmpty { mailNotifications?.enqueue(confirmed) } }
        let activity = changed.union(listedArrivals.filter { lookup($0)?.initialGmailImport != true })
        guard !activity.isEmpty || !changedReadStatus.isEmpty else { return }
        let index = conversations
        // A customer conversation and its team discussions share a single
        // dot. Reading just one of the Gmail threads may leave others unread.
        for id in Set(changedReadStatus.map { index.parent[$0] ?? $0 }) {
            guard let discussions = index.discussions[id], let root = lookup(id), root.inInbox else { continue }
            let unread = ([root] + discussions).contains { !db.gmailUnreadIDs(for: $0).isEmpty }
            if root.unread != unread { edit(id) { $0.unread = unread } }
        }
        guard !activity.isEmpty else { return }
        var parents = [String: Bool]()
        for id in activity {
            guard let parent = index.parent[id], let child = lookup(id), child.historyOnly != true,
                child.archivedGmailIDs == nil,
                initial || child.initialGmailImport != true, child.posts.last?.mine == false
            else { continue }
            // An imported discussion is part of the initial page. A later team
            // reply brings its parent back even when the parent revision is unchanged.
            parents[parent] = parents[parent] == true || child.initialGmailImport != true
        }
        for (id, hasNewReply) in parents {
            decisions.cancel(id: id)
            edit(id) { $0.receiveTeamReply(isNew: hasNewReply) }
        }
        let roots = changed.filter { index.parent[$0] == nil }
        let delivered = arrivals.map { roots.intersection($0) } ?? roots
        let eligible = roots.filter { index.discussions[$0] == nil }
        classify(eligible.intersection(delivered))
        if let review = mailReview, decisions.existingMail?.stopped != true {
            // The 30-day download mixes imported threads with live arrivals.
            // Only the first page of the connection has batch.initial set.
            let window = reviewWindow
            let history = eligible.subtracting(delivered).compactMap(lookup).filter {
                $0.initialGmailImport == true && review.includes($0, in: window)
            }
            .sorted { $0.date > $1.date }
            let inputs = history.compactMap { db.candidate($0) }
            if !inputs.isEmpty { try? triageExistingMail(inputs, automatic: true) }
        }
    }
}
