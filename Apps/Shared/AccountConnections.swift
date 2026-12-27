import Foundation
import RocketCore

extension Model {
    func connect(
        credential: Credential, reconnecting: Connection? = nil, matchesAccount: (String) -> Bool = { _ in true }
    ) async throws {
        guard writable else { throw Problem("The local inbox must be writable to connect an account.") }
        if let reconnecting, !syncing.insert(reconnecting).inserted { throw Problem("Already syncing.") }
        var start: Connection?
        defer {
            if let reconnecting { syncing.remove(reconnecting) }
            if let start {
                #if os(iOS)
                    // Reconnecting can also recreate a missing Keychain item.
                    preparedForLock.remove(start)
                    prepareLockedCheck(start)
                #endif
                startSync(start, mode: .automatic)
            } else if let reconnecting {
                startGmailChanges(reconnecting)
            }
        }
        let prior = reconnecting.flatMap { db.mailbox(for: $0) }
        guard reconnecting == nil || prior != nil else { throw Problem("Account disconnected.") }
        let service = Service(token: credential.token, transport: access.transport)
        let mailbox = try await service.verifiedMailbox(previous: prior)
        try Task.checkCancellation()
        guard matchesAccount(mailbox.email) else {
            throw Problem("This sign-in belongs to a different mailbox. Choose the matching Google account.")
        }
        let connection = mailbox.id
        // Only a missing item is safe to replace without a rollback value.
        var previous: Credential?
        if prior != nil {
            do { previous = try await access.read(connection, true) } catch is Vault.MissingCredential {}
            try Task.checkCancellation()
        }
        var updated = db
        if let prior {
            guard db.mailbox(for: prior.id)?.email == mailbox.email else { throw Problem("Account disconnected.") }
        } else {
            _ = try updated.addMailbox(mailbox)
        }
        let firstConnection = db.mailboxes.isEmpty
        // A hidden choice from older builds must not enable cloud triage on first connect.
        if firstConnection, updated.preferences.triageSources?.contains(.gmail) == true {
            updated.preferences.triageSources?.remove(.gmail)
        }
        // Adding an account from Settings after trying samples should offer the next step.
        if firstConnection, let progress = updated.preferences.onboarding {
            updated.preferences.onboarding = progress.moving(
                to: progress.deferred ? .priority : .gmail, deferred: progress.deferred)
        }
        updated.setPaused(false, for: connection)
        updated.preferences.showSample = false
        if mailbox.preparing { updated.synced[connection] = nil }
        // Only start background work for a connection the inbox can recover.
        try access.save(connection.key, credential)
        do {
            try persistChanges { $0 = updated }
        } catch {
            do {
                if let previous {
                    try access.save(connection.key, previous)
                } else {
                    try access.remove(connection.key)
                }
            } catch {
                gmailClientIDs[connection] = nil
                syncTokens[connection] = nil
                throw Problem("Couldn’t restore the previous sign-in. " + error.localizedDescription)
            }
            throw error
        }
        gmailClientIDs[connection] = credential.clientID
        syncTokens[connection] = nil
        lastIdleCheck[connection] = nil
        selection = nil
        issues[connection] = nil
        keychainRequired.remove(connection)
        retries[connection] = nil
        if firstConnection {
            navigate(Route())
            backStack = []
            forwardStack = []
        }
        if reconnecting != nil { photos.forgetGoogle(account: mailbox.email) }
        updateBrandAccess()
        photos.refresh(account: mailbox.email, credential: credential, transport: access.transport)
        notify("Connected \(accountName(connection))")
        start = connection
    }

    func disconnect(_ connection: Connection) {
        guard writable, let email = db.mailbox(for: connection)?.email, !syncing.contains(connection) else { return }
        if delivery != nil || composing != nil {
            error = "Finish composing or sending before disconnecting this account."
            return
        }
        do {
            try access.remove(connection.key)
            gmailClientIDs[connection] = nil
            syncTokens[connection] = nil
            lastIdleCheck[connection] = nil
            keychainRequired.remove(connection)
            let name = accountName(connection)
            for item in db.items where !item.sample && item.mailAccount == email { summaries.cancel(id: item.id) }
            db.removeConnection(connection)
            #if os(macOS)
                sharingIssues[connection] = nil
            #else
                connection.lastBackgroundCheck = nil
                preparedForLock.remove(connection)
                lockedMailIssues[connection] = nil
                try? lockedMail.remove(connection)
            #endif
            decisions.cancel(source: .gmail, account: email)
            if db.mailboxes.isEmpty {
                if let progress = db.preferences.onboarding {
                    db.preferences.onboarding = progress.moving(to: .gmail, deferred: true)
                }
                summaries.clear(source: .gmail)
                db.preferences.triageSources?.remove(.gmail)
                if route.filters.source == .gmail { route.filters.source = nil }
                route.scope = nil
            }
            for id in jobs.keys where lookup(id) == nil { jobs[id]?.cancel() }
            if route.filters.mailAccount == email { route.filters.mailAccount = nil }
            attachments.clear(account: email)
            photos.forgetGoogle(account: email)
            updateBrandAccess()
            if route.thread != nil && item == nil { route.thread = nil }
            issues[connection] = nil
            retries[connection] = nil
            backStack.removeAll()
            forwardStack.removeAll()
            forgetUndo { _ in true }
            selection = nil
            save()
            notify("Disconnected \(name)")
        } catch { self.error = error.localizedDescription }
    }

    func toggleSync(_ connection: Connection) {
        let pause = !paused(connection)
        do {
            #if os(iOS)
                try persistSyncState(paused: pause, for: connection)
            #else
                try persistChanges { $0.setPaused(pause, for: connection) }
            #endif
        } catch {
            self.error = "Couldn’t change sync. " + error.localizedDescription
            return
        }
        updateBrandAccess()
        if pause {
            syncTokens[connection] = nil
            decisions.cancel(source: .gmail, account: db.mailbox(for: connection)?.email)
        } else {
            #if os(iOS)
                prepareLockedCheck(connection)
            #endif
            refresh(manual: true, only: connection)
        }
    }
    func paused(_ connection: Connection) -> Bool { db.paused(connection) }

}

extension Model {
    func refreshContacts(account: String, connection: Connection) {
        Task {
            do {
                let credential = try await self.access.read(connection, true)
                guard self.db.mailbox(for: account)?.id == connection, !self.paused(connection) else {
                    return
                }
                self.photos.refresh(
                    account: account, credential: credential, transport: self.access.transport)
            } catch { self.error = error.localizedDescription }
        }
    }
}
