import Foundation
import RocketCore
import Security
import Synchronization
import Testing

@testable import Rocket

@MainActor struct LockedMailTests {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let box = Mailbox(email: "work@example.org", cursor: "1")
    let home = Mailbox(email: "home@example.org", cursor: "1")

    private func protection(_ connection: Connection) throws -> String {
        var query = Vault.query(connection.key)
        query[kSecReturnAttributes as String] = true
        var value: CFTypeRef?
        try #require(SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess)
        return try #require((value as? [String: Any])?[kSecAttrAccessible as String] as? String)
    }

    @Test func upgradingSyncsActiveAccountsAndPausingRestoresUnlockOnlyAccess() throws {
        try LocalPaths.prepare(folder)
        defer {
            try? Vault.remove(box.id.key)
            try? Vault.remove(home.id.key)
            try? FileManager.default.removeItem(at: folder)
        }
        let unlocked = kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String
        let background = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        try Vault.set(box.id.key, Credential(token: "temporary"))
        try Vault.set(home.id.key, Credential(token: "untouched"))
        let seed = Model(folder: folder, contactPermission: nil)
        seed.db = Inbox()
        seed.db.mailboxes = [box, home]
        seed.db.setPaused(true, for: home.id)
        seed.finishWelcome(samples: false)
        seed.stop()
        #expect(try protection(box.id) == unlocked)
        // A stale checkpoint must never reactivate a paused account.
        try seed.lockedMail.prepare(home, due: .distantPast)
        try Vault.setLockedAccess(home.id, enabled: true)

        let m = Model(folder: folder, contactPermission: nil)
        defer { m.stop() }
        m.receiveLockedMail()
        m.receiveLockedMail()
        #expect(m.lockedMail.accounts == [box.id] && m.preparedForLock == [box.id])
        #expect(try protection(box.id) == background)
        #expect(try protection(home.id) == unlocked)
        try Vault.set(box.id.key, Credential(token: "reconnected"))
        #expect(try protection(box.id) == background)
        m.toggleSync(box.id)
        #expect(try protection(box.id) == unlocked)
        #expect(try Vault.get(box.id.key, interactive: false).token == "reconnected")
        #expect(!m.backgroundMailEnabled && m.preparedForLock.isEmpty && m.lockedMail.accounts.isEmpty)
        m.receiveLockedMail()
        #expect(m.lockedMail.accounts.isEmpty)
        // A Gmail retry blocks the network, but does not require a second switch.
        m.retries[box.id, default: SyncRetry()].failed(SyncFailure.throttle(300), now: .now)
        m.toggleSync(box.id)
        #expect(m.backgroundMailEnabled && m.lockedMail.accounts == [box.id])
        #expect(try protection(box.id) == background)
        #expect(try protection(home.id) == unlocked)
        m.disconnect(box.id)
        #expect(m.lockedMail.accounts.isEmpty && m.preparedForLock.isEmpty)
        #expect(throws: Problem.self) { try Vault.get(box.id.key, interactive: false) }
    }

    @Test func oldManualModePausesOnlyPreviouslyConnectedAccounts() throws {
        try LocalPaths.prepare(folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let seed = Model(folder: folder, contactPermission: nil)
        seed.db.mailboxes = [box]
        seed.db.preferences.refreshSchedule = .minutes(0)
        seed.stop()
        let access = AccountAccess(setLockedAccess: { _, _ in })
        let m = Model(folder: folder, contactPermission: nil, access: access)
        defer { m.stop() }
        m.receiveLockedMail()
        #expect(m.db.preferences.refreshSchedule == .automatic)
        #expect(m.paused(box.id) && !m.backgroundMailEnabled && m.lockedMail.accounts.isEmpty)
        _ = try m.db.addMailbox(home)
        m.receiveLockedMail()
        #expect(m.backgroundMailEnabled && m.lockedMail.accounts == [home.id])
        try #require(m.save())
        let saved = try m.writer.load()
        #expect(saved.paused(box.id) && !saved.paused(home.id))
    }

    @Test func keychainFailureIsVisibleAndRetryDoesNotNeedAnotherSetting() throws {
        try LocalPaths.prepare(folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let deny = Mutex(true)
        let access = AccountAccess(
            setLockedAccess: { _, _ in
                if deny.withLock({ $0 }) { throw Problem("Unavailable") }
            }, lockedAccess: { _ in true })
        let m = Model(folder: folder, contactPermission: nil, access: access)
        defer { m.stop() }
        m.db.mailboxes = [box]
        m.finishWelcome(samples: false)
        m.receiveLockedMail()
        #expect(m.preparedForLock.isEmpty && m.lockedMail.accounts.isEmpty)
        #expect(m.lockedMailIssues[box.id] != nil && m.error == nil)
        deny.withLock { $0 = false }
        m.receiveLockedMail()
        #expect(m.preparedForLock == [box.id] && m.lockedMailIssues.isEmpty)
        deny.withLock { $0 = true }
        m.toggleSync(box.id)
        #expect(!m.paused(box.id) && m.error != nil && m.lockedMail.accounts == [box.id])
        deny.withLock { $0 = false }
        m.toggleSync(box.id)
        #expect(m.paused(box.id) && m.lockedMail.accounts.isEmpty)
    }

    @Test(arguments: [false, true])
    func failedPausePreservesTheCheckpointAndItsKeychainAccess(relaunch: Bool) async throws {
        try Vault.set(box.id.key, Credential(token: "temporary"))
        defer {
            try? Vault.remove(box.id.key)
            try? FileManager.default.removeItem(at: folder)
        }
        let seed = try await readyModel(access: AccountAccess())
        if relaunch { seed.stop() }
        let m = relaunch ? Model(folder: folder, contactPermission: nil) : seed
        defer { m.stop() }
        let originalProtection = try protection(box.id)
        try #require(originalProtection == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        guard case .gmail(let uuid) = box.id else { return }
        let directory = m.lockedMail.root.appending(path: uuid.uuidString)
        let checkpoint = directory.appending(path: "check")
        let original = try Data(contentsOf: checkpoint)
        let fm = FileManager.default
        try fm.removeItem(at: m.store.url)
        try fm.createDirectory(at: m.store.url, withIntermediateDirectories: true)
        m.toggleSync(box.id)
        #expect(m.error != nil && !m.paused(box.id))
        #expect(try protection(box.id) == originalProtection)
        #expect(try Data(contentsOf: checkpoint) == original)
        // Even a cached success and checkpoint can't grant access on rollback.
        try Vault.setLockedAccess(box.id, enabled: false)
        m.toggleSync(box.id)
        #expect(try protection(box.id) == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
        #expect(m.preparedForLock.isEmpty)
        try fm.removeItem(at: m.store.url)
    }

    @Test func aStalePausedAccountCannotRunWhileKeychainCleanupWaitsForRetry() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let attempts = Mutex(0)
        let access = AccountAccess(
            read: { _, _ in
                Issue.record("Read a paused credential")
                throw Problem("Paused")
            },
            setLockedAccess: { _, enabled in
                guard !enabled else { return }
                try attempts.withLock { count in
                    count += 1
                    if count == 1 { throw Problem("Unavailable") }
                }
            })
        let m = try await readyModel(access: access)
        m.db.setPaused(true, for: box.id)
        m.receiveLockedMail()
        #expect(m.lockedMail.accounts.isEmpty && m.lockedMailIssues[box.id] != nil)
        #expect(await m.lockedMail.refresh { true })
        m.stop()
        let reopened = Model(folder: folder, contactPermission: nil, access: access)
        defer { reopened.stop() }
        reopened.receiveLockedMail()
        reopened.receiveLockedMail()
        #expect(reopened.lockedMail.accounts.isEmpty && reopened.lockedMailIssues.isEmpty)
        #expect(attempts.withLock { $0 } == 2)
    }

    @Test(.timeLimit(.minutes(1))) func inactiveSyncCannotPublishAnUnsavedFirstCursor() async throws {
        try LocalPaths.prepare(folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let access = AccountAccess(
            read: { _, _ in Credential(token: "fixture") },
            transport: Self.emptyMailbox, setLockedAccess: { _, _ in })
        let m = Model(folder: folder, contactPermission: nil, access: access)
        defer { m.stop() }
        m.db.mailboxes = [box]
        let fm = FileManager.default
        try fm.createDirectory(at: m.store.url, withIntermediateDirectories: true)
        m.startSync(box.id, mode: .automatic)
        try await waitForMailSync(m)
        #expect(m.db.mailbox(for: box.id)?.readyToPrefetch == true && m.error != nil)
        #expect(m.lockedMail.accounts.isEmpty)
        m.receiveLockedMail()
        #expect(m.lockedMail.accounts.isEmpty)
        try fm.removeItem(at: m.store.url)
        m.receiveLockedMail()
        #expect(m.lockedMail.accounts == [box.id])
        #expect(try m.writer.load().mailbox(for: box.id)?.readyToPrefetch == true)
    }

    @Test func anUnchangedMailboxCanResumeWithoutRewritingTheInbox() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let access = AccountAccess(setLockedAccess: { _, _ in })
        let seed = try await readyModel(access: access)
        seed.stop()
        let m = Model(folder: folder, contactPermission: nil, access: access)
        defer { m.stop() }
        let fm = FileManager.default
        try fm.removeItem(at: m.store.url)
        try fm.createDirectory(at: m.store.url, withIntermediateDirectories: true)
        m.receiveLockedMail()
        m.receiveLockedMail()
        #expect(m.error == nil && m.preparedForLock == [box.id])
        try fm.removeItem(at: m.store.url)
    }

    private static let emptyMailbox = Transport { request in
        switch request.url?.lastPathComponent {
        case "profile": Data(#"{"emailAddress":"work@example.org","historyId":"1"}"#.utf8)
        case "history": Data(#"{"historyId":"1"}"#.utf8)
        default: Data("{}".utf8)
        }
    }

    private func readyModel(access: AccountAccess) async throws -> Model {
        try LocalPaths.prepare(folder)
        let seed = Service(
            token: "seed",
            transport: Self.emptyMailbox)
        let batch = try await seed.syncMail(previous: box, in: Inbox())
        let m = Model(folder: folder, contactPermission: nil, access: access)
        m.db = Inbox()
        m.db.mailboxes = [batch.mailbox]
        m.finishWelcome(samples: false)
        m.receiveLockedMail()
        try #require(m.preparedForLock == [box.id])
        return m
    }

    @Test(.timeLimit(.minutes(1))) func pausingWhileARequestIsInFlightCannotRecreateTheCheckpoint() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (signals, started) = AsyncStream.makeStream(of: Void.self)
        let (gate, resume) = AsyncStream.makeStream(of: Void.self)
        let access = AccountAccess(
            read: { _, _ in Credential(token: "fixture") },
            transport: Transport { request in
                #expect(request.url?.lastPathComponent == "profile")
                started.yield()
                for await _ in gate { break }
                return Data(#"{"emailAddress":"work@example.org","historyId":"2"}"#.utf8)
            }, setLockedAccess: { _, _ in }, lockedAccess: { _ in true })
        let m = try await readyModel(access: access)
        defer { m.stop() }
        let refresh = Task { await m.lockedMail.refresh { true } }
        for await _ in signals { break }
        m.toggleSync(box.id)
        #expect(m.paused(box.id))
        resume.finish()
        #expect(await refresh.value == false)
        #expect(m.lockedMail.accounts.isEmpty && box.id.lastBackgroundCheck == nil)
        #expect(try m.writer.load().mailbox(for: box.id)?.cursor == "1")
    }

    @Test func lockedRateLimitSurvivesUnlockAndStopsImmediateForegroundRefresh() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let count = Mutex(0)
        let access = AccountAccess(
            read: { _, _ in Credential(token: "fixture") },
            transport: Transport { _ in
                count.withLock { $0 += 1 }
                throw SyncFailure.throttle(300)
            }, setLockedAccess: { _, _ in })
        let m = try await readyModel(access: access)
        defer { m.stop() }
        #expect(await m.lockedMail.refresh { true } == false)
        #expect(await m.lockedMail.refresh { true })
        m.receiveLockedMail()
        m.becameActive()
        #expect(count.withLock { $0 } == 1 && m.syncing.isEmpty)
        #expect((m.retries[box.id]?.blockedUntil ?? .distantPast) > Date.now.addingTimeInterval(290))
        #expect(m.db.mailbox(for: box.id)?.cursor == "1" && box.id.lastBackgroundCheck == nil)
    }

    @Test func aLockedDownloadIsReadOnlyAndMergesAfterRestartWithoutAnotherRequest() async throws {
        try LocalPaths.prepare(folder)
        defer {
            box.id.lastBackgroundCheck = nil
            try? FileManager.default.removeItem(at: folder)
        }
        let requests = Mutex<[String]>([])
        let incoming = Mutex(false)
        let date = String(Int(Date.now.timeIntervalSince1970 - 20) * 1000)
        let access = AccountAccess(
            read: { [box] id, interactive in
                #expect(!interactive && id == box.id)
                return Credential(token: "secret-credential")
            },
            transport: Transport { request in
                #expect(request.httpMethod == "GET")
                let path = try #require(request.url?.lastPathComponent)
                requests.withLock { $0.append(path) }
                let hasMail = incoming.withLock { $0 }
                switch path {
                case "profile":
                    return Data(#"{"emailAddress":"work@example.org","historyId":"\#(hasMail ? "2" : "1")"}"#.utf8)
                case "threads": return Data("{}".utf8)
                case "labels": return Data(#"{"labels":[{"id":"L","name":"Rocket/Auto Priority","type":"user"}]}"#.utf8)
                case "messages": return Data("{}".utf8)
                case "history":
                    if !hasMail { return Data(#"{"historyId":"1"}"#.utf8) }
                    return Data(
                        """
                        {"historyId":"2","history":[{"messagesAdded":[
                          {"message":{"threadId":"t","id":"a","labelIds":["INBOX","L"]}}
                        ]}]}
                        """.utf8)
                case "t":
                    return Data(
                        """
                        {"messages":[{"id":"a","snippet":"Private mail","internalDate":"\(date)","labelIds":["INBOX","UNREAD","L"]}]}
                        """.utf8)
                default: throw Problem("Unexpected request")
                }
            }, setLockedAccess: { _, _ in })
        let service = Service(token: "seed", transport: access.transport)
        let seeded = try await service.syncMail(previous: box, in: Inbox())
        let m = Model(folder: folder, contactPermission: nil, access: access)
        m.db = Inbox()
        m.db.mailboxes = [seeded.mailbox, home]
        m.db.setPaused(true, for: home.id)
        m.finishWelcome(samples: false)
        m.receiveLockedMail()
        try #require(m.preparedForLock == [box.id])
        m.stop()
        let locked = LockedMail(folder: folder, access: access)
        let original = try Data(contentsOf: m.store.url)
        incoming.withLock { $0 = true }
        requests.withLock { $0.removeAll() }
        #expect(await locked.refresh { true })
        #expect(requests.withLock { $0 } == ["profile", "history", "t", "labels"])
        #expect(try Data(contentsOf: m.store.url) == original)
        guard case .gmail(let uuid) = box.id else { return }
        let directory = locked.root.appending(path: uuid.uuidString)
        let checkpoint = try Data(contentsOf: directory.appending(path: "check"))
        #expect(checkpoint.range(of: Data("Private mail".utf8)) == nil)
        #expect(checkpoint.range(of: Data("secret-credential".utf8)) == nil)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        #expect(files.count == 2)
        #if !targetEnvironment(simulator)
            // The simulator returns no protection attributes for either file.
            for file in files {
                let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
                let protection = attributes[.protectionKey] as? FileProtectionType
                let expected: FileProtectionType =
                    file.lastPathComponent == "check" ? .completeUntilFirstUserAuthentication : .completeUnlessOpen
                #expect(protection == expected)
            }
        #endif
        #expect(box.id.lastBackgroundCheck?.locked == true)
        requests.withLock { $0.removeAll() }
        let reopened = Model(folder: folder, contactPermission: nil, access: access)
        defer { reopened.stop() }
        #expect(reopened.db.items.isEmpty && reopened.lockedMail.accounts == [box.id])
        reopened.receiveLockedMail()
        reopened.receiveLockedMail()
        let saved = try reopened.writer.load()
        #expect(saved.mailbox(for: box.id)?.cursor == "2" && saved.mailbox(for: home.id)?.cursor == "1")
        #expect(saved.items.map(\.id) == [box.threadID("t")])
        #expect(saved.items.first?.posts.last?.text == "Private mail")
        #expect(saved.items.first?.sharedPriority == true && reopened.badgeUnread == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["check"])
        #expect(requests.withLock { $0 }.isEmpty)
    }
}
