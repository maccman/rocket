import Foundation
import Observation
import RocketCore

/// Snapshot exactly what the Search Gmail button offers. Database generations,
/// local search results and the history-import picker are deliberately unrelated.
struct GmailQuery: Equatable {
    let text: String
    let accounts: [Connection]
}

extension Model {
    func gmailQuery(from lookup: Lookup? = nil) -> GmailQuery? {
        let filters = route.filters
        if let lookup {
            guard lookup.scope == .all, lookup.action == nil else { return nil }
        } else if route.page != .search {
            return nil
        }
        guard writable, filters.source == nil || filters.source == .gmail, !filters.reportsOnly,
            filters.category == nil, !filters.unreadOnly
        else { return nil }
        let text = (lookup?.query ?? route.query).trimmed
        guard !text.isEmpty else { return nil }
        let boxes = db.activeMailboxes.filter {
            (filters.mailAccount == nil || filters.mailAccount == $0.email) && !keychainRequired.contains($0.id)
        }
        return boxes.isEmpty ? nil : GmailQuery(text: text, accounts: boxes.map(\.id))
    }

    func searchGmail(_ query: GmailQuery, from lookup: Lookup? = nil) {
        guard quickLookup === lookup, gmailQuery(from: lookup) == query else { return }
        if lookup != nil {
            showMailboxPage(.search, query: query.text)
            focusSearch += 1
        }
        guard gmailQuery() == query else { return }
        let search = GmailSearch(query)
        gmailSearch = search
        search.load(in: self)
    }

    func invalidateGmailSearch() {
        if let gmailSearch, gmailSearch.query != gmailQuery() { self.gmailSearch = nil }
    }
}

/// One explicit search, shared by Quick Lookup and the sidebar. Keep results
/// out of Inbox so even starred hits cannot affect sync, badges or automation.
@MainActor @Observable final class GmailSearch {
    let query: GmailQuery
    private var ids: [String] = []
    private var previews: [String: Item] = [:]
    private var pending: [Connection: String]
    private(set) var failures: [Connection: String] = [:]
    private(set) var loading: Task<Void, Never>?
    private(set) var opening: Task<Void, Never>?
    private(set) var openingID: String?
    private(set) var openError: String?

    init(_ query: GmailQuery) {
        self.query = query
        pending = Dictionary(uniqueKeysWithValues: query.accounts.map { ($0, "") })
    }

    var hasMore: Bool { pending.keys.contains { failures[$0] == nil } }

    func cancelOpening() {
        opening?.cancel()
        opening = nil
        openingID = nil
        openError = nil
    }

    func cancel() {
        loading?.cancel()
        loading = nil
        cancelOpening()
    }

    func load(in m: Model, retry: Bool = false) {
        guard m.gmailSearch === self, loading == nil else { return }
        let access = m.access
        loading = Task {
            await withTaskGroup(of: (Connection, Result<GmailSearchPage, Error>).self) { group in
                for account in query.accounts {
                    guard let token = pending[account], (failures[account] != nil) == retry,
                        let box = m.db.mailbox(for: account)
                    else { continue }
                    let shown = previews.values.compactMap { item -> String? in
                        guard item.mailAccount == box.email, case .gmail(let thread, _, _, _) = item.destination
                        else { return nil }
                        return thread
                    }
                    let known = m.db.gmailThreadIDs(for: box).union(shown)
                    let blocked = m.retries[account]?.blockedUntil
                    let text = query.text
                    group.addTask {
                        do {
                            let service = try await Self.service(access, box, blocked: blocked)
                            let page = try await service.searchGmail(
                                text, mailbox: box, known: known, pageToken: token.isEmpty ? nil : token)
                            return (account, .success(page))
                        } catch { return (account, .failure(error)) }
                    }
                }
                for await (account, result) in group {
                    guard !Task.isCancelled, m.gmailSearch === self else { return }
                    switch result {
                    case .success(let page):
                        pending[account] = page.next
                        failures[account] = nil
                        var seen = Set(ids)
                        ids += page.ids.filter { seen.insert($0).inserted }
                        previews.merge(page.previews) { old, _ in old }
                    case .failure(let error):
                        failures[account] = Self.message(error)
                    }
                }
            }
            if !Task.isCancelled { loading = nil }
        }
    }

    // Preserve server matches even for Gmail operators the local index doesn't
    // understand. Prefer the live local copy, including linked team discussions.
    func rows(in m: Model) -> [Item] {
        var seen = Set<String>()
        return ids.compactMap { id in
            let root = m.conversations.parent[id] ?? id
            guard seen.insert(root).inserted else { return nil }
            return m.visibleItem(root) ?? previews[root]
        }
    }

    func open(_ id: String, in m: Model) {
        guard m.gmailSearch === self, let preview = previews[id],
            case .gmail(let thread, _, _, _) = preview.destination,
            let box = m.db.mailbox(for: preview.mailAccount), query.accounts.contains(box.id)
        else { return }
        openingID = id
        opening = Task {
            defer {
                if !Task.isCancelled {
                    openingID = nil
                    opening = nil
                }
            }
            do {
                let service = try await Self.service(m.access, box, blocked: m.retries[box.id]?.blockedUntil)
                _ = try await service.verifiedMailbox(previous: box)
                let item = try await service.thread(thread, account: box.email)
                guard !Task.isCancelled, m.gmailSearch === self else { return }
                // Sync may have won the race. Never replace its revision or local edits.
                if m.lookup(id) == nil {
                    guard var item else {
                        openError = "This conversation is no longer available."
                        return
                    }
                    item.historyOnly = true
                    m.db.items.append(box.localItem(item))
                }
                opening = nil
                m.open(m.conversations.parent[id] ?? id)
            } catch {
                if !Task.isCancelled { openError = Self.message(error) }
            }
        }
    }

    private nonisolated static func service(_ access: AccountAccess, _ box: Mailbox, blocked: Date?) async throws
        -> Service
    {
        try Task.checkCancellation()
        if let blocked, blocked > .now { throw SyncFailure.throttle(blocked.timeIntervalSinceNow) }
        let credential = try await access.read(box.id, false)
        try Task.checkCancellation()
        let token = try await credential.access()
        try Task.checkCancellation()
        return Service(token: token, transport: access.transport)
    }

    // Avoid reflecting a URL (which contains the query) or a provider response.
    private static func message(_ error: Error) -> String {
        switch error {
        case is Vault.InteractionRequired: "Allow Gmail access in Connections."
        case SyncFailure.signIn: "Reconnect Gmail in Connections."
        case SyncFailure.throttle: "Gmail is busy. Try again later."
        case let error as URLError where error.code == .notConnectedToInternet: "Offline. Local search still works."
        default: "Couldn’t load Gmail. Try again."
        }
    }
}

extension Item {
    // Gmail matches any message in a thread, even if somebody else replied last.
    func matchingSender(_ query: String) -> Post? {
        guard source == .gmail, query.contains("@") else { return nil }
        let value = query.trimmed.lowercased()
        let email = value.hasPrefix("from:") ? String(value.dropFirst(5)) : value
        return posts.last { !$0.mine && $0.mail?.from == email }
    }
}
