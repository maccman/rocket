import Foundation

/// One download and the work that should survive it. All keys here are remote
/// thread IDs until the downloaded items are matched to local arrival IDs.
struct GmailImport {
    let ids: Set<String>
    let limit: Int
    let known: Set<String>
    private let remaining: [String]
    private let processed: Int
    private let older: Bool
    private let historical: Set<String>
    private let markedOnly: Set<String>
    private let restoredOnly: Set<String>
    private let arrivals: [String: Set<String>]
    private let sent: [String: Set<String>]

    init(changes: GmailDelta, listedMarkers: [String], pending: Mailbox.Pending?, known: Set<String>, limit: Int) {
        // A star or Rocket label listing must not turn a previously queued
        // delivery into a conditional import.
        let queued = pending?.ids ?? []
        // A reply to an old thread can have a much older ID than today's
        // label traffic. Use delivery order across pages, newest first.
        let deliveries = Array(changes.incomingOrder.reversed())
        let ordered =
            deliveries + changes.ids.sorted() + changes.restored.sorted() + changes.marked.sorted()
            + queued + listedMarkers
        var seen = Set<String>()
        let queue = ordered.filter { seen.insert($0).inserted }
        self.limit = limit
        self.known = known
        ids = Set(queue.prefix(limit))
        remaining = Array(queue.dropFirst(limit))
        processed = (pending?.processed ?? 0) + ids.count
        older = pending?.older == true
        historical = older ? Set(queued).subtracting(known) : []
        let newMarkers = changes.marked.union(listedMarkers).subtracting(queued)
        restoredOnly = (pending?.restoredOnly ?? []).union(changes.restored).subtracting(changes.ids)
        markedOnly = (pending?.starredOnly ?? []).union(newMarkers).subtracting(changes.ids).subtracting(restoredOnly)
        arrivals = (pending?.arrivals ?? [:]).merging(changes.arrivals) { $0.union($1) }
        sent = (pending?.sent ?? [:]).merging(changes.sent) { $0.union($1) }
    }

    func checkpoint(started: Date) -> Mailbox.Pending? {
        guard !remaining.isEmpty else { return nil }
        // Message IDs must travel with queued threads across a restart.
        let incoming = arrivals.filter { !ids.contains($0.key) }
        let outgoing = sent.filter { !ids.contains($0.key) }
        let markers = markedOnly.subtracting(ids)
        let restored = restoredOnly.subtracting(ids)
        return .init(
            ids: remaining, initial: older, arrivals: incoming, sent: outgoing.isEmpty ? nil : outgoing,
            starredOnly: markers.isEmpty ? nil : markers, restoredOnly: restored.isEmpty ? nil : restored,
            older: older, processed: processed,
            nextBatch: Self.nextDownload(after: limit, started: started))
    }

    static func nextDownload(after count: Int, started: Date) -> Date {
        let batches = ceil(Double(count) / Double(Service.continuationSize))
        return started.addingTimeInterval(Service.continuationInterval * batches)
    }

    #if os(iOS)
        /// A first Mac review can land between the history snapshot and a
        /// thread download. Look up an unannounced label before localItem
        /// strips unknown IDs and the phone schedules another AI review.
        func hasUnlistedLabels(in items: [Item], mailbox: Mailbox, changes: GmailDelta) -> Bool {
            guard !arrivals.isEmpty else { return false }
            let known = Set(mailbox.rocketLabels?.all ?? [])
            return items.contains { item in
                guard case .gmail(let thread, _, _, _) = item.destination,
                    arrivals[thread]?.contains(item.revision) == true,
                    let post = item.posts.last, !post.mine, post.mail?.hints?.inbox == true,
                    let ids = post.mail?.hints?.labelIDs
                else { return false }
                return ids.contains {
                    !known.contains($0) && changes.addedLabels[$0] == nil && mailbox.rocketLabels?.snoozes?[$0] == nil
                }
            }
        }
    #endif

    /// A label change or different revision is not a delivery. Confirm the
    /// exact message first, even if it also appeared in a background listing.
    func resolve(_ items: [Item], recent: Set<String>, labels: GmailLabels = .init()) -> (
        items: [Item], arrivals: Set<String>
    ) {
        var delivered = Set<String>()
        let resolved = items.compactMap { item -> Item? in
            guard case .gmail(let id, _, _, _) = item.destination else { return item }
            let messages = item.posts.last?.mine == true ? sent[id] : arrivals[id]
            let latest = item.posts.last
            if messages?.contains(item.revision) == true,
                latest?.mine == true || latest?.mail?.hints?.inbox == true
            {
                delivered.insert(item.id)
                return item
            }
            var item = item
            if recent.contains(id) {
                if item.posts.contains(where: { $0.mail?.hints?.inbox == true }) {
                    item.initialGmailImport = true
                } else {
                    // The thread may have left both folders since the listing.
                    guard item.posts.contains(where: { $0.mine }) else { return nil }
                    item.historyOnly = true
                }
            } else if restoredOnly.contains(id), !known.contains(id), !historical.contains(id) {
                guard item.posts.contains(where: { $0.mail?.hints?.inbox == true }) else { return nil }
                item.initialGmailImport = true
            } else if markedOnly.contains(id), !known.contains(id) {
                guard item.hasInboxMarker(labels) else { return nil }
                item.initialGmailImport = true
            } else if historical.contains(id), !item.hasInboxMarker(labels) {
                item.historyOnly = true
            }
            return item
        }
        return (resolved, delivered)
    }
}

extension Mailbox.RecentHistory {
    /// Consume spare download slots in Gmail order. A live fetch can overlap
    /// the listing without confirming delivery, so include those IDs as well.
    mutating func takeBatch(live: Set<String>, known: Set<String>, limit: Int) -> Set<String> {
        guard live.count < limit, let ids else { return [] }
        var result = live.intersection(ids).subtracting(known)
        var available = limit - live.count
        var consumed = 0
        for id in ids {
            consumed += 1
            guard !known.contains(id), !live.contains(id) else { continue }
            result.insert(id)
            available -= 1
            if available == 0 { break }
        }
        self.ids = Array(ids.dropFirst(consumed))
        processed += consumed
        return result
    }
}
