import Foundation
import RocketCore

#if os(iOS)
    import UIKit
#endif

extension Model {
    private var mailAvailable: Bool {
        #if os(iOS)
            UIApplication.shared.isProtectedDataAvailable
        #else
            true
        #endif
    }

    // Render the local inbox before attempting any Keychain or network access.
    func restoreGmail(read: (@Sendable (Connection, Bool) async throws -> Credential)? = nil) async {
        guard restoringGmail else { return }
        defer {
            restoringGmail = false
            updateBrandAccess()
        }
        for box in db.activeMailboxes {
            guard !Task.isCancelled, mailAvailable else { return }
            do {
                let credential = try await (read ?? access.read)(box.id, false)
                guard canContinue(box.id) else { continue }
                gmailClientIDs[box.id] = credential.clientID
                photos.refresh(account: box.email, credential: credential, transport: access.transport)
            } catch is Vault.InteractionRequired {
                if canContinue(box.id) { requireKeychain(box.id) }
            } catch {
                // Regular sync handles a missing or invalid account.
            }
        }
    }

    private func canContinue(_ connection: Connection) -> Bool {
        !Task.isCancelled && mailAvailable && db.connections.contains(connection) && !paused(connection)
    }

    private func requireKeychain(_ connection: Connection) {
        #if os(iOS)
            // A check started in the foreground can lose Keychain access
            // during a lock. Let the next activation retry automatically.
            guard appActive else { return }
        #endif
        syncTokens[connection] = nil
        keychainRequired.insert(connection)
        updateBrandAccess()
        issues[connection] = Vault.InteractionRequired().localizedDescription
        retries[connection] = nil
    }

    private func syncToken(for connection: Connection, credential: Credential) async throws -> String {
        if let cached = syncTokens[connection]?.validToken(for: credential) { return cached }
        let refreshed = try await credential.refreshed(using: access.transport)
        if canContinue(connection) { syncTokens[connection] = SyncToken(credential, refreshed: refreshed) }
        return refreshed.token
    }

    enum SyncMode {
        case automatic, manual, earlier, labels, background

        var userInitiated: Bool { self == .manual || self == .earlier }
    }

    func startGmailChanges(_ connection: Connection) {
        guard writable, !restoringGmail, !keychainRequired.contains(connection), retries[connection] == nil,
            db.hasGmailChanges(for: connection)
        else { return }
        startSync(connection, mode: .labels)
    }

    private func pushGmailChanges(_ connection: Connection, using service: Service) async throws {
        while canContinue(connection), writable, let change = beginGmailChange(for: connection) {
            // Persist before submission. A pause or an Undo may overtake the disk write.
            try await writer.checkpoint(db)
            try Task.checkCancellation()
            guard canContinue(connection), db.pendingGmailChanges?.contains(change) == true,
                let box = db.mailbox(for: connection)
            else { continue }
            let response = try await service.applyGmailChange(change, mailbox: box) { @MainActor in
                self.canContinue(connection) && self.writable
                    && self.db.pendingGmailChanges?.contains(change) == true
            }
            guard let result = response, mailAvailable else { continue }
            finishGmailChange(change, result: result)
            if !result.missing.isEmpty { notify("Some messages are no longer available in Gmail.") }
            try await writer.checkpoint(db)
        }
    }

    func startSync(_ connection: Connection, mode: SyncMode) {
        guard canContinue(connection), !syncing.contains(connection) else { return }
        if let wait = retries[connection]?.blockedUntil, wait > .now { return }
        syncing.insert(connection)
        #if os(iOS)
            let lifetime = BackgroundLifetime()
            let task = Task {
                defer { lifetime.finish() }
                let generation = dbGeneration
                _ = await sync(connection, mode: mode)
                if !appActive, dbGeneration != generation {
                    _ = await finishBackgroundMail(since: generation)
                }
            }
            lifetime.begin(name: "Finish Gmail sync") { task.cancel() }
        #else
            Task { await sync(connection, mode: mode) }
        #endif
    }

    func refreshBackgroundMail() async -> Bool {
        await checkMailboxes(db.connections) { connection in
            guard !self.appActive, self.canNotifyAboutMail,
                let due = self.nextSync(connection, background: true), due <= .now
            else { return true }
            self.syncing.insert(connection)
            return await self.sync(connection, mode: .background)
        }
    }

    private func sync(_ connection: Connection, mode: SyncMode) async -> Bool {
        #if os(iOS)
            let wasReady = db.mailbox(for: connection)?.readyToPrefetch == true
        #endif
        defer {
            syncing.remove(connection)
            #if os(iOS)
                // Persist the first usable cursor while we still have access.
                // The phone can lock before the scene enters the background.
                let firstCursor = !wasReady && db.mailbox(for: connection)?.readyToPrefetch == true
                if mailAvailable, !appActive || (firstCursor && save()) { prepareLockedCheck(connection) }
            #endif
        }
        guard canContinue(connection) else { return false }
        if mode == .labels, !db.hasGmailChanges(for: connection) {
            #if os(macOS)
                guard canPublishReviews(connection) else { return true }
            #else
                return true
            #endif
        }
        var writingLabels = mode == .labels
        do {
            guard let (service, canModify) = try await syncService(for: connection, mode: mode) else { return false }
            if mode != .labels {
                let update = try await collect(connection, using: service, mode: mode)
                guard canContinue(connection) else { return false }
                if mode == .background && db.preferences.refreshMinutes == 0 { return false }
                try apply(update, to: connection, mode: mode)
                #if os(iOS)
                    if mode == .background { connection.lastBackgroundCheck = (.now, false) }
                #endif
            } else if canModify {
                // Regular collection already verifies the credential against the mailbox.
                guard let box = db.mailbox(for: connection) else { return false }
                _ = try await service.verifiedMailbox(previous: box)
            }
            // Also picks up moves made while collecting mail or reconciling a send.
            if db.hasGmailChanges(for: connection) {
                // A read-only background pass can't resolve an outstanding label error.
                if mode == .background { return true }
                writingLabels = true
                guard canModify else {
                    // An older read/send grant can still receive incoming mail.
                    let message = "Reconnect Gmail to sync pending label changes."
                    issues[connection] = message
                    if mode.userInitiated { self.error = "\(accountName(connection)) · \(message)" }
                    retries[connection] = nil
                    return false
                }
                try await pushGmailChanges(connection, using: service)
            }
            #if os(macOS)
                if mode != .background, canPublishReviews(connection, manual: mode == .manual) {
                    try await publishReviews(for: connection, using: service, canModify: canModify)
                    // A user action can arrive while sharing Priority decisions.
                    if canModify, db.hasGmailChanges(for: connection) {
                        writingLabels = true
                        try await pushGmailChanges(connection, using: service)
                    }
                }
            #endif
            guard canContinue(connection) else { return false }
            issues[connection] = nil
            retries[connection] = nil
            return true
        } catch {
            guard canContinue(connection) else { return false }
            syncTokens[connection] = nil
            retries[connection, default: SyncRetry()].failed(error, now: .now)
            let message =
                writingLabels
                ? "Gmail label changes pending. \(error.localizedDescription)" : error.localizedDescription
            issues[connection] = message
            if mode.userInitiated { self.error = "\(accountName(connection)) · \(message)" }
            return false
        }
    }

    private func syncService(for connection: Connection, mode: SyncMode) async throws -> (Service, Bool)? {
        let credential: Credential
        do {
            credential = try await access.read(connection, mode.userInitiated)
        } catch is Vault.InteractionRequired {
            if mode != .background, canContinue(connection) { requireKeychain(connection) }
            return nil
        } catch {
            guard canContinue(connection) else { return nil }
            keychainRequired.remove(connection)
            throw SyncFailure.signIn
        }
        guard canContinue(connection) else { return nil }
        gmailClientIDs[connection] = credential.clientID
        let unlocked = keychainRequired.remove(connection) != nil
        if mode != .labels, mode != .background, let email = db.mailbox(for: connection)?.email,
            unlocked || photos.google[email] == nil
        {
            photos.refresh(account: email, credential: credential, transport: access.transport)
            if unlocked { updateBrandAccess() }
        }
        let token = try await syncToken(for: connection, credential: credential)
        guard canContinue(connection) else { return nil }
        return (
            Service(token: token, transport: access.transport), credential.scopes?.contains(GoogleAccess.mail) != false
        )
    }

    private func collect(_ connection: Connection, using service: Service, mode: SyncMode) async throws -> MailBatch? {
        guard let box = db.mailbox(for: connection) else { throw Problem("Account disconnected.") }
        #if os(iOS)
            // Pull-to-refresh prioritizes the inbox. Resume history when quiet.
            let pull = mode == .manual
            let recent: Service.RecentMail = pull ? .skip : .whenIdle
        #else
            let pull = false
            let recent: Service.RecentMail = .fillBatch
        #endif
        // Keep a durable history checkpoint at least every ten minutes, even
        // when every intervening profile check is idle.
        if mode == .background
            || ((pull || mode == .automatic) && db.preferences.refreshSchedule == .automatic
                && historyDeadline(connection) > .now)
        {
            return try await service.pollMail(box, in: db, recent: recent)
        }
        return try await service.syncMail(previous: box, in: db, older: mode == .earlier, recent: recent)
    }

    func collectMail(_ box: Mailbox, using service: Service, older: Bool = false) async throws -> MailBatch {
        try await service.syncMail(previous: box, in: db, older: older)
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
            } else if !db.hasGmailChanges(for: mailbox.id) {
                notify("\(accountName(mailbox.id)) is up to date")
            }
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
        return statusMailboxes.first {
            $0.importing && !paused($0.id) && issues[$0.id] == nil && !keychainRequired.contains($0.id)
        }
    }
}

// One incoming batch per due account. A slow account shouldn't spend the
// entire iOS refresh window. Structured children inherit expiration.
@MainActor func checkMailboxes(
    _ connections: [Connection], check: @escaping @MainActor @Sendable (Connection) async -> Bool
) async -> Bool {
    await withTaskGroup(of: Bool.self) { group in
        var success = true
        var running = 0
        for connection in connections {
            if running == 2 {
                if await group.next() == false { success = false }
                running -= 1
            }
            guard !Task.isCancelled else { break }
            group.addTask { await check(connection) }
            running += 1
        }
        for await result in group where !result { success = false }
        return success && !Task.isCancelled
    }
}
