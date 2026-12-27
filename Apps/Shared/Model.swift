import RocketCore
import SwiftUI

#if os(macOS)
    import AppKit
    import RocketMetal
#endif

struct ActionNotice: Identifiable {
    let id: UUID
    let text: String
    let symbol: String
    let undo: Reversal?
}

@MainActor @Observable final class Model {
    var db: Inbox {
        didSet {
            let previous = dbGeneration
            dbGeneration &+= 1
            if let edit = localEdit {
                localEdit = nil
                refresh(edit.old, at: edit.position, previous: previous)
            } else {
                cachedMatches.removeAll()
                cachedList = nil
                cachedOverview = nil
                literalEdits = .init(since: dbGeneration)
                scheduleIndex()
            }
            invalidateGmailSearch()
            #if os(macOS)
                messageHooks.checkAccess(in: self)
            #endif
            scheduleSave()
        }
    }
    #if INBOX_BENCHMARK
        @ObservationIgnored var conversationBuilds = 0
        @ObservationIgnored var listBuilds = 0
        @ObservationIgnored var overviewBuilds = 0
        @ObservationIgnored var indexSchedules = 0
    #endif
    // Requests and MCP cursors still see every write, even when their backing indexes can be reused.
    private(set) var dbGeneration = 0
    @ObservationIgnored private var savedGeneration = 0
    @ObservationIgnored private var localEdit: (old: Item, position: Int)?
    @ObservationIgnored var literalEdits = InboxSearch.Edits(since: 0)
    @ObservationIgnored var semanticGeneration = 0
    let finder = InboxSearch()
    #if os(macOS)
        let searchFile: ModelFile
    #endif
    var semantic: SemanticSearch?
    var searchInstalled = false
    var searchDownload: Double?
    var searchFailure: String?
    var searchRemovalFailure: String?
    var removingSearch = false
    @ObservationIgnored var searchTransfer: Task<Void, Never>?
    @ObservationIgnored var indexJob: Task<Void, Never>?
    var searchRevision = 0
    var searchReady = false
    var indexing: (done: Int, total: Int)?
    var related: [String: RelatedMessage] = [:] {
        didSet { cachedMatches.removeAll() }
    }
    var gmailSearch: GmailSearch? {
        didSet { oldValue?.cancel() }
    }
    var quickLookup: Lookup? {
        didSet { if quickLookup != nil { gmailSearch?.cancelOpening() } }
    }
    #if os(macOS)
        let contactBook = ContactBook()
    #endif
    var showingContacts: Bool { route.page == .people && newMessage == nil && firstMessage == nil }
    var recentIDs: [String] = []
    var toggleSidebar = 0
    var searchLimit = 100
    struct SearchRequest: Equatable {
        var query: String
        var filters: InboxFilters
        var generation: Int
        var limit: Int
    }
    var searchRequest: SearchRequest? {
        guard route.page == .search, !route.query.trimmed.isEmpty else { return nil }
        return SearchRequest(query: route.query, filters: route.filters, generation: dbGeneration, limit: searchLimit)
    }
    private var resultsFor: SearchRequest?
    private var results: [Item] = []
    var searching: Bool { searchRequest != nil && searchRequest != resultsFor }
    var hasMore: Bool { !searching && searchRequest != nil && results.count > searchLimit }
    func runSearch() async {
        guard let key = searchRequest else {
            results = []
            related = [:]
            resultsFor = nil
            return
        }
        do {
            try await Task.sleep(for: .milliseconds(35))
            guard key == searchRequest else { return }
            let hits = try await localSearch(key.query, filters: key.filters, limit: key.limit + 1)
            if !Task.isCancelled && key == searchRequest {
                results = hits.items
                related = hits.related
                resultsFor = key
            }
        } catch is CancellationError {} catch { self.error = error.localizedDescription }
    }

    // Resolve only visible search rows, and share the same targets with the open reader.
    @ObservationIgnored private var cachedMatches: [String: [MessageMatch]] = [:]
    var selectedMatch: MessageMatch.ID?
    var searchPhrase: SearchPhrase? {
        route.page == .search ? SearchPhrase(route.query) : nil
    }

    func matches(in item: Item) -> [MessageMatch] {
        guard let phrase = searchPhrase else { return [] }
        let passage = related[item.id]
        if let cached = cachedMatches[item.id] { return cached }
        // A sender lookup targets the actual envelope, even when later mail quotes the address.
        guard item.matchingSender(route.query) == nil else { return [] }
        let conversation = Conversation(item: item, linked: conversations.discussions[item.id] ?? [], team: db.team)
        let hits = conversation.matches(phrase, related: passage)
        cachedMatches[item.id] = hits
        return hits
    }

    var readerSearch: ReaderSearch? {
        guard let phrase = searchPhrase, let item else { return nil }
        let hits = matches(in: item)
        guard !hits.isEmpty else { return nil }
        let index = hits.firstIndex { $0.id == selectedMatch } ?? 0
        return ReaderSearch(thread: item.id, phrase: phrase, matches: hits, index: index)
    }

    var openingUnread: UnreadRange?
    var route = Route() {
        didSet {
            if oldValue.page != route.page || oldValue.query != route.query || oldValue.filters != route.filters {
                gmailSearch = nil
                related = [:]
                selectedMatch = nil
            }
            if oldValue.thread != route.thread {
                selectedMatch = nil
                gmailSearch?.cancelOpening()
                recipientReview = nil
                messageDetailsID = nil
            }
            // Back and Forward restore routes without calling open again.
            if let openingUnread, openingUnread.thread != route.thread { self.openingUnread = nil }
        }
    }
    // Window selection is independent of inbox navigation and its back stack.
    var settingsSection: SettingsSection = .general
    var settingsRequest = 0
    #if os(macOS)
        @ObservationIgnored weak var gmailSheet: AccountSetup?
    #endif
    func showSettings(_ section: SettingsSection) {
        settingsSection = section
        settingsRequest += 1
    }

    var backStack: [Route] = []
    var forwardStack: [Route] = []
    var selection: String?
    var newest: Bool {
        get { db.preferences.priorityNewestFirst == true }
        set { db.preferences.priorityNewestFirst = newValue }
    }
    #if os(macOS)
        let updates = Updates()
        let deviceModel: DeviceModel
    #endif
    let summaries: SummaryQueue
    let decisions: DecisionQueue
    private(set) var notice: ActionNotice?
    private var dismissedSendID: UUID?
    // The delivery job owns the Undo window. Hover and unrelated notices must not change it.
    var toolbarNotice: ActionNotice? {
        guard let pendingSend else { return notice }
        return pendingSend.id == dismissedSendID ? nil : pendingSend.notice
    }
    var message: String? { notice?.text }
    var error: String?
    // Only the current notice offers a button. Keyboard undo survives notices and their timers.
    var reversal: Reversal? { notice?.undo }
    var undoHistory: [Reversal] = []
    var showsAgentNotifications: Bool {
        get { db.preferences.showAgentNotifications != false }
        set { db.preferences.showAgentNotifications = newValue }
    }

    var showKeys = false
    var showSamples = false
    var customSnooze: Item?
    let composeImport = AttachmentImport()
    var composing: MailDraft? {
        didSet {
            if composing?.id != oldValue?.id { composeImport.cancel() }
            if composing != nil {
                gmailSearch?.cancelOpening()
                previewSendID = nil
                recipientReview = nil
                messageDetailsID = nil
            }
        }
    }
    var previewSendID: UUID?
    var firstMessage: OutgoingMessage? {
        guard let id = previewSendID, let outgoing = delivery?.outgoing,
            outgoing.message.id == id, outgoing.message.thread == nil, outgoing.message.intent == nil
        else { return nil }
        return outgoing
    }
    var newMessage: MailDraft? {
        guard let composing, composing.thread == nil else { return nil }
        return composing
    }
    var draftRow: MailDraft? {
        if let newMessage { return newMessage }
        return visibleDrafts.first { $0.thread == nil && $0.intent == nil && $0.attempted == nil && $0.id != posting }
    }
    func closeNewMessage(_ id: UUID) {
        guard let draft = newMessage, draft.id == id, !composeImport.busy else { return }
        db.keep(draft)
        save()
        leaveNewMessage()
    }
    func leaveNewMessage() {
        previewSendID = nil
        if newMessage != nil { composing = nil }
    }
    var delivery: MailDelivery?
    struct RecipientReview: Identifiable {
        let id: Audience
        var unfinished = false
    }
    var recipientReview: RecipientReview?
    var messageDetailsID: String?
    struct ComposeFocus: Equatable {
        let thread: String
        let audience: Audience?
        var reviewRecipients = false
    }
    var focusCompose: ComposeFocus?

    func focusComposer(for item: Item, team: Bool, reviewRecipients: Bool = false) {
        var audience: Audience?
        if item.usesTimeline {
            let conversation = Conversation(item: item, linked: conversations.discussions[item.id] ?? [], team: db.team)
            if reviewRecipients {
                guard let latest = conversation.latestReply, outgoing(in: item)?.message.intent?.audience != latest
                else { return }
                audience = latest
            } else if team {
                guard !conversation.members.isEmpty else { return }
                audience = .team
            } else {
                audience = conversation.replyAudience ?? (conversation.internalOnly ? .team : nil)
                guard audience != nil else { return }
            }
        } else if team {
            return
        }
        if route.thread == nil { open(item.id) }
        focusCompose = ComposeFocus(thread: item.id, audience: audience, reviewRecipients: reviewRecipients)
    }
    var focusSearch = 0
    var restoringGmail = false
    var appActive = false
    var lastIdleCheck: [Connection: Date] = [:]
    @ObservationIgnored var syncTokens: [Connection: SyncToken] = [:]
    // Record the public client ID when a grant is already in use. Account settings
    // can then offer an upgrade without prompting Keychain to read credentials.
    var gmailClientIDs: [Connection: String] = [:]
    var keychainRequired: Set<Connection> = [] {
        didSet { invalidateGmailSearch() }
    }
    var syncing: Set<Connection> = []
    var issues: [Connection: String] = [:]
    var retries: [Connection: SyncRetry] = [:]
    var jobs: [String: Task<Void, Never>] = [:]
    var clock = Date()
    let access: AccountAccess
    let attachments: AttachmentStore
    let photos: Portraits
    let writer: InboxWriter
    let store: Persistence
    #if os(macOS)
        @ObservationIgnored var mcpBridge: MCPBridge?
        @ObservationIgnored var mcpFeed = MCPFeed()
        let messageHooks = MessageHooks()
        var sharingIssues = [Connection: (message: String, retry: Date)]()
    #else
        let lockedMail: LockedMail
        @ObservationIgnored var preparedForLock: Set<Connection> = []
        var lockedMailIssues = [Connection: String]()
    #endif
    @ObservationIgnored var mailNotifications: MailNotifications?
    var notificationThread: String?
    var notificationAccess: MailNotifications.Access?
    var writable = true
    @ObservationIgnored private var saveJob: Task<Void, Never>?
    @ObservationIgnored private var noticeJob: Task<Void, Never>?
    @ObservationIgnored private(set) var noticeDeadline: SuspendingClock.Instant?
    @ObservationIgnored private var noticeRemaining: Duration = .zero

    var reportIssue = false

    @ObservationIgnored private var positions: [String: Int] = [:]
    @ObservationIgnored private var positionsGeneration: Int?
    @ObservationIgnored private var cachedIndex: (generation: Int, value: ConversationIndex)?
    @ObservationIgnored private var cachedOverview: (generation: Int, clock: Date, value: InboxOverview)?
    @ObservationIgnored private var cachedWake: (generation: Int, value: Date?)?

    var nextWake: Date? {
        if let cachedWake, cachedWake.generation == dbGeneration { return cachedWake.value }
        let wake = db.items.lazy.filter { $0.bucket == .later }.compactMap(\.wake).min()
        cachedWake = (dbGeneration, wake)
        return wake
    }
    @ObservationIgnored private var cachedList: CachedList?

    private struct CachedList {
        var generation: Int
        let key: ListRequest
        var items: [Item]
        var positions: [String: Int]?
        // Consecutive keystrokes update the same slot, including a miss in a filtered list.
        var lastEdit: (id: String, row: Int?)?

        mutating func replace(_ item: Item) {
            if let positions {
                if let row = positions[item.id] { items[row] = item }
                return
            }
            if lastEdit?.id != item.id {
                lastEdit = (item.id, items.indices.first { items[$0].id == item.id })
            }
            if let row = lastEdit?.row { items[row] = item }
        }
    }

    init(
        folder: URL = LocalPaths.support,
        contactPermission: ContactPhotoPermission? = ContactPhotoPermission.production(),
        summaries: SummaryQueue = SummaryQueue(), access: AccountAccess = AccountAccess(),
        semantic: SemanticSearch? = nil, decisions: DecisionQueue? = nil, attachments: AttachmentStore? = nil
    ) {
        self.summaries = summaries
        self.access = access
        self.attachments = attachments ?? AttachmentStore(access: access)
        #if os(macOS)
            searchFile = .search(in: folder)
            let classifier = DeviceClassifier(folder: folder)
            deviceModel = DeviceModel(classifier: classifier)
            self.decisions =
                decisions
                ?? DecisionQueue(
                    onDevice: { try await classifier.classify($0) }, credential: Vault.decisionCredential)
        #else
            lockedMail = LockedMail(folder: folder, access: access)
            self.decisions = decisions ?? DecisionQueue(credential: Vault.decisionCredential)
        #endif
        photos = Portraits(folder: folder, permission: contactPermission)
        store = Persistence(url: folder.appendingPathComponent("inbox-v2.sqlite"))
        writer = InboxWriter(url: store.url)
        do { db = try writer.load() } catch {
            db = Inbox()
            writable = false
            self.error =
                "Couldn’t load the inbox. Your data has been preserved and saving is paused.\n\(error.localizedDescription)"
        }
        db.normalizeReportRouting()
        db.protectExistingReplyDrafts()
        db.wakeDue(.now)
        photos.updateLocalAccess(enabled: useMacPhotos)
        restoringGmail = !db.activeMailboxes.isEmpty
        updateBrandAccess()
        #if os(macOS)
            searchInstalled = searchFile.installed
        #else
            // A fresh Mac inbox offers a desktop sign-in. On iOS only an explicit provider choice can enable it.
            switch db.preferences.triage {
            case .local, .appleIntelligence, .gemini, .api, .jev: break
            case .geminiOAuth where GoogleAccess.validProject(db.preferences.geminiProject ?? ""): break
            default: db.preferences.selectTriage(.local)
            }
            searchInstalled = true
        #endif
        if let semantic {
            self.semantic = semantic
        } else if db.preferences.semanticSearch == true {
            setSemanticSearch(searchInstalled)
        }
        // The loaded mailbox cursors are already durable. Normalizing local
        // preferences and drafts doesn't require another write before first paint.
        savedGeneration = dbGeneration
    }

    func updateBrandAccess() {
        let blocked = db.mailboxes.contains { paused($0.id) || keychainRequired.contains($0.id) }
        photos.useBrandLogos = !db.mailboxes.isEmpty && !restoringGmail && !blocked
    }

    var useMacPhotos: Bool {
        #if os(iOS)
            photos.supportsAppleContacts && db.preferences.useMacPhotos == true && !db.connections.isEmpty
        #else
            photos.supportsAppleContacts && db.preferences.useMacPhotos != false && !db.connections.isEmpty
        #endif
    }

    func refreshContactPhotos() async {
        photos.updateLocalAccess(enabled: useMacPhotos)
        if appActive { await photos.requestLocalPhotos() }
    }

    func scheduleSave() {
        saveJob?.cancel()
        saveJob = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(220))
                guard let self, self.writable else { return }
                self.writer.enqueue(self.db) {
                    [weak self] problem in
                    self?.error = "Couldn’t save the inbox. " + problem
                }
            } catch {}
        }
    }

    /// Publish an update only after the writer accepts the complete snapshot.
    /// A failed write leaves both the visible inbox and its pending save intact.
    func persistChanges<Result>(_ update: (inout Inbox) throws -> Result) throws -> Result {
        guard writable else { throw Problem("The inbox is unavailable.") }
        var snapshot = db
        let result = try update(&snapshot)
        try writer.save(snapshot)
        db = snapshot
        savedGeneration = dbGeneration
        saveJob?.cancel()
        return result
    }

    /// A queued save may still fail. Only a completed write can authorize
    /// a background checkpoint or the removal of staged downloads.
    func saveIfNeeded() -> Bool { writable && (savedGeneration == dbGeneration || save()) }

    @discardableResult func save() -> Bool {
        guard writable else { return false }
        saveJob?.cancel()
        do {
            try writer.save(db)
            savedGeneration = dbGeneration
            return true
        } catch {
            self.error = "Couldn’t save changes. \(error.localizedDescription)"
            return false
        }
    }
    func stop() {
        dismissNotice()
        syncTokens.removeAll()
        gmailClientIDs.removeAll()
        gmailSearch = nil
        mailNotifications?.stop()
        #if os(macOS)
            messageHooks.stop()
            mcpBridge = nil
            mcpFeed = MCPFeed()
        #endif
        cancelPendingSend()
        summaries.clear()
        composeImport.cancel()
        attachments.clear()
        decisions.cancel()
        #if os(macOS)
            deviceModel.cancel()
        #endif
        searchTransfer?.cancel()
        indexJob?.cancel()
        for job in jobs.values { job.cancel() }
        save()
    }

    // Offsets survive typing and read flags. Check the ID before using an offset,
    // since a disconnect, sample reset or account change can reorder the inbox.
    private func position(_ id: String) -> Int? {
        if let i = positions[id], db.items.indices.contains(i), db.items[i].id == id { return i }
        // Remote previews are expected misses. Rebuild at most once per generation.
        if positionsGeneration == dbGeneration { return nil }
        positions = db.itemPositions
        positionsGeneration = dbGeneration
        return positions[id]
    }

    func lookup(_ id: String) -> Item? {
        guard let i = position(id) else { return nil }
        return db.items[i]
    }

    func edit(_ id: String, _ change: (inout Item) -> Void) {
        guard let i = position(id) else { return }
        let old = db.items[i]
        var item = old
        change(&item)
        // Only this single-slot write can guarantee the order, directory and sample policy are unchanged.
        // Revalidate all link and semantic inputs, including same-revision envelope updates.
        if old.id == item.id, old.source == item.source, old.sample == item.sample,
            old.mailAccount == item.mailAccount, old.title == item.title, old.posts == item.posts
        {
            localEdit = (old, i)
        }
        db.items[i] = item
    }

    // Keep the single-row update path for the queue and Gmail labels.
    // Neither affects search text, authorship or links between conversations.
    func queueGmailChange(_ change: GmailChange) {
        if let i = position(change.itemID) { localEdit = (db.items[i], i) }
        db.queueGmailChange(change)
        startGmailChanges(change.connection)
    }

    func beginGmailChange(for connection: Connection) -> GmailChange? {
        guard let index = db.pendingGmailChanges?.firstIndex(where: { $0.connection == connection }),
            var change = db.pendingGmailChanges?[index]
        else { return nil }
        if change.attempted { return change }
        change.attempted = true
        if let i = position(change.itemID) { localEdit = (db.items[i], i) }
        db.pendingGmailChanges?[index] = change
        return change
    }

    func finishGmailChange(_ change: GmailChange, result: GmailChangeResult) {
        let i = position(change.itemID)
        // A linked discussion can also have a cached copy of the latest post on its parent.
        if let i, cachedIndex?.value.parent[change.itemID] == nil { localEdit = (db.items[i], i) }
        db.finishGmailChange(change, at: i, result: result)
    }

    private func refresh(_ old: Item, at position: Int, previous: Int) {
        let item = db.items[position]
        if cachedWake?.generation == previous, old.wake == item.wake, old.bucket == item.bucket {
            cachedWake?.generation = dbGeneration
        }
        if positionsGeneration == previous { positionsGeneration = dbGeneration }
        if cachedFocus?.generation == previous { cachedFocus?.generation = dbGeneration }
        // Never promote an index left behind by a bulk change (e.g. disconnect followed by an edit).
        guard cachedIndex?.generation == previous else {
            literalEdits = .init(since: dbGeneration)
            return
        }
        cachedIndex?.value.refreshDiscussion(item)
        cachedIndex?.generation = dbGeneration
        let parent = cachedIndex?.value.parent[item.id]
        cachedMatches[item.id] = nil
        if let parent { cachedMatches[parent] = nil }
        literalEdits.positions.insert(parent.flatMap(self.position) ?? position)
        guard parent == nil, !item.sample || db.preferences.showSample else {
            cachedList?.generation = dbGeneration
            cachedOverview?.generation = dbGeneration
            return
        }
        if let now = cachedOverview?.clock, !item.isNotification || showsAgentNotifications {
            cachedOverview?.value.replace(old, with: item, focus: inboxFocus, now: now)
            cachedOverview?.generation = dbGeneration
        }
        if let key = cachedList?.key {
            guard key.canReplace(old, with: item, focus: inboxFocus) else {
                cachedList = nil
                return
            }
            cachedList?.replace(item)
            cachedList?.generation = dbGeneration
        }
    }

    var item: Item? { route.thread.flatMap(lookup) }
    var activeID: String? { route.thread ?? active?.id }
    var active: Item? {
        if let thread = route.thread { return lookup(thread) }
        let list = rows
        guard let selection else { return list.first }
        return list.first { $0.id == selection } ?? list.first
    }

    var conversations: ConversationIndex {
        if let cachedIndex, cachedIndex.generation == dbGeneration { return cachedIndex.value }
        #if INBOX_BENCHMARK
            conversationBuilds += 1
        #endif
        let index = ConversationIndex(items: db.items, team: db.team, reusing: cachedIndex?.value)
        cachedIndex = (dbGeneration, index)
        return index
    }

    @ObservationIgnored private var cachedFocus: (generation: Int, value: InboxFocus)?
    var inboxFocus: InboxFocus {
        if let cachedFocus, cachedFocus.generation == dbGeneration { return cachedFocus.value }
        let value = InboxFocus(db)
        cachedFocus = (dbGeneration, value)
        return value
    }

    var overview: InboxOverview {
        if let cachedOverview, cachedOverview.generation == dbGeneration, cachedOverview.clock == clock {
            return cachedOverview.value
        }
        #if INBOX_BENCHMARK
            overviewBuilds += 1
        #endif
        let value = InboxOverview(inbox: db, index: conversations, now: clock)
        cachedOverview = (dbGeneration, clock, value)
        return value
    }

    /// Give the first screen a clear end without changing routing, search or read state.
    private var priorityLimit: Int? {
        guard inboxScope == .priority, !route.expandedPriority, route.filters == .init() else { return nil }
        return 12
    }

    var priorityRemainder: Int {
        guard let priorityLimit else { return 0 }
        return max(0, listing.count - priorityLimit)
    }

    var rows: [Item] {
        if let key = searchRequest {
            let local: [Item]
            if resultsFor == key {
                local = Array(results.prefix(searchLimit))
            } else if route.thread != nil, resultsFor?.query == key.query, resultsFor?.filters == key.filters {
                // Opening a result marks it read. Keep the list in place during that refresh.
                local = results.prefix(searchLimit).compactMap { visibleItem($0.id) }
            } else {
                local = []
            }
            guard let gmailSearch else { return local }
            let gmail = gmailSearch.rows(in: self)
            let seen = Set(gmail.map(\.id))
            return gmail + local.filter { !seen.contains($0.id) }
        }
        if route.page == .people { return [] }
        let items = listing
        guard let priorityLimit, items.count > priorityLimit else { return items }
        return Array(items.prefix(priorityLimit))
    }

    private var listing: [Item] {
        let key = ListRequest(route, newest: newest, scope: inboxScope, now: clock)
        if let cachedList, cachedList.generation == dbGeneration, cachedList.key == key { return cachedList.items }
        let showReports = key.page != .inbox || key.filters.reportsOnly || showsAgentNotifications
        #if INBOX_BENCHMARK
            listBuilds += 1
        #endif
        let items = db.filtered(
            bucket: key.page.bucket, filters: key.filters,
            newest: key.newest, index: conversations, priorityAt: key.scope == .priority ? clock : nil,
            including: { key.includes($0) && (showReports || !$0.isNotification) })
        cachedList = CachedList(generation: dbGeneration, key: key, items: items)
        return items
    }

    /// Visibility callbacks can arrive in any order. Reuse the row index as an expanded list scrolls.
    func visiblePriorityRows(_ ids: Set<String>) -> [Item] {
        guard inboxScope == .priority, !ids.isEmpty else { return [] }
        let items = rows
        if priorityLimit != nil { return items.filter { ids.contains($0.id) } }
        if cachedList?.positions == nil {
            var positions = [String: Int](minimumCapacity: items.count)
            for i in items.indices { positions[items[i].id] = i }
            cachedList?.positions = positions
        }
        guard let positions = cachedList?.positions else { return [] }
        return ids.compactMap { positions[$0] }.sorted().map { items[$0] }
    }

    func notify(_ text: String, symbol: String = "info.circle.fill", undo: Reversal? = nil) {
        dismissNotice()
        if let undo, undoHistory.last?.id != undo.id {
            undoHistory.append(undo)
            if undoHistory.count > 30 { undoHistory.removeFirst() }
        }
        let next = ActionNotice(id: UUID(), text: text, symbol: symbol, undo: undo)
        notice = next
        noticeRemaining = .seconds(5)
        setNoticePaused(false, id: next.id)
    }

    func dismissNotice() {
        noticeJob?.cancel()
        noticeJob = nil
        noticeDeadline = nil
        notice = nil
    }

    func dismissToolbarNotice(_ id: UUID) {
        guard toolbarNotice?.id == id else { return }
        if pendingSend != nil {
            dismissedSendID = id
        } else {
            dismissNotice()
        }
    }

    func undoToolbarNotice(_ id: UUID) {
        guard let current = toolbarNotice, current.id == id else { return }
        if pendingSend != nil {
            undoSend(id)
        } else if current.undo != nil {
            undo()
        }
    }

    func setNoticePaused(_ paused: Bool, id: UUID, now: SuspendingClock.Instant = .now) {
        // A previous badge can disappear after another action has replaced it.
        guard notice?.id == id else { return }
        if paused {
            guard let deadline = noticeDeadline else { return }
            noticeRemaining = now.duration(to: deadline)
            noticeDeadline = nil
            noticeJob?.cancel()
        } else if noticeDeadline == nil {
            let deadline = now.advanced(by: noticeRemaining)
            noticeDeadline = deadline
            noticeJob = Task { [weak self] in
                do {
                    try await Task.sleep(until: deadline, clock: .suspending)
                    guard !Task.isCancelled, self?.notice?.id == id else { return }
                    self?.dismissNotice()
                } catch {}
            }
        }
    }

    func write(_ text: String, for id: String) {
        edit(id) {
            $0.draft = text
            $0.draftedBy = nil
        }
    }
    #if os(macOS)
        func export(_ item: Item) {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = String(item.title.replacingOccurrences(of: "/", with: "-").prefix(80)) + ".md"
            panel.canCreateDirectories = true
            if panel.runModal() == .OK, let url = panel.url {
                do {
                    try item.markdown.write(to: url, atomically: true, encoding: .utf8)
                    notify("Markdown saved")
                } catch { self.error = error.localizedDescription }
            }
        }
    #endif
}
