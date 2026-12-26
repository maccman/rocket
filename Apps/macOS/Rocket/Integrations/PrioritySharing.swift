import Foundation
import RocketCore

extension Model {
    func setPrioritySharing(_ enabled: Bool, for connection: Connection) {
        do {
            try persistChanges { $0.setPrioritySharing(enabled, for: connection) }
            sharingIssues[connection] = nil
        } catch { self.error = "Couldn’t save the Priority sharing setting." }
    }

    func canPublishReviews(_ connection: Connection, manual: Bool = false) -> Bool {
        writable && !paused(connection) && db.hasReviewsToShare(connection)
            && (manual
                || (db.preferences.refreshMinutes > 0 && (sharingIssues[connection]?.retry ?? .distantPast) <= clock))
    }

    var readyToShare: [Connection] {
        guard !restoringGmail else { return [] }
        return db.connections.filter {
            canPublishReviews($0) && !syncing.contains($0) && !keychainRequired.contains($0) && retries[$0] == nil
        }
    }

    func sharePendingReviews() async {
        let ready = readyToShare
        guard !ready.isEmpty else { return }
        // Group reviews that finish together, without delaying a local alert
        // or making the phone wait for the Mac's next periodic mail check.
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
        for connection in ready where readyToShare.contains(connection) {
            startSync(connection, mode: .labels)
        }
    }

    func publishReviews(for connection: Connection, using service: Service, canModify: Bool) async throws {
        guard let box = db.mailbox(for: connection), let batch = db.reviewBatch(for: box) else { return }
        do {
            guard canModify else { throw Problem("Reconnect Gmail to share Priority.") }
            let generation = dbGeneration
            try await writer.checkpoint(db)
            let shared = try await service.shareReviews(batch, mailbox: box) { @MainActor in
                !Task.isCancelled && self.writable
                    && (self.dbGeneration == generation || self.db.stillSharing(batch))
            }
            if shared, dbGeneration == generation || db.stillSharing(batch) {
                db.finishSharing(batch)
                sharingIssues[connection] = nil
            }
        } catch is CancellationError {
            return
        } catch SyncFailure.throttle(let delay) {
            // A Gmail rate limit applies to the whole mailbox.
            throw SyncFailure.throttle(delay)
        } catch {
            // A failed optional upload must not stop receiving new mail.
            guard !Task.isCancelled, db.sharesPriority(connection) else { return }
            sharingIssues[connection] = (error.localizedDescription, .now.addingTimeInterval(300))
        }
    }
}
