import Foundation
import RocketCore

enum Page: String, Hashable {
    case inbox = "Inbox"
    case drafts = "Drafts"
    case people = "People"
    case later = "Later"
    case hidden = "Hidden"
    case newsletters = "Newsletters"
    case updates = "Updates"
    case promotions = "Promotions"
    case archive = "Archive"
    case search = "Search"
    var supportsAccountFilter: Bool { self != .people }
    var isMailSection: Bool { self == .newsletters || self == .updates || self == .promotions }

    var bucket: Bucket? {
        switch self {
        case .later: .later
        case .hidden: .hidden
        case .archive: .closed
        default: nil
        }
    }
}
enum SettingsSection: Hashable { case general, connections, agents, triage }

enum InboxScope: String, CaseIterable {
    case priority = "Priority"
    case all = "All"
}

struct Route: Equatable {
    var page: Page = .inbox
    var scope: InboxScope?
    var expandedPriority = false
    var thread: String?
    var query = ""
    var filters = InboxFilters()
}

extension InboxFilters {
    var labels: [String] {
        [
            reportsOnly ? "Agent reports" : nil, unreadOnly ? "Unread" : nil, source?.rawValue, mailAccount,
            category?.rawValue,
        ]
        .compactMap { $0 }
    }
}

/// The selected thread and keyboard focus do not change the list behind a conversation.
struct ListRequest: Equatable {
    let page: Page
    let scope: InboxScope
    let now: Date
    let filters: InboxFilters
    let newest: Bool

    init(_ route: Route, newest: Bool, scope: InboxScope, now: Date) {
        page = route.page
        self.scope = scope
        self.now = scope == .all ? .distantPast : now
        filters = route.filters
        self.newest = newest || route.page != .inbox || scope == .all
    }

    // Local edits preserve dates and links. Rebuild if membership or a sort key could have changed.
    func canReplace(_ old: Item, with item: Item, focus: InboxFocus) -> Bool {
        guard old.bucket == item.bucket, old.wake == item.wake,
            filters.matches(old) == filters.matches(item), includes(old) == includes(item)
        else { return false }
        guard scope == .priority else { return true }
        return old.pinned == item.pinned && old.priorityRank(at: now) == item.priorityRank(at: now)
            && focus.assess(old, at: now) == focus.assess(item, at: now)
    }

    func includes(_ item: Item) -> Bool {
        if item.historyOnly == true && page != .search && page != .drafts { return false }
        return switch page {
        case .inbox: item.inInbox  // Inbox.filtered applies Priority membership and ranking together.
        case .drafts: item.hasConversationDraft || !item.draft.isEmpty
        case .newsletters: item.mailKind == .newsletter
        case .updates: item.mailKind == .update
        case .promotions: item.mailKind == .promotion
        case .people: false
        default: true
        }
    }
}

extension Model {
    var preferredInboxScope: InboxScope {
        get { db.preferences.preferAll ? .all : .priority }
        set {
            if newValue != preferredInboxScope { db.preferences.preferAll = newValue == .all }
        }
    }

    var inboxScope: InboxScope {
        guard route.page == .inbox else { return .all }
        return route.scope ?? preferredInboxScope
    }

    func closeSearch() {
        guard route.page == .search else { return }
        while backStack.last?.page == .search { backStack.removeLast() }
        leaveNewMessage()
        back()
    }

    func startSearch() {
        showMailboxPage(.search)
        focusSearch += 1
    }
    // The main window can still be showing a sample when it is hidden or reset.
    func clearSampleNavigation() {
        if pendingSend?.sample == true { cancelPendingSend() }
        if customSnooze?.sample == true { customSnooze = nil }
        let ids = Set(db.items.lazy.filter(\.sample).map(\.id))
        if let thread = route.thread, ids.contains(thread) { route.thread = nil }
        if let selection, ids.contains(selection) { self.selection = nil }
        backStack.removeAll { $0.thread.map(ids.contains) == true }
        forwardStack.removeAll { $0.thread.map(ids.contains) == true }
        if backStack.last == route { backStack.removeLast() }
        forgetUndo { $0.sample || $0.route.thread.map(ids.contains) == true }
    }

    // An implicit inbox scope follows the current preference. History should keep the view we left.
    private var historyRoute: Route {
        var entry = route
        if entry.page == .inbox { entry.scope = inboxScope }
        return entry
    }

    func navigate(_ next: Route) {
        leaveNewMessage()
        quickLookup = nil
        guard route != next else { return }
        backStack.append(historyRoute)
        if backStack.count > 60 { backStack.removeFirst() }
        forwardStack = []
        route = next
        selection = nil
    }
    func back() {
        if newMessage != nil || firstMessage != nil {
            leaveNewMessage()
            return
        }
        if let last = backStack.popLast() {
            forwardStack.append(historyRoute)
            selection = route.thread
            route = last
            if let selection, !rows.contains(where: { $0.id == selection }) { self.selection = nil }
        } else {
            route = Route()
            selection = nil
        }
    }
    func forward() {
        leaveNewMessage()
        if let next = forwardStack.popLast() {
            backStack.append(historyRoute)
            route = next
            selection = nil
        }
    }
    func open(_ id: String, match: MessageMatch.ID? = nil) {
        gmailSearch?.cancelOpening()
        guard let root = lookup(id) else {
            gmailSearch?.open(id, in: self)
            return
        }
        leaveNewMessage()
        if route.thread == id, let match {
            selectedMatch = match
            return
        }
        recentIDs.removeAll { $0 == id }
        recentIDs.insert(id, at: 0)
        recentIDs = Array(recentIDs.prefix(8))
        let timeline = readerPosts(for: root)
        openingUnread = UnreadRange(item: root, posts: timeline)
        markRead(id, through: timeline.last?.id)
        if route.thread != nil {
            route.thread = id
        } else {
            var next = route
            next.thread = id
            navigate(next)
        }
        selectedMatch = match ?? matches(in: root).first?.id
    }

    func readerPosts(for root: Item) -> [Post] {
        guard root.usesTimeline else { return root.posts }
        return Conversation(item: root, linked: conversations.discussions[root.id] ?? [], team: db.team).posts
    }

    private func markRead(_ id: String, through postID: String?) {
        guard let current = lookup(id) else { return }
        // Search previews and historical results never cause an implicit write.
        if current.unread, current.historyOnly != true, route.page != .search {
            for change in readChanges(current, read: true) { queueGmailChange(change) }
        }
        edit(id) {
            $0.unread = false
            $0.lastReadPostID = postID
        }
    }

    private func readChanges(_ item: Item, read: Bool) -> [GmailChange] {
        guard !item.sample, item.source == .gmail else { return [] }
        let threads = [item] + (conversations.discussions[item.id] ?? [])
        if !read {
            let latest = threads.max { $0.date < $1.date } ?? item
            return [db.gmailReadChange(for: latest, read: false) ?? db.gmailReadChange(for: item, read: false)]
                .compactMap { $0 }
        }
        return threads.compactMap { db.gmailReadChange(for: $0, read: true) }
    }

    var canReadReply: Bool { appActive && quickLookup == nil && composing == nil && firstMessage == nil }

    func readVisibleReply(in thread: String, postID: String) {
        // A linked team reply can change the timeline without changing the root revision.
        guard canReadReply, let item, item.id == thread,
            item.unreadReply(in: readerPosts(for: item)) == postID
        else { return }
        markRead(thread, through: postID)
    }

    // An explicit choice in the reader takes precedence over any pending automatic read.
    // Undo restores the dot while keeping the reader's position.
    func setReadStatus(_ item: inout Item, read: Bool) {
        item.unread = !read
        if route.thread == item.id { item.lastReadPostID = readerPosts(for: item).last?.id }
    }

    func step(_ delta: Int) {
        var list = rows
        guard !list.isEmpty else { return }
        let current = gmailSearch?.openingID ?? route.thread ?? selection
        let index = list.firstIndex { $0.id == current } ?? (delta > 0 ? -1 : list.count)
        gmailSearch?.cancelOpening()
        if index + delta >= list.count, delta > 0, priorityRemainder > 0 {
            route.expandedPriority = true
            list = rows
        }
        let id = list[min(max(index + delta, 0), list.count - 1)].id
        if route.thread != nil { open(id) } else { selection = id }
    }
    func toggleRead(_ item: Item) {
        guard let current = visibleItem(item.id), current.revision == item.revision else { return }
        let changes = readChanges(current, read: current.unread)
        var undo = undoableEdit(current, fields: \.unread) { setReadStatus(&$0, read: current.unread) }
        syncChanges(changes, undo: &undo)
        notify(current.unread ? "Marked as read" : "Marked as unread", undo: undo)
        if selection == current.id && route.filters.unreadOnly && current.unread { selection = nil }
    }

    func correctPriority(_ item: Item, to priority: Bool) {
        guard let current = visibleItem(item.id), current.revision == item.revision else { return }
        let history = db.priorityCorrections
        let id = current.id
        let revision = current.revision
        let previous = current.priorityOverride
        var undo = Reversal(route: route, selection: selection, priorityID: id) { model in
            model.db.priorityCorrections = history
            // A linked team reply clears the override without changing the parent Gmail ID.
            guard let latest = model.visibleItem(id), latest.revision == revision, latest.priorityOverride == priority
            else {
                model.notify("Feedback undone. New mail kept in place.")
                return false
            }
            model.edit(id) { $0.priorityOverride = previous }
            return true
        }
        let advance = !priority && inboxScope == .priority && (route.thread ?? selection) == current.id
        let position = advance ? rows.firstIndex { $0.id == current.id } : nil
        guard db.correctPriority(current, to: priority, at: clock) else { return }
        if let change = db.gmailPriorityChange(for: current, to: priority) { syncChanges([change], undo: &undo) }
        if advance {
            if route.thread == current.id { back() }
            if let position, route.thread == nil {
                let remaining = rows
                selection = remaining.isEmpty ? nil : remaining[min(position, remaining.count - 1)].id
            }
        }
        notify(priority ? "Marked as Priority" : "Removed from Priority", undo: undo)
    }

    func togglePin(_ item: Item) {
        guard let current = visibleItem(item.id), current.revision == item.revision, current.inInbox else { return }
        let pinned = current.pinned != true
        var undo = undoableEdit(current, fields: \.pinned) { $0.pinned = pinned ? true : nil }
        if let change = db.gmailPinChange(for: current, pinned: pinned) { syncChanges([change], undo: &undo) }
        notify(pinned ? "Pinned to Priority" : "Unpinned", undo: undo)
    }

    func snooze(_ item: Item, until date: Date?, advance: Bool = false) {
        guard let date, date > .now else {
            notify("Choose a future time to snooze.")
            return
        }
        // The picker can stay open across a refresh or the end of a previous snooze.
        guard let current = visibleItem(item.id), current.revision == item.revision, current.wake == item.wake else {
            notify("This conversation changed. Review it before snoozing.")
            return
        }
        move(current, to: .later, until: date, advance: advance && current.bucket != .later)
    }

    // A confirmed Send & Archive can finish after the reader has moved on.
    // Apply the same move without changing the current selection in that case.
    @discardableResult
    func applyMove(_ current: Item, to bucket: Bucket, until: Date? = nil, rule: Rule? = nil) -> Reversal {
        decisions.cancel(id: current.id)
        if let rule { db.rules.append(rule) }
        let change = db.gmailArchiveChange(for: current, to: bucket)
        let snooze =
            bucket == .later || current.bucket == .later
            ? db.gmailSnoozeChange(for: current, until: until) : nil
        let reopenUnread =
            (change?.archiving == false || (snooze != nil && bucket == .needs))
            && !db.gmailUnreadIDs(for: current).isEmpty
        var undo = undoableEdit(
            current, removingRule: rule?.id, fields: \.bucket, \.wake, \.priority, \.reason,
            \.historyOnly, \.priorityOverride, \.pinned, \.unread, \.archivedGmailIDs
        ) {
            $0.move(to: bucket, until: snooze?.wake ?? until)
            if let change { $0.archivedGmailIDs = change.archiving ? change.messages : nil }
            if reopenUnread { $0.unread = true }
        }
        var changes = [change, snooze].compactMap { $0 }
        if change?.archiving == true {
            if current.pinned == true, let unpin = db.gmailPinChange(for: current, pinned: false) {
                changes.append(unpin)
            }
            if current.priorityOverride != nil, let clear = db.gmailPriorityChange(for: current, to: nil) {
                changes.append(clear)
            }
        }
        syncChanges(changes, undo: &undo)
        return undo
    }

    func move(_ item: Item, to bucket: Bucket, until: Date? = nil, rule: Rule? = nil, advance: Bool = false) {
        guard let current = visibleItem(item.id), current.revision == item.revision else { return }
        let list = rows
        let pos = list.firstIndex { $0.id == item.id } ?? 0
        let undo = applyMove(current, to: bucket, until: until, rule: rule)
        if advance {
            // Search refreshes asynchronously. Search and Drafts can still include the moved thread.
            let candidates = searchRequest == nil ? rows : list
            let next = candidates.dropFirst(pos).first { $0.id != item.id } ?? candidates.prefix(pos).last
            if route.thread == item.id, let next {
                open(next.id)
            } else {
                if route.thread == item.id { back() }
                selection = next?.id
            }
        } else if bucket != .later || item.bucket != .later {
            if route.thread == item.id { back() }
            let remaining = rows
            selection = remaining.isEmpty ? nil : remaining[min(pos, remaining.count - 1)].id
        }
        let unsnoozed = item.bucket == .later && bucket == .needs
        let destination = unsnoozed ? "Inbox" : bucket.label
        if let until {
            notify("Snoozed until " + until.formatted(), symbol: "clock.fill", undo: undo)
        } else {
            notify("Moved to \(destination)", symbol: bucket == .closed ? "archivebox.fill" : "tray.fill", undo: undo)
        }
    }
}
