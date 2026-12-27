import Foundation
import Observation
import RocketCore
import Synchronization
import Testing

@testable import Rocket

@MainActor struct RefreshTests {
    let home = Mailbox(email: "home@example.org", cursor: "1")
    let work = Mailbox(email: "work@example.org", cursor: "1")
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)

    private func makeInbox(_ transport: Transport) throws -> Model {
        try LocalPaths.prepare(folder)
        let access = AccountAccess(
            read: { [home, work] connection, _ in
                #expect(connection == home.id || connection == work.id)
                return Credential(token: connection == home.id ? "home" : "work")
            }, transport: transport, setLockedAccess: { _, _ in })
        let model = Model(folder: folder, contactPermission: nil, access: access)
        model.db = Inbox()
        model.db.mailboxes = [home, work]
        model.finishWelcome(samples: false)
        return model
    }

    private nonisolated static func response(_ path: String) throws -> Data {
        switch path {
        case "profile": return Data(#"{"emailAddress":"work@example.org","historyId":"2"}"#.utf8)
        case "labels", "threads": return Data("{}".utf8)
        case "history":
            return Data(
                """
                {"historyId":"2","history":[{"messagesAdded":[
                  {"message":{"threadId":"t","id":"m","labelIds":["INBOX"]}}
                ]}]}
                """.utf8)
        case "t": return Data(#"{"messages":[{"id":"m","labelIds":["INBOX","UNREAD"]}]}"#.utf8)
        default: throw Problem("Unexpected request")
        }
    }

    @Test(.timeLimit(.minutes(1))) func slowMailboxCannotStarveOtherAccountsWhenRefreshExpires() async throws {
        defer {
            work.id.lastBackgroundCheck = nil
            try? FileManager.default.removeItem(at: folder)
        }
        let (requests, slow) = AsyncStream.makeStream(of: Void.self)
        let m = try makeInbox(
            Transport { request in
                #expect(request.httpMethod == "GET")
                if request.value(forHTTPHeaderField: "Authorization") == "Bearer home" {
                    slow.yield()
                    try await Task.sleep(for: .seconds(10))
                    throw Problem("The slow request should expire")
                }
                return try Self.response(#require(request.url?.lastPathComponent))
            })
        defer { m.stop() }
        let refresh = Task { await m.runMailRefresh() }
        for await _ in requests { break }
        let delivered = Observations { m.db.mailbox(for: work.id)?.cursor == "2" }
        for await ready in delivered where ready { break }
        #expect(m.syncing == [home.id])
        refresh.cancel()
        #expect(await refresh.value == false)
        #expect(m.syncing.isEmpty && m.issues.isEmpty && m.retries.isEmpty)
        #expect(home.id.lastBackgroundCheck == nil && work.id.lastBackgroundCheck?.locked == false)
        let saved = try m.writer.load()
        #expect(saved.mailbox(for: home.id)?.cursor == "1")
        #expect(saved.mailbox(for: work.id)?.cursor == "2")
        #expect(saved.items.map(\.id) == [work.threadID("t")])
    }

    @Test(.timeLimit(.minutes(1))) func aForegroundCheckInterruptedByLockRetriesOnReturn() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try LocalPaths.prepare(folder)
        let (requests, started) = AsyncStream.makeStream(of: Void.self)
        let (gate, resume) = AsyncStream.makeStream(of: Void.self)
        let locked = Mutex(true)
        let access = AccountAccess(
            read: { _, interactive in
                #expect(!interactive)
                if locked.withLock({ $0 }) {
                    started.yield()
                    for await _ in gate { break }
                    throw Vault.InteractionRequired()
                }
                return Credential(token: "work")
            }, transport: Transport { try Self.response(#require($0.url?.lastPathComponent)) },
            setLockedAccess: { _, _ in })
        let m = Model(folder: folder, contactPermission: nil, access: access)
        defer { m.stop() }
        m.db.mailboxes = [work]
        m.finishWelcome(samples: false)
        m.appActive = true
        m.startSync(work.id, mode: .automatic)
        for await _ in requests { break }
        m.appActive = false
        resume.finish()
        for await done in Observations({ m.syncing.isEmpty }) where done { break }
        #expect(m.keychainRequired.isEmpty && m.issues.isEmpty && m.retries.isEmpty)
        locked.withLock { $0 = false }
        m.becameActive()
        for await done in Observations({ m.syncing.isEmpty }) where done { break }
        #expect(m.db.mailbox(for: work.id)?.cursor == "2")
        #expect(work.id.lastBackgroundCheck == nil)
    }

    @Test func importProgressAndWarningsFollowTheAccountFilter() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let m = try makeInbox(Transport { _ in throw Problem("Unexpected request") })
        defer { m.stop() }
        m.db.mailboxes[0].cursor = ""
        m.db.synced[work.id] = .now
        #expect(m.activeImport?.id == home.id)
        m.filterMailbox(work.email)
        #expect(m.activeImport == nil && m.syncWarning == nil)
        m.issues[home.id] = "Offline"
        #expect(m.syncWarning == nil)
        m.filterMailbox(nil)
        #expect(m.syncWarning == home.id && m.activeImport == nil)
    }

    @Test(.timeLimit(.minutes(1))) func pullChecksOnlySelectedMailboxAndLeavesBackfillToAutomaticSync() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = Mutex<[String]>([])
        let m = try makeInbox(
            Transport { request in
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer work")
                let path = try #require(request.url?.lastPathComponent)
                paths.withLock { $0.append(path) }
                // Once the pull has delivered message m, the next poll is idle.
                if path == "history", request.url?.query?.contains("startHistoryId=2") == true {
                    return Data(#"{"historyId":"2"}"#.utf8)
                }
                return try Self.response(path)
            })
        defer { m.stop() }
        m.appActive = true
        m.syncing.insert(home.id)
        await m.pullToRefresh(only: work.id)
        #expect(m.syncing == [home.id] && m.issues.isEmpty)
        #expect(m.db.mailbox(for: work.id)?.loadingRecent == true)
        paths.withLock { $0.removeAll() }
        await m.pullToRefresh(only: work.id)
        #expect(paths.withLock { $0 } == ["profile"])
        #expect(m.db.mailbox(for: work.id)?.loadingRecent == true)
        m.startSync(work.id, mode: .automatic)
        for await done in Observations({ !m.syncing.contains(work.id) }) where done { break }
        #expect(paths.withLock { $0 }.contains("threads"))
        #expect(m.db.mailbox(for: work.id)?.loadingRecent == false)
        m.syncing.remove(home.id)
    }
}
