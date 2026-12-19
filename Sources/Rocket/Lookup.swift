import RocketCore
import SwiftUI

enum LookupScope: String, CaseIterable {
    case all = "All"
    case people = "People"
    case agents = "Agents"
    case archive = "Archive"
    case commands = "Commands"
}

enum LookupLocation: Hashable {
    case inbox(InboxScope)
    case archive

    var title: String {
        switch self {
        case .inbox(let scope): scope.rawValue
        case .archive: Page.archive.rawValue
        }
    }

    var symbol: String {
        switch self {
        case .inbox(.priority): "tray"
        case .inbox(.all): "tray.full"
        case .archive: "archivebox"
        }
    }
}

enum DestinationCommand: Hashable {
    case newMessage
    case go(LookupLocation)
    case settings, sidebar, drafts, people, later, newsletters, updates, promotions, connections
    func label(compact: Bool) -> String {
        switch self {
        case .drafts: Page.drafts.rawValue
        case .people: "People"
        case .later: "Later"
        case .newsletters: "Newsletters"
        case .updates: "Updates"
        case .promotions: "Promotions"
        case .connections: "Connections"
        case .newMessage: "New Message"
        case .go(let place): "Go to " + place.title
        case .settings: "Inbox Settings"
        case .sidebar: compact ? "Expand Sidebar" : "Show Avatars Only"
        }
    }
    var symbol: String {
        switch self {
        case .drafts: "doc.text"
        case .people: "person.2"
        case .later: "clock"
        case .newsletters: "newspaper"
        case .updates: "bell"
        case .promotions: "tag"
        case .connections: "link"
        case .newMessage: "square.and.pencil"
        case .go(let place): place.symbol
        case .settings: "gearshape"
        case .sidebar: "sidebar.left"
        }
    }
    var keys: [String] {
        switch self {
        case .connections: Shortcut.connections.keycaps
        case .drafts: Shortcut.drafts.keycaps
        case .newsletters: Shortcut.newsletters.keycaps
        case .updates: Shortcut.updates.keycaps
        case .promotions: Shortcut.promotions.keycaps
        case .people, .later: []
        case .newMessage: Shortcut.newMessage.keycaps
        case .go(.inbox(.priority)): Shortcut.priority.keycaps
        case .go(.inbox(.all)): Shortcut.all.keycaps
        case .go(.archive): Shortcut.archive.keycaps
        case .settings: Shortcut.settings.keycaps
        case .sidebar: Shortcut.toggleSidebar.keycaps
        }
    }
    var aliases: String {
        switch self {
        case .newMessage: "compose write email"
        case .go(.inbox(.priority)): "open view inbox"
        case .go(.inbox(.all)): "open view inbox stream"
        case .go(.archive): "open view"
        case .promotions: "cold outreach pitches marketing offers"
        case .settings: "preferences configure"
        case .sidebar: "collapse compact minify avatars"
        default: ""
        }
    }
}

enum LookupAction: String, CaseIterable {
    case open = "Open Conversation"
    case reply = "Reply"
    case team = "Discuss with Team"
    case priority = "Mark as Priority"
    case notPriority = "Not Priority"
    case pin = "Pin to Priority"
    case unpin = "Unpin"
    case archive = "Archive"
    case restore = "Restore"
    var symbol: String {
        switch self {
        case .open: "bubble.left"
        case .reply: "arrowshape.turn.up.left"
        case .team: "person.2"
        case .priority: "arrow.up.circle"
        case .notPriority: "arrow.down.circle"
        case .pin: "pin"
        case .unpin: "pin.slash"
        case .archive: "archivebox"
        case .restore: "tray.and.arrow.up"
        }
    }
}

struct LookupRow: Identifiable {
    enum Target: Hashable {
        case chat(String)
        case command(DestinationCommand)
    }
    let id: Target
    let title: String
    let subtitle: String
    let location: LookupLocation?
    let group: String
    var conversationID: String? {
        if case .chat(let id) = id { return id }
        return nil
    }
}

@Observable @MainActor final class Lookup {
    var query = "" { didSet { resetSelection() } }
    var scope: LookupScope = .all { didSet { resetSelection() } }
    var selection: LookupRow.Target?
    var action: LookupAction?
    func resetSelection() {
        selection = nil
        action = nil
    }

    func selected(_ rows: [LookupRow]) -> LookupRow? {
        rows.first { $0.id == selection } ?? rows.first
    }
    func step(_ direction: Int, rows: [LookupRow], actions: [LookupAction]) {
        if let action, !actions.isEmpty {
            let index = actions.firstIndex(of: action) ?? 0
            self.action = actions[(index + direction + actions.count) % actions.count]
        } else if !rows.isEmpty {
            let index = rows.firstIndex { $0.id == selection } ?? 0
            selection = rows[(index + direction + rows.count) % rows.count].id
        }
    }
    func toggleActions(for row: LookupRow?) {
        guard let row, row.conversationID != nil else { return }
        selection = row.id
        action = action == nil ? .open : nil
    }

    struct Request: Equatable {
        var query: String
        var scope: LookupScope
        var account: String?
        var generation: Int
    }
    private var hits: [String] = []
    private(set) var related: [String: RelatedMessage] = [:]
    private var completed: Request?
    private(set) var searching = false

    func request(in m: Model) -> Request {
        Request(
            query: query.trimmed, scope: scope,
            account: scope == .all ? m.route.filters.mailAccount : nil, generation: m.dbGeneration)
    }

    func current(in m: Model) -> Bool { completed == request(in: m) }

    func search(in m: Model) async {
        let key = request(in: m)
        guard key.scope != .commands else {
            searching = false
            return
        }
        searching = completed != key
        let filter: InboxSearch.Scope
        switch key.scope {
        case .people: filter = .people
        case .agents: filter = .agents
        case .archive: filter = .archive
        default: filter = .all
        }
        do {
            if !key.query.isEmpty { try await Task.sleep(for: .milliseconds(40)) }
            guard key == request(in: m) else { return }
            var filters = InboxFilters()
            filters.mailAccount = key.account
            let rows = try await m.localSearch(
                key.query, filters: filters, limit: key.query.isEmpty && key.scope == .all ? 4 : 48, scope: filter)
            guard !Task.isCancelled, key == request(in: m) else { return }
            hits = rows.items.map(\.id)
            related = rows.related
            completed = key
            searching = false
        } catch is CancellationError {
        } catch {
            searching = false
            m.error = error.localizedDescription
        }
    }

    func rows(in m: Model, compact: Bool) -> [LookupRow] {
        let key = request(in: m)
        let initial = key.query.isEmpty && scope == .all
        var rows: [LookupRow] = []
        var suggestions: [LookupRow] = []
        if scope != .commands {
            guard completed == key else { return [] }
            let focus = m.inboxFocus
            let ids = initial ? m.recentIDs + hits : hits
            var seen: Set<String> = []
            for id in ids where seen.insert(id).inserted {
                guard let item = m.visibleItem(id), key.account == nil || key.account == item.mailAccount else {
                    continue
                }
                let place: LookupLocation? =
                    item.bucket == .closed
                    ? .archive : item.inInbox ? .inbox(focus.includes(item, at: m.clock) ? .priority : .all) : nil
                let account = m.db.mailboxes.count > 1 && !item.sample ? item.mailAccount : nil
                let subtitle = [account, item.title, item.decision?.category.rawValue].compactMap { $0 }.joined(
                    separator: " · ")
                if related[id] != nil {
                    suggestions.append(
                        LookupRow(
                            id: .chat(id), title: m.conversationName(for: item), subtitle: subtitle,
                            location: place, group: "Related by meaning"))
                } else {
                    rows.append(
                        LookupRow(
                            id: .chat(id),
                            title: item.matchingSender(key.query)?.author ?? m.conversationName(for: item),
                            subtitle: subtitle,
                            location: place,
                            group: initial ? "Recent conversations" : "Conversations"))
                }
                if initial && rows.count == 4 { break }
            }
        }
        if scope == .commands || scope == .all {
            let commands: [DestinationCommand] = [
                .newMessage, .go(.inbox(.priority)), .go(.inbox(.all)), .go(.archive),
                .drafts, .people, .later, .newsletters, .updates, .promotions, .settings, .connections,
                .sidebar,
            ]
            let words = key.query.split(whereSeparator: \.isWhitespace)
            for cmd in commands {
                let title = cmd.label(compact: compact)
                guard words.allSatisfy({ (title + " " + cmd.aliases).localizedStandardContains($0) }) else { continue }
                rows.append(LookupRow(id: .command(cmd), title: title, subtitle: "", location: nil, group: "Commands"))
            }
        }
        return rows + suggestions
    }
}

extension Model {
    func toggleLookup() {
        quickLookup = quickLookup == nil ? Lookup() : nil
    }

    func priorityAction(_ item: Item) -> LookupAction? {
        guard item.canCorrectPriority else { return nil }
        return inboxFocus.includes(item, at: clock) ? .notPriority : .priority
    }

    func choices(_ row: LookupRow?) -> [LookupAction] {
        guard let id = row?.conversationID, let item = visibleItem(id) else { return [] }
        var choices: [LookupAction] = [.open]
        if item.usesTimeline {
            let conversation = Conversation(item: item, linked: conversations.discussions[id] ?? [], team: db.team)
            if conversation.replyAudience != nil || conversation.internalOnly && !conversation.members.isEmpty {
                choices.append(.reply)
            }
            if !conversation.members.isEmpty && !conversation.internalOnly { choices.append(.team) }
        } else if item.source == .gmail {
            choices.append(.reply)
        }
        if let action = priorityAction(item) { choices.append(action) }
        if item.inInbox { choices.append(item.pinned == true ? .unpin : .pin) }
        choices.append(item.bucket == .closed ? .restore : .archive)
        return choices
    }

    func performLookup(_ row: LookupRow?, action: LookupAction = .open) {
        guard let row else { return }
        switch row.id {
        case .command(let cmd):
            quickLookup = nil
            switch cmd {
            case .newMessage: compose()
            case .go(.inbox(let scope)): chooseScope(scope)
            case .go(.archive): showMailboxPage(.archive)
            case .settings: showSettings(.general)
            case .sidebar: toggleSidebar += 1
            case .drafts: showMailboxPage(.drafts)
            case .people: showMailboxPage(.people)
            case .later: showMailboxPage(.later)
            case .newsletters: showMailboxPage(.newsletters)
            case .updates: showMailboxPage(.updates)
            case .promotions: showMailboxPage(.promotions)
            case .connections: showSettings(.connections)
            }
        case .chat(let id):
            guard let item = visibleItem(id), choices(row).contains(action) else { return }
            if action == .open, let lookup = quickLookup, let match = lookup.related[id] {
                guard lookup.current(in: self) else { return }
                let key = lookup.request(in: self)
                var next = Route(page: .search, query: key.query)
                next.filters.mailAccount = key.account
                navigate(next)
                related[id] = match
                open(id, match: .post(match.post.id))
                return
            }
            if action == .open, let lookup = quickLookup, lookup.scope == .all,
                let match = item.matchingSender(lookup.query), match.id != item.posts.last?.id
            {
                // The normal inbox reader can collapse the message that matched.
                showMailboxPage(.search, query: lookup.query.trimmed)
                open(id)
                return
            }
            quickLookup = nil
            switch action {
            case .open, .reply, .team:
                openFromLookup(item)
                if action != .open { focusComposer(for: item, team: action == .team) }
            case .priority, .notPriority: correctPriority(item, to: action == .priority)
            case .pin, .unpin: togglePin(item)
            case .archive: move(item, to: .closed)
            case .restore: move(item, to: .needs)
            }
        }
    }
}
