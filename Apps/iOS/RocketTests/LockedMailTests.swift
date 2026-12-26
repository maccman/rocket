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

    @Test func onlyTheSelectedCredentialChangesAccessibilityUntilOptOut() throws {
        try LocalPaths.prepare(folder)
        defer {
            try? Vault.remove(box.id.key)
            try? Vault.remove(home.id.key)
            try? FileManager.default.removeItem(at: folder)
        }
        let m = Model(folder: folder, contactPermission: nil)
        defer { m.stop() }
        m.db = Inbox()
        m.db.mailboxes = [box, home]
        m.finishWelcome(samples: false)
        let unlocked = kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String
        let background = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        try Vault.set(box.id.key, Credential(token: "temporary"))
        try Vault.set(home.id.key, Credential(token: "untouched"))
        #expect(try protection(box.id) == unlocked)
        #expect(m.lockedChecks.isEmpty && m.lockedMail.accounts.isEmpty)
        try #require(m.setLockedChecks(true, for: box.id))
        #expect(m.lockedMail.accounts == [box.id] && m.lockedChecks == [box.id])
        #expect(try protection(box.id) == background)
        #expect(try protection(home.id) == unlocked)
        try Vault.set(box.id.key, Credential(token: "reconnected"))
        #expect(try protection(box.id) == background)
        try #require(m.setLockedChecks(false, for: box.id))
        #expect(try protection(box.id) == unlocked)
        #expect(try Vault.get(box.id.key, interactive: false).token == "reconnected")
        #expect(m.lockedMail.accounts.isEmpty)
        try #require(m.setLockedChecks(true, for: box.id))
        m.setAutomaticChecks(false)
        #expect(try protection(box.id) == unlocked)
        #expect(!m.backgroundMailEnabled && m.lockedChecks.isEmpty)
        #expect(!m.setLockedChecks(true, for: box.id))
        m.setAutomaticChecks(true)
        try #require(m.setLockedChecks(true, for: box.id))
        m.toggleSync(box.id)
        #expect(try protection(box.id) == unlocked)
        #expect(m.paused(box.id) && m.lockedChecks.isEmpty && m.lockedMail.accounts.isEmpty)
        #expect(!m.setLockedChecks(true, for: box.id))
    }

    @Test func keychainFailureDoesNotLeaveAHiddenLockedCheck() throws {
        try LocalPaths.prepare(folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let m = Model(folder: folder, contactPermission: nil)
        defer { m.stop() }
        m.db.mailboxes = [box]
        m.finishWelcome(samples: false)
        func deny(_: Connection, _: Bool) throws { throw Problem("Unavailable") }
        #expect(!m.setLockedChecks(true, for: box.id, protect: deny))
        #expect(m.lockedChecks.isEmpty && m.lockedMail.accounts.isEmpty && m.error != nil)
        try #require(m.setLockedChecks(true, for: box.id, protect: { _, _ in }))
        #expect(!m.setLockedChecks(false, for: box.id, protect: deny))
        #expect(m.lockedChecks == [box.id] && m.lockedMail.accounts == [box.id])
    }

    private func readyModel(access: AccountAccess) async throws -> Model {
        try LocalPaths.prepare(folder)
        let seed = Service(
            token: "seed",
            transport: Transport { request in
                switch request.url?.lastPathComponent {
                case "profile": Data(#"{"emailAddress":"work@example.org","historyId":"1"}"#.utf8)
                case "history": Data(#"{"historyId":"1"}"#.utf8)
                default: Data("{}".utf8)
                }
            })
        let batch = try await seed.syncMail(previous: box, in: Inbox())
        let m = Model(folder: folder, contactPermission: nil, access: access)
        m.db = Inbox()
        m.db.mailboxes = [batch.mailbox]
        m.finishWelcome(samples: false)
        try #require(m.setLockedChecks(true, for: box.id, protect: { _, _ in }))
        return m
    }

    @Test(.timeLimit(.minutes(1))) func disablingWhileARequestIsInFlightCannotRecreateTheCheckpoint() async throws {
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
            })
        let m = try await readyModel(access: access)
        defer { m.stop() }
        let refresh = Task { await m.lockedMail.refresh { true } }
        for await _ in signals { break }
        try #require(m.setLockedChecks(false, for: box.id, protect: { _, _ in }))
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
            })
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
            })
        let service = Service(token: "seed", transport: access.transport)
        let seeded = try await service.syncMail(previous: box, in: Inbox())
        let m = Model(folder: folder, contactPermission: nil, access: access)
        m.db = Inbox()
        m.db.mailboxes = [seeded.mailbox, home]
        m.finishWelcome(samples: false)
        try #require(m.setLockedChecks(true, for: box.id, protect: { _, _ in }))
        m.stop()
        let locked = LockedMail(folder: folder, access: access)
        let original = try Data(contentsOf: m.store.url)
        incoming.withLock { $0 = true }
        requests.withLock { $0.removeAll() }
        #expect(await locked.refresh { true })
        #expect(requests.withLock { $0 } == ["profile", "history", "labels", "t"])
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
        #expect(reopened.db.items.isEmpty && reopened.lockedChecks == [box.id])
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
