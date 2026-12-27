import Foundation
import RocketCore
import Security
import UIKit

extension Vault {
    static func lockedAccess(_ id: Connection) throws -> Bool {
        var query = query(id.key)
        query[kSecReturnAttributes as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess,
            let protection = (value as? [String: Any])?[kSecAttrAccessible as String] as? String
        else { throw Problem("Couldn’t check Keychain access for this account (\(status)).") }
        return protection == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
    }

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

    var storedAccounts: Set<Connection> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return Set(names.compactMap(UUID.init(uuidString:)).map(Connection.gmail))
    }

    var accounts: Set<Connection> {
        storedAccounts.filter { FileManager.default.fileExists(atPath: checkpoint($0).path) }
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

    /// Leave the account directory as a durable reminder to retry revocation.
    /// Without a checkpoint the worker cannot start or finish a download.
    func invalidate(_ id: Connection) {
        try? FileManager.default.removeItem(at: checkpoint(id))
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
                // An unlock or a pause can overtake a previous history page.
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
    func persistSyncState(paused: Bool, for id: Connection) throws {
        // Revoke access first, but keep pending downloads until the pause commits.
        let restoreAccess = try paused && access.lockedAccess(id)
        if paused {
            try access.setLockedAccess(id, false)
            preparedForLock.remove(id)
        }
        do {
            try persistChanges { $0.setPaused(paused, for: id) }
        } catch {
            if restoreAccess {
                do {
                    try access.setLockedAccess(id, true)
                    preparedForLock.insert(id)
                } catch {
                    lockedMailIssues[id] = error.localizedDescription
                }
            }
            throw error
        }
        if paused { discardLockedCheck(id, revoke: false) }
    }

    private func discardLockedCheck(_ id: Connection, revoke: Bool) {
        preparedForLock.remove(id)
        do {
            if revoke { try access.setLockedAccess(id, false) }
            try lockedMail.remove(id)
            lockedMailIssues[id] = nil
        } catch {
            lockedMail.invalidate(id)
            lockedMailIssues[id] = error.localizedDescription
        }
    }

    /// The mailbox's sync state is the only preference. A checkpoint from
    /// a previous run may contain downloads, but isn't proof of Keychain access.
    func prepareLockedCheck(_ id: Connection) {
        guard UIApplication.shared.isProtectedDataAvailable, backgroundMailEnabled,
            !paused(id), !syncing.contains(id), let box = db.mailbox(for: id), saveIfNeeded()
        else { return }
        do {
            try lockedMail.prepare(box, due: nextSync(id, background: true), blockedUntil: retries[id]?.blockedUntil)
            if !preparedForLock.contains(id) {
                try access.setLockedAccess(id, true)
                preparedForLock.insert(id)
            }
            lockedMailIssues[id] = nil
        } catch {
            // Never leave a runnable checkpoint after a failed setup, even
            // when Keychain itself is unavailable. Retry on the next activation.
            preparedForLock.remove(id)
            try? lockedMail.remove(id)
            try? access.setLockedAccess(id, false)
            lockedMailIssues[id] = error.localizedDescription
        }
    }

    func receiveLockedMail() {
        guard UIApplication.shared.isProtectedDataAvailable, writable else { return }
        let active = backgroundMailEnabled ? db.activeMailboxes.map(\.id) : []
        for id in lockedMail.storedAccounts.subtracting(active) {
            discardLockedCheck(id, revoke: true)
        }
        for id in active where !syncing.contains(id) {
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
            prepareLockedCheck(id)
        }
    }
}
