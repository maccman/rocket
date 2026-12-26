import Foundation

/// While iOS protects the inbox, fetch only confirmed incoming threads. The
/// history pages are replayed with the real local index after unlock. No list
/// of cached messages, drafts or sorting data is needed by the locked worker.
package struct GmailPrefetch: Codable, Sendable {
    let start: String
    let profile: Mailbox
    let history: [Data]
    let labels: Data?
    let ids: Set<String>
    let items: [Item]

    package var cursor: String { profile.cursor }

    /// Require an exact continuation. An expired, corrupt or overtaken file
    /// can simply be discarded since it never advances the on-disk cursor.
    package func resolve(in inbox: Inbox) throws -> MailBatch? {
        guard var box = inbox.mailbox(for: profile.id), box.email == profile.email,
            box.cursor == start, box.readyToPrefetch, !inbox.paused(box.id)
        else { return nil }
        let known = inbox.gmailThreadIDs(for: box)
        var replay = GmailHistory(cursor: start, known: known)
        for page in history { try replay.read(JSON(data: page)) }
        var delta = replay.changes
        guard delta.cursor == cursor else { return nil }
        if let labels {
            box.rocketLabels = try GmailLabels(JSON(data: labels), previous: box.rocketLabels)
        }
        if let labels = box.rocketLabels { delta.includeMarkers(labels) }
        let cached = delta.cachedUpdates(in: inbox, mailbox: box, excluding: Set(box.pending?.ids ?? []))
        // Newest deliveries come first in both plans. Keep all other work
        // (including deletions, unknown labels and sent mail) in the queue.
        let plan = GmailImport(changes: delta, listedMarkers: [], pending: box.pending, known: known, limit: ids.count)
        guard plan.ids == ids else { return nil }
        box.cursor = cursor
        box.syncedAt = profile.syncedAt
        var batch = MailBatch(mailbox: box, items: items, initial: box.loadingOlder)
        batch.unavailable = Set(ids.intersection(known).map(box.threadID)).subtracting(items.map(\.id))
        batch.finish(plan, recent: [], cached: cached, started: profile.syncedAt)
        return batch
    }
}

extension Mailbox {
    package var readyToPrefetch: Bool {
        !preparing && starredInboxListed == true && recentHistory != nil
            && rocketLabels?.snoozes != nil && rocketLabels?.needsReviewLookup == false && !hasAutomaticHistory
    }
}

extension Service {
    package func prefetchMail(for previous: Mailbox) async throws -> GmailPrefetch? {
        var profile = try await mailProfile(checking: previous)
        guard profile.cursor != previous.cursor else { return nil }
        let history = try await readHistory(previous.cursor, known: [], keepPages: true)
        let delta = history.changes
        profile.cursor = delta.cursor
        var ids = Set<String>()
        for id in delta.incomingOrder.reversed() {
            ids.insert(id)
            if ids.count == Self.continuationSize { break }
        }
        let downloaded = try await downloadThreads(ids: ids, account: profile.email)
        var labels: Data?
        if !delta.addedLabels.isEmpty
            || downloaded.contains(where: { $0.posts.contains { $0.mail?.hints?.labelIDs != nil } })
        {
            let data = try await fetch(Self.google + "/labels", parameters: ["fields": "labels(id,name,type)"])
            profile.rocketLabels = try GmailLabels(JSON(data: data))
            labels = data
        }
        try Task.checkCancellation()
        let items = downloaded.map(profile.localItem)
        return GmailPrefetch(
            start: previous.cursor, profile: profile, history: history.pages, labels: labels, ids: ids, items: items)
    }
}
