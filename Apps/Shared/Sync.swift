import Foundation
import RocketCore

extension Model {
    // Render the local inbox before attempting any Keychain or network access.
    func restoreGmail(read: (@Sendable (Connection, Bool) async throws -> Credential)? = nil) async {
        guard restoringGmail else { return }
        defer {
            restoringGmail = false
            updateBrandAccess()
        }
        for box in db.activeMailboxes {
            guard !Task.isCancelled else { return }
            do {
                let credential = try await (read ?? access.read)(box.id, false)
                guard !Task.isCancelled, active(box.id) else { continue }
                photos.refresh(account: box.email, credential: credential, transport: access.transport)
            } catch is Vault.InteractionRequired {
                if !Task.isCancelled, active(box.id) { requireKeychain(box.id) }
            } catch {
                // Regular sync handles a missing or invalid account.
            }
        }
    }

    private func active(_ connection: Connection) -> Bool {
        db.connections.contains(connection) && !paused(connection)
    }

    private func requireKeychain(_ connection: Connection) {
        syncTokens[connection] = nil
        keychainRequired.insert(connection)
        updateBrandAccess()
        issues[connection] = Vault.InteractionRequired().localizedDescription
        retries[connection] = nil
    }

    private func syncToken(for connection: Connection, credential: Credential) async throws -> String {
        if let cached = syncTokens[connection]?.validToken(for: credential) { return cached }
        let refreshed = try await credential.refreshed(using: access.transport)
        if active(connection) { syncTokens[connection] = SyncToken(credential, refreshed: refreshed) }
        return refreshed.token
    }

    enum SyncMode {
        case automatic, manual, earlier

        var userInitiated: Bool { self != .automatic }
    }

    func startSync(_ connection: Connection, mode: SyncMode) {
        guard active(connection), !syncing.contains(connection) else { return }
        if let wait = retries[connection]?.blockedUntil, wait > .now { return }
        syncing.insert(connection)
        Task {
            defer { syncing.remove(connection) }
            do {
                guard let service = try await syncService(for: connection, mode: mode) else { return }
                let update = try await collect(connection, using: service, mode: mode)
                guard active(connection) else { return }
                try apply(update, to: connection, mode: mode)
                issues[connection] = nil
                retries[connection] = nil
            } catch {
                guard active(connection) else { return }
                syncTokens[connection] = nil
                retries[connection, default: SyncRetry()].failed(error, now: .now)
                issues[connection] = error.localizedDescription
                if mode.userInitiated { self.error = "\(accountName(connection)) · \(error.localizedDescription)" }
            }
        }
    }

    private func syncService(for connection: Connection, mode: SyncMode) async throws -> Service? {
        let credential: Credential
        do {
            credential = try await access.read(connection, mode.userInitiated)
        } catch is Vault.InteractionRequired {
            if active(connection) { requireKeychain(connection) }
            return nil
        } catch {
            guard active(connection) else { return nil }
            keychainRequired.remove(connection)
            throw SyncFailure.signIn
        }
        guard active(connection) else { return nil }
        let unlocked = keychainRequired.remove(connection) != nil
        if let email = db.mailbox(for: connection)?.email, unlocked || photos.google[email] == nil {
            photos.refresh(account: email, credential: credential, transport: access.transport)
            if unlocked { updateBrandAccess() }
        }
        let token = try await syncToken(for: connection, credential: credential)
        guard active(connection) else { return nil }
        return Service(token: token, transport: access.transport)
    }

    private func collect(_ connection: Connection, using service: Service, mode: SyncMode) async throws -> MailBatch? {
        guard let box = db.mailbox(for: connection) else { throw Problem("Account disconnected.") }
        // Keep a durable history checkpoint at least every ten minutes, even
        // when every intervening profile check is idle.
        if mode == .automatic, db.preferences.refreshSchedule == .automatic, historyDeadline(connection) > .now {
            return try await service.pollMail(box, in: db)
        }
        return try await collectMail(box, using: service, older: mode == .earlier)
    }

    func collectMail(_ box: Mailbox, using service: Service, older: Bool = false) async throws -> MailBatch {
        try await service.syncMail(previous: box, known: db.gmailThreadIDs(for: box), older: older)
    }

    private func apply(_ batch: MailBatch?, to connection: Connection, mode: SyncMode) throws {
        guard let batch else {
            lastIdleCheck[connection] = .now
            return
        }
        let finishingHistory = mode == .earlier || db.mailbox(for: connection)?.loadingOlder == true
        integrate(batch)
        // A failed background pass must preserve live mail and its cursor,
        // but leave the previous successful sync time in place for retry.
        if let error = batch.recentError { throw error }
        reportMailSync(batch, mode: mode, finishingHistory: finishingHistory)
        lastIdleCheck[connection] = nil
        db.synced[connection] = .now
    }

    private func reportMailSync(_ batch: MailBatch, mode: SyncMode, finishingHistory: Bool) {
        let mailbox = batch.mailbox
        if batch.historyExpired {
            notify("\(accountName(mailbox.id)) may have missed mail. Use Load Earlier Mail in Search.")
        } else if finishingHistory && !mailbox.importing {
            notify(
                mode == .earlier && batch.items.isEmpty
                    ? "No additional mail in those 30 days" : "Earlier Gmail is ready in Search")
        } else if mode.userInitiated {
            if mailbox.remaining > 0 {
                notify("Importing Gmail · \(mailbox.remaining) threads remaining")
            } else if mailbox.loadingRecent {
                notify(mailbox.importDescription)
            } else {
                notify("\(accountName(mailbox.id)) is up to date")
            }
        }
    }

    func markMail(_ item: Item, thread: String, read: Bool) {
        guard !item.sample, let connection = db.mailbox(for: item.mailAccount)?.id, !syncing.contains(connection),
            case .gmail(let current, _, _, _) = item.destination, current == thread
        else {
            error = "Wait for Gmail to finish syncing and try again."
            return
        }
        syncing.insert(connection)
        Task {
            defer { syncing.remove(connection) }
            do {
                let credential = try await access.read(connection, true)
                if let scopes = credential.scopes, !scopes.contains(GoogleAccess.mail) {
                    throw Problem("Reconnect Gmail to allow read status changes.")
                }
                let service = Service(token: try await credential.access(), transport: access.transport)
                try await service.setMailRead(read, thread: thread)
                edit(item.id) { setReadStatus(&$0, read: read) }
                notify(read ? "Marked read in Gmail" : "Marked unread in Gmail")
            } catch { self.error = error.localizedDescription }
        }
    }

    #if os(macOS)
        @discardableResult func importReports() -> Bool {
            guard writable else { return false }
            do {
                let files = try store.reports { [weak self] in self?.reportIssue = true }
                guard !files.isEmpty else { return false }
                // Keep files in place on failure. Stable IDs make the next import idempotent.
                var changed = Set<String>()
                try persistChanges { inbox in
                    _ = inbox.receive(Array(files.values), changed: &changed)
                }
                let received = changed.count
                if received > 0 { classify(changed) }
                for file in files.keys { try FileManager.default.removeItem(at: file) }
                if received > 0 && showsAgentNotifications {
                    notify(received == 1 ? "New agent notification" : "\(received) new agent notifications")
                }
                return true
            } catch {
                self.error = "Unable to import local reports. \(error.localizedDescription)"
                return false
            }
        }
    #endif
}

extension Mailbox {
    var importTitle: String {
        if loadingOlder { return "Earlier mail" }
        if preparing { return "Importing Gmail" }
        if loadingRecent { return "Syncing 30 days" }
        return "Updating Gmail"
    }

    var importDescription: String {
        if loadingOlder { return "Loading earlier mail · \(remaining) left" }
        if preparing { return "Finding recent and starred Inbox conversations…" }
        if loadingRecent {
            return remaining == 0 ? "Finding the last 30 days of mail…" : "Syncing the last 30 days · \(remaining) left"
        }
        return "Updating Gmail · \(remaining) left"
    }
}

extension Model {
    var activeImport: Mailbox? {
        guard !restoringGmail else { return nil }
        return db.activeMailboxes.first { $0.importing && issues[$0.id] == nil && !keychainRequired.contains($0.id) }
    }
}
