import Foundation

/// Only the latest incoming message carries the Mac's automatic Priority
/// result. These labels never mean "pinned", "marked by you" or "archive".
enum GmailReview: String, CaseIterable, Codable, Sendable {
    case priority = "Rocket/Auto Priority"
    case other = "Rocket/Auto Other"

    static let window: TimeInterval = 7 * 86400
}

#if os(iOS)
    extension Service {
        /// Repair upgrades and pick up Priority outside the first 20 threads.
        /// messages.list gives us exact message IDs without downloading bodies.
        /// Only a positive result can bring an uncached thread into the inbox.
        func findReviews(_ labels: GmailLabels, known: Set<String>, changes: inout GmailDelta) async throws {
            for review in GmailReview.allCases {
                guard let label = labels.id(named: review.rawValue) else { continue }
                guard review == .priority || !known.isEmpty else { continue }
                let start = Int(Date.now.addingTimeInterval(-GmailReview.window).timeIntervalSince1970)
                var query = ["maxResults": "500", "labelIds": label, "q": "in:inbox after:\(start)"]
                repeat {
                    try Task.checkCancellation()
                    let page = try await request(Self.google + "/messages", parameters: query)
                    for message in page["messages"].items {
                        let thread = try message.required("threadId")
                        if known.contains(thread) {
                            changes.edits[thread, default: []].append(
                                .init(message: try message.required("id"), labels: [label], add: true))
                        } else if review == .priority {
                            changes.marked.insert(thread)
                        }
                    }
                    query["pageToken"] = page["nextPageToken"].text
                } while query["pageToken"] != ""
            }
        }
    }
#else
    package struct GmailReviewBatch: Sendable {
        let connection: Connection
        let queued: [String: String]
        let groups: [GmailReview: [String]]
    }

    extension Inbox {
        package func sharesPriority(_ connection: Connection) -> Bool {
            prioritySharing?[connection] != nil
        }

        package func hasReviewsToShare(_ connection: Connection) -> Bool {
            prioritySharing?[connection]?.isEmpty == false
        }

        /// Opting in also covers already reviewed mail in the Priority window.
        /// A pause keeps the queue, disabling sharing discards it.
        package mutating func setPrioritySharing(_ enabled: Bool, for connection: Connection, now: Date = .now) {
            guard enabled, let box = mailbox(for: connection) else {
                prioritySharing?[connection] = nil
                return
            }
            if prioritySharing == nil { prioritySharing = [:] }
            var queue = [String: String]()
            for item in items where item.canShareReview(in: box, at: now) {
                queue[item.id] = item.revision
            }
            prioritySharing?[connection] = queue
        }

        mutating func queueReview(_ item: Item) {
            guard let box = mailbox(for: item.mailAccount), sharesPriority(box.id),
                item.canShareReview(in: box, at: .now)
            else { return }
            prioritySharing?[box.id]?[item.id] = item.revision
        }

        package func reviewBatch(for box: Mailbox, now: Date = .now) -> GmailReviewBatch? {
            guard let queue = prioritySharing?[box.id], !queue.isEmpty, !paused(box.id) else { return nil }
            // Bound the work per sync. Drop obsolete revisions, including
            // messages that have since been moved or explicitly corrected.
            let queued = Dictionary(uniqueKeysWithValues: queue.prefix(100).map { ($0.key, $0.value) })
            let groups = reviewGroups(for: box, queued: queued, now: now)
            return GmailReviewBatch(connection: box.id, queued: queued, groups: groups)
        }

        package func stillSharing(_ batch: GmailReviewBatch, now: Date = .now) -> Bool {
            guard let box = mailbox(for: batch.connection), !paused(box.id),
                let queue = prioritySharing?[box.id], batch.queued.allSatisfy({ queue[$0.key] == $0.value })
            else { return false }
            return batch.groups == reviewGroups(for: box, queued: batch.queued, now: now)
        }

        private func reviewGroups(for box: Mailbox, queued: [String: String], now: Date) -> [GmailReview: [String]] {
            let focus = InboxFocus(self)
            var groups = [GmailReview: [String]]()
            for item in items where queued[item.id] == item.revision && item.canShareReview(in: box, at: now) {
                let review: GmailReview = focus.includes(item, at: now) ? .priority : .other
                groups[review, default: []].append(item.revision)
            }
            return groups
        }

        package mutating func finishSharing(_ batch: GmailReviewBatch) {
            for (id, revision) in batch.queued where prioritySharing?[batch.connection]?[id] == revision {
                prioritySharing?[batch.connection]?[id] = nil
            }
        }
    }

    extension Item {
        private var hasReview: Bool { mailSignals != nil || decision != nil }

        fileprivate func canShareReview(in box: Mailbox, at now: Date) -> Bool {
            guard source == .gmail, mailAccount == box.email, case .gmail(let thread, _, _, _) = destination,
                box.threadID(thread) == id, hasReview, historyOnly != true, inInbox || automaticallyFiltered,
                let post = posts.last, !post.mine, post.id == revision, post.mail?.hints?.inbox == true,
                date <= now, now.timeIntervalSince(date) <= GmailReview.window,
                priorityOverride == nil, pinned != true, !keepInPriority, requestRouting == nil,
                post.mail?.teamReference == nil, !hasMailWorkInProgress, unverifiedAppleDecision == nil
            else { return false }
            return true
        }
    }

    extension Service {
        /// The caller verifies the account and serializes these writes with
        /// user actions. Recheck the names and permission after each await.
        package func shareReviews(
            _ batch: GmailReviewBatch, mailbox: Mailbox, stillEnabled: @Sendable () async -> Bool
        ) async throws -> Bool {
            guard mailbox.id == batch.connection, await stillEnabled() else { return false }
            guard !batch.groups.isEmpty else { return true }
            var labels = try await gmailLabels(previous: mailbox.rocketLabels)
            for review in GmailReview.allCases {
                guard let messages = batch.groups[review] else { continue }
                try validateGmailIDs(messages)
                guard await stillEnabled() else { return false }
                labels = try await ensure(review.rawValue, in: labels)
                guard let id = labels.id(named: review.rawValue), await stillEnabled() else { return false }
                let alternate: GmailReview = review == .priority ? .other : .priority
                let remove = labels.id(named: alternate.rawValue).map { [$0] } ?? []
                try await modifyLabels(messages: messages, add: [id], remove: remove, allowFallback: stillEnabled)
            }
            return true
        }
    }
#endif
