import Foundation
import RocketCore
import Security
import UIKit

extension Vault {
    /// Change only this account's existing item. Never copy a refresh token,
    /// create a missing credential or relax the protection on a provider key.
    static func setLockedAccess(_ id: Connection, enabled: Bool) throws {
        let protection =
            enabled ? kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly : kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemUpdate(query(id.key) as CFDictionary, [kSecAttrAccessible: protection] as CFDictionary)
        guard status == errSecSuccess || (!enabled && status == errSecItemNotFound) else {
            throw Problem("Couldn’t change Keychain access for this account (\(status)).")
        }
    }
}

/// The locked path never opens the inbox database or instantiates Model.
/// Only a small per-account checkpoint can be read after the first unlock.
/// Mail is written to a new protected file which can't be reopened while locked.
@MainActor struct LockedMail {
    private struct Checkpoint: Codable, Equatable {
        var generation = UUID()
        let email: String
        var cursor: String
        var due: Date?
        var files = [UUID]()
        var blockedUntil: Date?
    }

    let root: URL
    let access: AccountAccess

    init(folder: URL, access: AccountAccess) {
        root = folder.appending(path: "LockedMail", directoryHint: .isDirectory)
        self.access = access
    }

    private func directory(_ id: Connection) -> URL {
        switch id {
        case .gmail(let uuid): root.appending(path: uuid.uuidString, directoryHint: .isDirectory)
        }
    }

    private func checkpoint(_ id: Connection) -> URL { directory(id).appending(path: "check") }

    var accounts: Set<Connection> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return Set(
            names.compactMap(UUID.init(uuidString:)).map(Connection.gmail).filter {
                FileManager.default.fileExists(atPath: checkpoint($0).path)
            })
    }

    private func read(_ id: Connection) throws -> Checkpoint {
        try PropertyListDecoder().decode(Checkpoint.self, from: Data(contentsOf: checkpoint(id)))
    }

    private func write(_ state: Checkpoint, for id: Connection) throws {
        try PropertyListEncoder().encode(state).write(
            to: checkpoint(id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func prepare(_ box: Mailbox, due: Date?, blockedUntil: Date? = nil) throws {
        let folder = directory(box.id)
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        let state = Checkpoint(
            email: box.email, cursor: box.cursor, due: box.readyToPrefetch ? due : nil, blockedUntil: blockedUntil)
        try write(state, for: box.id)
        // Clean up only after the new checkpoint is durable. A crash between
        // writing a download and updating the checkpoint can leave a spare file.
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where UUID(uuidString: file.lastPathComponent) != nil {
            try? FileManager.default.removeItem(at: file)
        }
    }

    func remove(_ id: Connection) throws {
        do { try FileManager.default.removeItem(at: directory(id)) } catch CocoaError.fileNoSuchFile { return }
    }

    private func permitted(_ id: Connection, state: Checkpoint, whileLocked: @MainActor () -> Bool) -> Bool {
        !Task.isCancelled && whileLocked() && (try? read(id)) == state
    }

    func refresh(whileLocked: @escaping @MainActor @Sendable () -> Bool) async -> Bool {
        await checkMailboxes(Array(accounts)) { id in
            guard whileLocked(), !Task.isCancelled, let original = try? read(id) else { return false }
            guard let due = original.due, due <= .now, original.files.count < 8 else { return true }
            var state = original
            do {
                guard case .gmail(let uuid) = id else { return false }
                let box = Mailbox(email: state.email, cursor: state.cursor, connectionID: uuid)
                let credential = try await access.read(id, false)
                guard permitted(id, state: original, whileLocked: whileLocked) else { return false }
                let token = try await credential.refreshed(using: access.transport).token
                // An unlock or an opt-out can overtake a previous history page.
                // Enforce the read-only boundary on every Gmail request.
                let service = Service(
                    token: token,
                    transport: Transport { request in
                        guard request.httpMethod == "GET",
                            await permitted(id, state: original, whileLocked: whileLocked)
                        else { throw CancellationError() }
                        return try await access.transport.fetch(request)
                    })
                let download = try await service.prefetchMail(for: box)
                guard permitted(id, state: original, whileLocked: whileLocked) else { return false }
                if let download {
                    let file = UUID()
                    try PropertyListEncoder().encode(download).write(
                        to: directory(id).appending(path: file.uuidString),
                        options: [.atomic, .completeFileProtectionUnlessOpen])
                    state.files.append(file)
                    state.cursor = download.cursor
                }
                state.due = .now.addingTimeInterval(RefreshSchedule.automatic.interval(active: false))
                state.blockedUntil = nil
                try write(state, for: id)
                id.lastBackgroundCheck = (.now, true)
                return true
            } catch {
                // Keep the protected inbox cursor unchanged. Retry expired
                // history and sign-in issues through the normal unlocked path.
                if permitted(id, state: original, whileLocked: whileLocked) {
                    var retry = SyncRetry()
                    retry.failed(error, now: .now)
                    var delayed = original
                    delayed.due = retry.retryAt
                    delayed.blockedUntil = retry.blockedUntil
                    try? write(delayed, for: id)
                }
                return false
            }
        }
    }

    func consume(_ id: Connection, throttled: (Date) -> Void, apply: (GmailPrefetch) -> Void) {
        guard let state = try? read(id) else { return }
        if let blocked = state.blockedUntil, blocked > .now { throttled(blocked) }
        for file in state.files {
            let url = directory(id).appending(path: file.uuidString)
            guard let data = try? Data(contentsOf: url),
                let page = try? PropertyListDecoder().decode(GmailPrefetch.self, from: data)
            else { break }
            apply(page)
        }
    }
}

extension Model {
    /// Opt in one mailbox at a time. Revert Keychain access before forgetting
    /// the setting so a failed change can always be retried from Settings.
    @discardableResult
    func setLockedChecks(
        _ enabled: Bool, for id: Connection,
        protect: (Connection, Bool) throws -> Void = Vault.setLockedAccess
    ) -> Bool {
        guard lockedChecks.contains(id) != enabled else { return true }
        guard writable, UIApplication.shared.isProtectedDataAvailable, let box = db.mailbox(for: id) else {
            return false
        }
        do {
            if enabled {
                guard backgroundMailEnabled, !paused(id), !syncing.contains(id) else { return false }
                try lockedMail.prepare(
                    box, due: nextSync(id, background: true), blockedUntil: retries[id]?.blockedUntil)
                try protect(id, true)
                lockedChecks.insert(id)
            } else {
                try protect(id, false)
                try lockedMail.remove(id)
                lockedChecks.remove(id)
            }
            scheduleMailRefresh()
            return true
        } catch {
            if enabled { try? lockedMail.remove(id) }
            self.error = "Couldn’t change locked checks. " + error.localizedDescription
            return false
        }
    }

    func setAutomaticChecks(_ enabled: Bool) {
        if !enabled {
            for id in lockedChecks where !setLockedChecks(false, for: id) { return }
        }
        db.preferences.refreshSchedule = enabled ? .automatic : .minutes(0)
        scheduleMailRefresh()
    }

    func prepareLockedCheck(_ id: Connection) {
        guard lockedChecks.contains(id), let box = db.mailbox(for: id) else { return }
        do {
            try lockedMail.prepare(box, due: nextSync(id, background: true), blockedUntil: retries[id]?.blockedUntil)
        } catch {
            // Don't keep using an obsolete checkpoint after a failed update.
            if setLockedChecks(false, for: id) {
                self.error = "Couldn’t prepare locked checks. They’ve been turned off."
            }
        }
    }

    func receiveLockedMail() {
        guard UIApplication.shared.isProtectedDataAvailable, writable else { return }
        for id in lockedChecks where !syncing.contains(id) && !paused(id) {
            let before = dbGeneration
            lockedMail.consume(id) { blocked in
                if (retries[id]?.blockedUntil ?? .distantPast) < blocked {
                    retries[id, default: SyncRetry()].failed(
                        SyncFailure.throttle(blocked.timeIntervalSinceNow), now: .now)
                }
            } apply: { page in
                guard let batch = try? page.resolve(in: db), batch.mailbox.id == id else { return }
                integrate(batch)
                lastIdleCheck[id] = nil
                db.synced[id] = batch.mailbox.syncedAt
            }
            // If storage fails leave the files in place. A restart replays
            // from the last complete database transaction.
            if dbGeneration == before || save() { prepareLockedCheck(id) }
        }
    }
}
