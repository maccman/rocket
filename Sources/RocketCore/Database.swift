import Foundation
import SQLite3

/// A private database per local inbox. All writes use one transaction, including
/// the incremental sync cursor, so an interrupted import can always be replayed.
package final class Persistence {
    package let url: URL
    private var previous: [String: Item] = [:]
    private var retiredIDs: [String] = []
    private var rewriteIDs = Set<String>()
    private var hasBaseline = false
    private var discardLegacyEmbeddings = false

    package init(url: URL) {
        self.url = url
    }

    package func load() throws -> Inbox {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            let db = try Database(url)
            guard let packed = try db.query("SELECT data FROM state WHERE id=1").first else {
                throw Problem("Missing inbox database state. The original database has been preserved.")
            }
            let decoder = JSONDecoder()
            var state: Inbox
            do {
                state = try decoder.decode(Inbox.self, from: packed)
            } catch DecodingError.dataCorrupted, DecodingError.typeMismatch {
                // A retired Source fails raw-value decoding, while a retired Connection has an unknown enum key.
                state = try decoder.decode(Inbox.self, from: RetiredServices.migrate(packed))
            }
            for i in state.mailboxes.indices where state.mailboxes[i].localAutomationOnly {
                state.preferences.migrateRestrictedMailbox(state.mailboxes[i].id)
                state.mailboxes[i].localAutomationOnly = false
            }
            state.preferences.autoDraft = false
            #if os(iOS)
                // The per-account pause is now the only sync control. Preserve
                // a previous global opt-out without disabling future accounts.
                if state.preferences.refreshMinutes == 0 {
                    for id in state.connections { state.setPaused(true, for: id) }
                }
                state.preferences.refreshSchedule = .automatic
            #else
                if state.preferences.refreshMinutes != 0 { state.preferences.refreshSchedule = .automatic }
            #endif
            state.preferences.slackSearch = ""
            for name in RetiredServices.names {
                state.preferences.paths[name] = nil
                state.preferences.messageHooks?[name] = nil
                if state.preferences.mcpAccess?[name] != nil { state.preferences.mcpAccess?[name] = nil }
            }
            var retired: [String] = []
            var upgrades = Set<String>()
            state.items = try db.query("SELECT data FROM threads ORDER BY rowid").compactMap { data in
                do {
                    let thread = try decoder.decode(StoredThread.self, from: data)
                    if thread.needsRewrite { upgrades.insert(thread.item.id) }
                    return thread.item
                } catch {
                    guard let row = try? decoder.decode(RetiredServices.Thread.self, from: data),
                        RetiredServices.names.contains(row.source),
                        try !db.query("SELECT id FROM threads WHERE id=? AND data=?", [row.id], blob: data).isEmpty
                    else { throw error }
                    retired.append(row.id)
                    return nil
                }
            }
            for box in state.mailboxes where box.hasAutomaticHistory {
                state.updateMailbox(box.withoutAutomaticHistory(known: state.gmailThreadIDs(for: box)))
            }
            if let archives = state.pendingGmailArchives {
                for archive in archives { state.queueGmailChange(archive.change) }
                state.pendingGmailArchives = nil
            }
            previous = try index(state.items)
            state.reconcileStoredGmail()
            retiredIDs = retired
            rewriteIDs = upgrades
            for i in state.items.indices where state.items[i].bucket == .hidden {
                state.items[i].updateFilteredMailbox()
            }
            #if os(macOS)
                state.migrateReviewQueues()
            #endif
            // Earlier builds saved the prefilled envelope when closing an untouched reply.
            if let outbox = state.outbox {
                state.outbox = outbox.filter { draft in
                    !draft.isBlankReply(to: state.threadID(for: draft).flatMap { previous[$0] })
                }
            }
            // Earlier versions indexed automatically. Clear those vectors atomically
            // with the first save so a locked cache never blocks opening the inbox.
            discardLegacyEmbeddings = state.preferences.semanticSearch == nil
            if discardLegacyEmbeddings { state.preferences.semanticSearch = false }
            hasBaseline = true
            return state
        }
        var state = Inbox()
        state.preferences.onboarding = OnboardingProgress(.welcome, firstRun: true)
        // Offer Google sign-in on first launch. All sources remain off until explicitly enabled.
        state.preferences.selectTriage(.geminiOAuth)
        state.items = Samples.make()
        return state
    }

    private func index(_ items: [Item]) throws -> [String: Item] {
        var result = [String: Item](minimumCapacity: items.count)
        for item in items {
            guard result.updateValue(item, forKey: item.id) == nil else { throw Problem("Duplicate inbox ID.") }
        }
        return result
    }

    package func save(_ state: Inbox) throws {
        let fm = FileManager.default
        let folder = url.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fresh = !fm.fileExists(atPath: url.path)
        let target = fresh ? folder.appendingPathComponent(".inbox-\(UUID().uuidString)") : url
        defer { if fresh { try? fm.removeItem(at: target) } }
        if fresh {
            var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
            #if os(iOS)
                attributes[.protectionKey] = FileProtectionType.complete
            #endif
            guard fm.createFile(atPath: target.path, contents: nil, attributes: attributes) else {
                throw Problem("Couldn’t initialize a private database.")
            }
        }
        if !fresh && !hasBaseline { _ = try load() }
        var changes = try Changes(items: state.items, previous: fresh ? [:] : previous, rewrite: rewriteIDs)
        // Close SQLite before moving the first save into place.
        do {
            let db = try Database(target)
            try db.write("PRAGMA secure_delete=ON")
            try db.transaction {
                if fresh { try db.createSchema() }
                if discardLegacyEmbeddings { try db.write("DROP TABLE IF EXISTS embeddings") }
                if !fresh && !retiredIDs.isEmpty {
                    // Keep local drafts and notes recoverable, outside the active inbox and both indexes.
                    try db.write("CREATE TABLE IF NOT EXISTS retired_threads(id TEXT NOT NULL, data BLOB NOT NULL)")
                    for id in retiredIDs {
                        try db.write("INSERT INTO retired_threads SELECT id, data FROM threads WHERE id=?", [id])
                    }
                    changes.removed += retiredIDs
                    changes.obsoleteIDs += retiredIDs
                }
                var meta = state
                meta.items = []
                let encoder = JSONEncoder()
                try db.write("INSERT OR REPLACE INTO state VALUES(1,?)", blob: encoder.encode(meta))
                try db.apply(changes, to: state.items, encoder: encoder)
            }
        }
        if fresh {
            try fm.moveItem(at: target, to: url)
            previous.removeAll(keepingCapacity: true)
        }
        discardLegacyEmbeddings = false
        // Publish the in-memory baseline only after the whole transaction succeeds.
        hasBaseline = true
        retiredIDs = []
        rewriteIDs = []
        for id in changes.removed { previous[id] = nil }
        previous.reserveCapacity(state.items.count)
        for offset in changes.updated {
            let item = state.items[offset]
            previous[item.id] = item
        }
    }

    package var hasEmbeddings: Bool {
        guard let db = try? Database(url), let rows = try? db.query("SELECT id FROM embeddings LIMIT 1") else {
            return false
        }
        return !rows.isEmpty
    }

    func clearEmbeddings() throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let db = try Database(url)
        try db.write("PRAGMA secure_delete=ON")
        try db.write("DROP TABLE IF EXISTS embeddings")
    }

    // Indexing may finish after a disconnect or edit. Only write vectors for
    // messages that are still part of the committed inbox.
    func cache(_ batch: [VectorCache.Entry]) throws {
        guard hasBaseline else { return }
        let db = try Database(url)
        try db.write("PRAGMA secure_delete=ON")
        try db.transaction {
            try db.write(VectorCache.schema)
            for entry in batch {
                guard let current = previous[entry.id], current.posts == entry.posts, current.title == entry.title
                else { continue }
                try db.write("INSERT OR REPLACE INTO embeddings VALUES(?,?)", [entry.id], blob: entry.data)
            }
        }
    }

    package func search(_ text: String) throws -> Set<String> {
        let tokens = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        guard !tokens.isEmpty else { return [] }
        let query = tokens.prefix(32).map { "\"\($0)\"*" }.joined(separator: " AND ")
        let rows = try Database(url).query("SELECT id FROM search WHERE search MATCH ?", [query])
        return Set(rows.map { String(decoding: $0, as: UTF8.self) }).subtracting(retiredIDs)
    }
}

// Keep legacy source names at the persistence boundary. Never reinterpret a retired
// connection as another account, or discard unrelated data on a decoding error.
private enum RetiredServices {
    static let names: Set<String> = ["Slack", "Linear", "GitHub"]

    struct Thread: Decodable {
        let id: String
        let source: String
    }

    static func migrate(_ data: Data) throws -> Data {
        guard var state = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            var prefs = state["preferences"] as? [String: Any]
        else { return data }

        func retired(_ connection: Any) -> Bool {
            names.contains(JSON(connection)["service"]["_0"].text)
        }
        if let services = state["services"] as? [String] {
            state["services"] = services.filter { !names.contains($0) }
        }
        if let rules = state["rules"] as? [[String: Any]] {
            state["rules"] = rules.filter { !names.contains(JSON($0)["source"].text) }
        }
        // Codable stores dictionaries with Connection keys as alternating keys and values.
        if var synced = state["synced"] as? [Any], synced.count.isMultiple(of: 2) {
            for i in stride(from: 0, to: synced.count, by: 2).reversed() where retired(synced[i]) {
                synced.removeSubrange(i...i + 1)
            }
            state["synced"] = synced
        }
        if let paused = prefs["pausedConnections"] as? [Any] {
            prefs["pausedConnections"] = paused.filter { !retired($0) }
        }
        for key in [
            "decisionSources", "cliSources", "deviceSources", "appleIntelligenceSources",
            "jevSources", "geminiSources", "geminiOAuthSources",
        ] {
            if let sources = prefs[key] as? [String] {
                prefs[key] = sources.filter { !names.contains($0) }
            }
        }
        state["preferences"] = prefs
        return try JSONSerialization.data(withJSONObject: state)
    }
}

/// Changes to read status, priority or pins update a thread without reindexing its text.
private struct Changes {
    var updated: [Int] = []
    var removed: [String] = []
    var obsoleteVectors: [String] = []
    var obsoleteIDs: [String] = []
    var searchable: [Int] = []

    init(items: [Item], previous: [String: Item], rewrite: Set<String>) throws {
        var ids = Set<String>(minimumCapacity: items.count)
        var inserted = 0
        for (offset, item) in items.enumerated() {
            guard ids.insert(item.id).inserted else { throw Problem("Duplicate inbox ID.") }
            if let old = previous[item.id] {
                guard rewrite.contains(item.id) || old != item else { continue }
                updated.append(offset)
                if old.title != item.title || old.posts != item.posts { obsoleteVectors.append(item.id) }
                guard rewrite.contains(item.id) || old.searchText != item.searchText else { continue }
                obsoleteIDs.append(item.id)
            } else {
                inserted += 1
                updated.append(offset)
            }
            searchable.append(offset)
        }
        if ids.count < previous.count + inserted {
            removed = previous.keys.filter { !ids.contains($0) }
            obsoleteIDs.append(contentsOf: removed)
        }
    }
}

// Earlier versions require a Boolean "saved" on every row or the entire inbox fails to load.
// Keep the key on disk for downgrades, outside Item and its sorting logic.
struct StoredThread: Codable {
    let item: Item
    let needsRewrite: Bool
    private enum LegacyKey: String, CodingKey {
        case saved, document, privateAsks, manualFollowUp, ignoredSuggestion, followUpRevision, sentReviewRevision
    }

    init(item: Item) {
        self.item = item
        needsRewrite = false
    }

    init(from decoder: Decoder) throws {
        var item = try Item(from: decoder)
        let legacy = try decoder.container(keyedBy: LegacyKey.self)
        // Preserve user-written text as local notes, separate from the email and any shared requests.
        if let text = try legacy.decodeIfPresent(String.self, forKey: .document),
            !text.trimmed.isEmpty, text != "# \(item.title)\n\n"
        {
            item.notes.append(Post("You", text, at: item.date, id: "legacy-document:\(item.id)"))
        }
        if let reminders = try legacy.decodeIfPresent([String: [Ask]].self, forKey: .privateAsks) {
            for key in reminders.keys.sorted() {
                let date = item.posts.first { $0.id == key }?.date ?? item.date
                for ask in reminders[key] ?? [] {
                    item.notes.append(Post("You", ask.line, at: date, id: ask.id.uuidString))
                    item.linkedResponses = item.linkedResponses?.filter { $0.value != ask.id }
                }
            }
        }
        let oldReason = item.reason
        if item.reason == "Following a team request" { item.reason = "Team request update" }
        if item.reason == "Tracking on this Mac" { item.reason = "Incoming email" }
        needsRewrite =
            item.reason != oldReason || legacy.contains(.document) || legacy.contains(.privateAsks)
            || legacy.contains(.manualFollowUp)
            || legacy.contains(.ignoredSuggestion) || legacy.contains(.followUpRevision)
            || legacy.contains(.sentReviewRevision)
        self.item = item
    }

    func encode(to encoder: Encoder) throws {
        try item.encode(to: encoder)
        var legacy = encoder.container(keyedBy: LegacyKey.self)
        try legacy.encode(false, forKey: .saved)
    }
}

extension Database {
    fileprivate func createSchema() throws {
        try write("CREATE TABLE state(id INTEGER PRIMARY KEY, data BLOB NOT NULL)")
        try write("CREATE TABLE threads(id TEXT PRIMARY KEY, data BLOB NOT NULL)")
        try write("CREATE VIRTUAL TABLE search USING fts5(id UNINDEXED, words)")
        try write("PRAGMA user_version=1")
    }

    fileprivate func apply(_ changes: Changes, to items: [Item], encoder: JSONEncoder) throws {
        try write(VectorCache.schema)
        for id in changes.removed + changes.obsoleteVectors { try write("DELETE FROM embeddings WHERE id=?", [id]) }
        for id in changes.removed { try write("DELETE FROM threads WHERE id=?", [id]) }
        for offset in changes.updated {
            let item = items[offset]
            try write(
                "INSERT INTO threads VALUES(?,?) ON CONFLICT(id) DO UPDATE SET data=excluded.data",
                [item.id], blob: encoder.encode(StoredThread(item: item)))
        }

        // FTS5 stores the thread ID as an unindexed column. Remove a whole batch in one scan.
        if !changes.obsoleteIDs.isEmpty {
            try write("CREATE TEMP TABLE obsolete(id TEXT PRIMARY KEY) WITHOUT ROWID")
            for id in changes.obsoleteIDs { try write("INSERT INTO obsolete VALUES(?)", [id]) }
            try write("DELETE FROM search WHERE id IN (SELECT id FROM obsolete)")
        }
        for offset in changes.searchable {
            let item = items[offset]
            try write("INSERT INTO search(id,words) VALUES(?,?)", [item.id, item.searchText])
        }
    }
}

/// Derived data in the same private file as the inbox. No message or query text.
final class VectorCache {
    static let schema = "CREATE TABLE IF NOT EXISTS embeddings(id TEXT PRIMARY KEY, data BLOB NOT NULL)"
    struct Entry: Sendable {
        let id: String
        let title: String
        let posts: [Post]
        let data: Data
    }
    private let db: Database
    init(_ url: URL) throws { db = try Database(url) }

    func read(_ id: String) -> [String: Data] {
        guard let data = try? db.query("SELECT data FROM embeddings WHERE id=?", [id]).first,
            let vectors = try? PropertyListDecoder().decode([String: Data].self, from: data)
        else { return [:] }
        return vectors
    }
}

final class Database {
    private let handle: OpaquePointer
    private var statements: [String: OpaquePointer] = [:]
    init(_ url: URL) throws {
        var connection: OpaquePointer?
        guard let base = realpath(url.deletingLastPathComponent().path, nil) else {
            throw Problem("Missing inbox directory.")
        }
        defer { free(base) }
        let real = String(cString: base) + "/" + url.lastPathComponent
        let result = sqlite3_open_v2(real, &connection, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW, nil)
        guard result == SQLITE_OK, let connection else {
            let message = String(cString: sqlite3_errmsg(connection))
            sqlite3_close(connection)
            throw Problem("Couldn’t open the inbox database. \(message) \(result)")
        }
        handle = connection
        sqlite3_busy_timeout(handle, 1500)
    }
    deinit {
        for statement in statements.values { sqlite3_finalize(statement) }
        sqlite3_close(handle)
    }

    func transaction(_ body: () throws -> Void) throws {
        try write("BEGIN IMMEDIATE")
        do {
            try body()
            try write("COMMIT")
        } catch {
            try? write("ROLLBACK")
            throw error
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        if let cached = statements[sql] { return cached }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure }
        statements[sql] = statement
        return statement
    }

    private var failure: Problem { Problem("Inbox database error. " + String(cString: sqlite3_errmsg(handle))) }

    func write(_ sql: String, _ values: [String] = [], blob: Data? = nil) throws {
        _ = try query(sql, values, blob: blob)
    }
    func query(_ sql: String, _ values: [String] = [], blob: Data? = nil) throws -> [Data] {
        let statement = try prepare(sql)
        defer {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
        }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            guard sqlite3_bind_text(statement, Int32(index + 1), value, Int32(value.utf8.count), copy) == SQLITE_OK
            else { throw failure }
        }
        if let blob {
            let code = blob.withUnsafeBytes {
                sqlite3_bind_blob(statement, Int32(values.count + 1), $0.baseAddress, Int32($0.count), copy)
            }
            guard code == SQLITE_OK else { throw failure }
        }
        var result = [Data]()
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return result
            case SQLITE_ROW:
                if let bytes = sqlite3_column_blob(statement, 0) {
                    result.append(Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0))))
                }
            default: throw failure
            }
        }
    }
}
