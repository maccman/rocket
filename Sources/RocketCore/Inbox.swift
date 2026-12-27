import Foundation

package enum Source: String, Codable, Sendable, CaseIterable, Identifiable {
    case gmail = "Gmail"
    case claude = "Claude"
    case codex = "Codex"
    case local = "Local"

    package var id: String { rawValue }
    package var agent: Bool { self == .claude || self == .codex || self == .local }
    package static let agents: [Self] = [.claude, .codex]
}

package enum Bucket: String, Codable, CaseIterable, Sendable {
    case needs = "Needs you"
    case active = "In progress"
    case closed = "Closed"
    // Preserve the stored value for existing messages and rules.
    case inbox = "Worth seeing"
    case promotions = "Promotions"
    case hidden = "Hidden"
    case later = "Later"
    package var isFiltered: Bool { self == .hidden || self == .promotions }
    package var label: String {
        switch self {
        case .inbox: "Inbox"
        case .closed: "Archive"
        default: rawValue
        }
    }
}

package struct Post: Identifiable, Codable, Sendable, Equatable {
    package var id: String
    package var author: String
    package var text: String
    package var date: Date
    package var mine: Bool
    package var subject: String?
    package var mail: Envelope?
    package var avatarEmail: String? {
        guard let mail else { return nil }
        if mine { return mail.to.count == 1 ? mail.to.first : nil }
        return mail.from.isEmpty ? nil : mail.from
    }

    package init(
        _ author: String, _ text: String, at date: Date = .now, mine: Bool = false, id: String = UUID().uuidString
    ) {
        self.id = id
        self.author = author
        self.text = text
        self.date = date
        self.mine = mine
    }
}

/// Destination metadata is supplied by the connector, never parsed from a model response.
package enum Destination: Codable, Equatable, Sendable {
    case gmail(thread: String, to: String, messageID: String, subject: String)
    case sample, agent
}

package struct Item: Identifiable, Codable, Sendable, Equatable {
    package var id: String
    package var source: Source
    package var sender: String
    package var title: String
    package var context: String
    package var posts: [Post]
    package var destination: Destination
    package var link: URL?
    package var revision: String
    package var bucket: Bucket = .needs
    package var reason: String = ""
    package var priority: Int = 3
    package var reportStatus: RunStatus?
    package var reportAttention: ReportAttention?
    package var changesOnly: Bool?
    package var decision: InboxDecision?
    package var mailAccount: String?
    // Remember which messages to put back on Reopen, even after a label-only refresh.
    package var archivedGmailIDs: [String]?
    package var mailSignals: MailSignals?
    var knownCorrespondent: Bool?
    // Set only for this exact Gmail history event or a confirmed send.
    var confirmedArrival: Bool?
    // Treat imported mail separately from live arrivals when ranking Priority.
    package internal(set) var initialGmailImport: Bool?
    var outreachCheckedRevision: String?
    var mailRoute: MailRoute?
    // Older mail requested from Search should not count as a new inbox arrival.
    package var historyOnly: Bool?
    package var replyProposal: ReplyProposal?
    package var tags: [String]?
    var agentUpdates: AgentUpdates?
    package var conversationDrafts: [String: String]?
    var conversationFiles: [String: [MailFile]]?
    package var draftRecipients: [String: ConversationRecipients]?
    package var teamTo: [String]?
    package var linkedResponses: [String: UUID]?
    package var unread = true
    package var lastReadPostID: String?
    package var initialUnreadPostID: String?
    package var wake: Date?
    package var draft: String = ""
    package var draftedBy: String?
    package var notes: [Post] = []
    package var pinned: Bool?
    // This belongs only to this revision. Never copy to a new reply.
    package var priorityOverride: Bool?
    // An automatic review is never a correction or a routing rule.
    package internal(set) var sharedPriority: Bool?
    package var inInbox: Bool { historyOnly != true && [.needs, .active, .inbox].contains(bucket) }
    package var isNotification: Bool { id.hasPrefix("report:") || id.hasPrefix("notification:") }
    package var sample: Bool { destination == .sample }
    package var searchText: String {
        var text =
            "\(sender) \(source.rawValue) \(title) \(context) \(draft) \(decision?.category.rawValue ?? "")"
        for post in posts {
            if let from = post.mail?.from { text += " \(from)" }
        }
        if let conversationDrafts {
            for value in conversationDrafts.values.sorted() { text += " \(value)" }
        }
        for post in posts {
            text += " \(post.subject ?? "") "
            text += post.text
            for file in post.mail?.visibleAttachments ?? [] { text += " " + file.name }
        }
        for tag in tags ?? [] { text += " " + tag }
        for note in notes { text += " \(note.text)" }
        return text
    }
    package var preview: String {
        (posts.last?.readableText ?? "").singleLine
    }
    package var date: Date { posts.last?.date ?? .distantPast }
    package var avatarEmail: String? { posts.last?.avatarEmail }
    package var correspondent: String {
        if case .gmail(_, let email, _, _) = destination { return email }
        return sender
    }
    package func canSend(reviewed: Item) -> Bool {
        !source.agent && !draft.trimmed.isEmpty && id == reviewed.id && source == reviewed.source
            && revision == reviewed.revision && destination == reviewed.destination && draft == reviewed.draft
    }
    package var markdown: String {
        var lines = [
            "# \(title)",
            [source.rawValue, context, link?.absoluteString].compactMap { $0 }.filter { !$0.isEmpty }.joined(
                separator: " · "),
        ]
        for post in posts {
            if let subject = post.subject, posts.count > 1 { lines.append("## \(subject)") }
            lines.append("**\(post.author)** · \(post.date.formatted())\n\n\(post.text)")
        }
        if !draft.isEmpty { lines.append("## Draft\n\n\(draft)") }
        return lines.joined(separator: "\n\n")
    }

    package init(
        id: String, source: Source, sender: String, title: String, context: String = "",
        posts: [Post], destination: Destination, link: URL? = nil, revision: String = ""
    ) {
        self.id = id
        self.source = source
        self.sender = sender
        self.title = title
        self.context = context
        self.posts = posts
        self.destination = destination
        self.link = link
        self.revision = revision
    }
}

package enum RefreshSchedule: Hashable, Sendable {
    case automatic
    case minutes(Int)

    package func interval(active: Bool) -> TimeInterval {
        switch self {
        case .automatic: active ? 10 : 60
        case .minutes(let minutes): TimeInterval(minutes * 60)
        }
    }
}

/// Missing on existing inboxes and after setup. Never persist an OAuth attempt or an unconfirmed choice.
package struct OnboardingProgress: Codable, Equatable, Sendable {
    package enum Step: String, Codable, CaseIterable, Sendable {
        case welcome, gmail, priority, assistant, inbox
    }

    package var step: Step
    package var deferred: Bool
    package let firstRun: Bool

    package init(_ step: Step, deferred: Bool = false, firstRun: Bool = false) {
        self.step = step
        self.deferred = deferred
        self.firstRun = firstRun
    }

    package func moving(to step: Step, deferred: Bool = false) -> Self {
        Self(step, deferred: deferred, firstRun: firstRun)
    }
}

package struct Preferences: Codable, Sendable {
    package var onboarding: OnboardingProgress?
    package var showAgentNotifications: Bool?
    package var mcpAccess: [String: MCPAccess]? {
        didSet { messageHooks = messageHooks?.filter { mcpAccess?[$0.key] == .update } }
    }
    package var messageHooks: [String: MessageHook]?
    package var agent: Source = .claude
    package var paths: [String: String] = [:]
    // Preserve explicit opt-outs from the retired Apple Contacts switch. Missing means no prior choice.
    package var useMacPhotos: Bool?
    // An explicit automatic opt-in survives an upgrade. Missing choices keep summaries off.
    package var automaticSummaries: Bool?
    package var manualSummaries: Bool?
    package var showSummaryPreview: Bool?
    package var semanticSearch: Bool? = false
    var pausedConnections: Set<Connection> = []
    package var preferAll = false
    package var priorityNewestFirst: Bool?
    // Older builds require this key to decode preferences.
    private var welcomeDismissed = true
    package var voice = ""
    package var cleanupPrompt: String?
    // Older builds require this key. It is cleared on load and never enables a hook.
    var autoDraft: Bool? = false
    package var learnVoice = false
    // Keep the legacy minutes for older builds. Only the old default is
    // ambiguous, so remember an explicit ten-minute selection going forward.
    package var refreshMinutes = 10
    private var fixedRefresh: Bool?
    package var refreshSchedule: RefreshSchedule {
        get { refreshMinutes == 10 && fixedRefresh != true ? .automatic : .minutes(refreshMinutes) }
        set {
            switch newValue {
            case .automatic:
                refreshMinutes = 10
                fixedRefresh = nil
            case .minutes(let minutes):
                refreshMinutes = minutes
                fixedRefresh = true
            }
        }
    }
    package var showSample = true
    // Older builds require this string to open the inbox. Discard the old query on load.
    var slackSearch: String? = ""
    package var appearance = "System"
    // Optional for inboxes written before 0.4. Local represents all notification producers.
    package var decisionSources: Set<Source>?
    private var decisionEngine: TriageEngine?
    private var cliSources: Set<Source>?

    // A non-nil set selects on-device triage, even before enabling any source.
    // Older builds see local rules and have no permission to send anything.
    private var deviceSources: Set<Source>?
    private var appleIntelligenceSources: Set<Source>?
    // New providers must also look like local rules to builds that predate them.
    private var jevSources: Set<Source>?
    private var geminiSources: Set<Source>?
    private var geminiOAuthSources: Set<Source>?
    package var geminiProject: String?

    // Earlier builds only submitted Gmail after a keyword filter. With that
    // filter removed, require a fresh Gmail opt-in for each cloud provider.
    private var cloudGmailConsent: TriageEngine?

    // The old Connections switch could mask a saved MCP grant. Retiring it must
    // neither revive that grant nor extend cloud consent to an excluded mailbox.
    mutating func migrateRestrictedMailbox(_ connection: Connection) {
        mcpAccess?[connection.key] = nil
        messageHooks?[connection.key] = nil
        cloudGmailConsent = nil
    }

    private var selectedSources: Set<Source>? {
        switch triage {
        case .geminiOAuth: geminiOAuthSources
        case .gemini: geminiSources
        case .jev: jevSources
        case .onDevice: deviceSources
        case .appleIntelligence: appleIntelligenceSources
        case .codex, .claude: cliSources
        case .local, .api: decisionSources
        }
    }

    package var needsGmailConsent: Bool {
        !triage.runsOnMac && selectedSources?.contains(.gmail) == true && cloudGmailConsent != triage
    }

    // Keep CLI consent out of the legacy field. Older builds interpret it as API consent.
    package var triageSources: Set<Source>? {
        get { needsGmailConsent ? selectedSources?.subtracting([.gmail]) : selectedSources }
        set {
            cloudGmailConsent = !triage.runsOnMac && newValue?.contains(.gmail) == true ? triage : nil
            switch triage {
            case .geminiOAuth: geminiOAuthSources = newValue ?? []
            case .gemini: geminiSources = newValue ?? []
            case .jev: jevSources = newValue ?? []
            case .onDevice: deviceSources = newValue ?? []
            case .appleIntelligence: appleIntelligenceSources = newValue ?? []
            case .codex, .claude: cliSources = newValue
            case .local, .api: decisionSources = newValue
            }
        }
    }

    package var triage: TriageEngine {
        if geminiOAuthSources != nil { return .geminiOAuth }
        if geminiSources != nil { return .gemini }
        if jevSources != nil { return .jev }
        if appleIntelligenceSources != nil { return .appleIntelligence }
        if deviceSources != nil { return .onDevice }
        // The only engine available to older inboxes with enabled sources was OpenAI Decisions.
        return decisionEngine ?? (decisionSources?.isEmpty == false ? .api : .local)
    }

    package mutating func selectTriage(_ engine: TriageEngine) {
        guard engine != triage else { return }
        cloudGmailConsent = nil
        decisionEngine =
            [.onDevice, .appleIntelligence, .jev, .gemini, .geminiOAuth].contains(engine) ? .local : engine
        geminiOAuthSources = engine == .geminiOAuth ? [] : nil
        geminiSources = engine == .gemini ? [] : nil
        jevSources = engine == .jev ? [] : nil
        deviceSources = engine == .onDevice ? [] : nil
        appleIntelligenceSources = engine == .appleIntelligence ? [] : nil
        cliSources = nil
        decisionSources = nil
    }

    package mutating func setPath(_ path: String, for source: Source) {
        let value = path.trimmed.isEmpty ? nil : path
        guard value != paths[source.rawValue] else { return }
        if triage.agent == source { triageSources = nil }
        messageHooks = messageHooks?.filter { $0.value.agent.source != source }
        paths[source.rawValue] = value
    }
}

package struct InboxFilters: Equatable, Sendable {
    package var source: Source?
    package var mailAccount: String?
    package var category: InboxCategory?
    package var unreadOnly = false
    package var reportsOnly = false

    package init(source: Source? = nil) {
        self.source = source
    }

    package func matches(_ item: Item) -> Bool {
        (!unreadOnly || item.unread) && (!reportsOnly || item.isNotification)
            && (source == nil || source == item.source)
            && (mailAccount == nil || (!item.sample && item.mailAccount == mailAccount))
            && (category == nil || category == item.decision?.category)
    }
}

package struct Inbox: Codable, Sendable {
    package var items: [Item] = []
    package var rules: [Rule] = []
    package var priorityCorrections: [PriorityCorrection]?
    package var preferences = Preferences()
    // Older builds require this key even when only Gmail mailboxes are connected.
    private var services: [Source] = []
    package var synced: [Connection: Date] = [:]
    package var mailboxes: [Mailbox] = []
    package var teammates: Set<String>?
    package var directory: [Identity]?
    package var outbox: [MailDraft]?
    var pendingGmailArchives: [GmailArchiveChange]?
    package var pendingGmailChanges: [GmailChange]?
    // Each Mac queue maps local thread IDs to the Gmail revisions awaiting
    // publication. Keep empty queues so upgrades never replay completed work.
    var prioritySharing: [Connection: [String: String]]?
    package var people: [Identity] { directory ?? [] }
    package init() {}

    package var itemPositions: [String: Int] {
        var positions = [String: Int](minimumCapacity: items.count)
        for i in items.indices { positions[items[i].id] = i }
        return positions
    }

    /// Keep local work while reconciling Gmail labels independently of deliveries.
    @discardableResult
    package mutating func merge(
        _ incoming: [Item], contacts: Set<String> = [], arrivals: Set<String> = [], initial: Bool = false,
        onArrival: (String) -> Void = { _ in }
    ) -> [String] {
        var changed: [String] = []
        guard !incoming.isEmpty else { return [] }
        var positions = itemPositions
        let protection =
            incoming.contains(where: { $0.source == .gmail })
            ? MailProtection(self, incoming: incoming, contacts: contacts) : nil
        for var item in incoming {
            var gmail: GmailState?
            if item.source == .gmail, !item.sample, let owner = mailbox(for: item.mailAccount) {
                item = owner.localItem(item)
                gmail = GmailState(item, in: self, mailbox: owner)
                let delivered = item.posts.last?.mine == true || item.posts.last?.mail?.hints?.inbox != false
                item.confirmedArrival = delivered && arrivals.contains(item.id) ? true : nil
            }
            let protected = protection?.contains(item) == true
            if let i = positions[item.id] {
                let old = items[i]
                if old.revision == item.revision {
                    guard item.source == .gmail, item.posts.last?.mail != nil else { continue }
                    if old.posts.last?.mail == nil {
                        items[i].posts = item.posts
                        items[i].destination = item.destination
                        items[i].mailAccount = item.mailAccount
                    } else {
                        items[i].refreshMailMetadata(from: item)
                    }
                    gmail?.reconcile(&items[i], previous: old)
                    // A star can also surface an older search result.
                    if old.historyOnly == true, item.hasStarInInbox {
                        items[i].historyOnly = nil
                        items[i].initialGmailImport = true
                    }
                    // A listing can return new mail before its history event.
                    if item.confirmedArrival == true, old.confirmedArrival != true {
                        items[i].confirmedArrival = true
                        items[i].historyOnly = nil
                        items[i].initialGmailImport = nil
                        onArrival(item.id)
                        if old.decision == nil && old.mailSignals == nil {
                            changed.append(item.id)
                        }
                    }
                    continue
                }
                guard item.date >= old.date || (old.posts.last?.mine == true && old.posts.last?.mail == nil)
                else { continue }
                item.mergeLocalState(from: old, rules: rules, protectedMail: protected)
                gmail?.reconcile(&item, previous: old)
                items[i] = item
            } else {
                // Earlier-mail batches can also contain live deliveries and search-only history.
                if initial, item.source == .gmail, !item.sample, item.historyOnly != true, !arrivals.contains(item.id) {
                    item.initialGmailImport = true
                }
                Triage.sort(&item, rules: rules, protectedMail: protected)
                gmail?.reconcile(&item, previous: nil)
                positions[item.id] = items.count
                items.append(item)
            }
            if item.confirmedArrival == true { onArrival(item.id) }
            changed.append(item.id)
        }
        return changed
    }

    package mutating func wakeDue(_ now: Date) {
        for i in items.indices where items[i].bucket == .later && (items[i].wake ?? .distantFuture) <= now {
            items[i].endSnooze()
        }
    }

    func isVisible(_ item: Item, index: ConversationIndex?) -> Bool {
        (preferences.showSample || !item.sample) && index?.parent[item.id] == nil
    }

    package func filtered(
        bucket: Bucket? = nil, filters: InboxFilters = .init(), search: String = "", newest: Bool = false,
        index: ConversationIndex? = nil, priorityAt: Date? = nil, including: (Item) -> Bool = { _ in true }
    ) -> [Item] {
        // Sort lightweight keys, avoiding repeated timeline lookups and copies of full items.
        var matches: [(position: Int, priority: Double, date: Date)] = []
        let focus = priorityAt.map { _ in InboxFocus(self) }
        let words = search.split(whereSeparator: \.isWhitespace)
        for (position, item) in items.enumerated() {
            guard isVisible(item, index: index), bucket == nil || bucket == item.bucket,
                filters.matches(item), including(item)
            else { continue }
            if !words.isEmpty {
                let text = item.searchText
                guard words.allSatisfy({ text.localizedCaseInsensitiveContains($0) }) else { continue }
            }
            let rank: Double
            if let focus, let priorityAt {
                let assessment = focus.assess(item, at: priorityAt)
                guard assessment.included else { continue }
                rank = item.priorityRank(at: priorityAt) + assessment.adjustment
            } else {
                rank = Double(item.priority)
            }
            matches.append((position, rank, index?.latestDate(in: item) ?? item.date))
        }
        matches.sort {
            if bucket == .later {
                let lhs = items[$0.position].wake ?? .distantFuture
                let rhs = items[$1.position].wake ?? .distantFuture
                if lhs != rhs { return lhs < rhs }
            }
            if priorityAt != nil {
                let pinned = items[$0.position].pinned == true
                if pinned != (items[$1.position].pinned == true) { return pinned }
            }
            if !newest && $0.priority != $1.priority { return $0.priority > $1.priority }
            return $0.date > $1.date
        }
        return matches.map { items[$0.position] }
    }
}

extension Item {
    /// Run routing only on a new revision, after restoring local request links.
    fileprivate mutating func mergeLocalState(from old: Item, rules: [Rule], protectedMail: Bool) {
        linkedResponses = old.linkedResponses
        conversationDrafts = old.conversationDrafts
        conversationFiles = old.conversationFiles
        draftRecipients = old.draftRecipients
        teamTo = old.teamTo
        lastReadPostID = old.lastReadPostID
        if source == .gmail, posts.last?.mine == true {
            // Gmail can still label locally read messages UNREAD. A sent copy
            // preserves local state unless the same fetch adds unread mail.
            let knownIDs = Set(old.posts.map(\.id))
            let newUnread = posts.contains {
                !$0.mine && $0.mail?.hints?.unread == true && !knownIDs.contains($0.id)
            }
            unread = old.unread || newUnread
        }
        draft = old.draft
        draftedBy = old.draftedBy
        notes = old.notes
        tags = old.tags
        agentUpdates = old.agentUpdates
        pinned = old.pinned
        Triage.sort(&self, rules: rules, protectedMail: protectedMail)

        if let last = old.posts.last, last.mine, posts.last?.mail == nil, posts.last?.text == last.text {
            posts[posts.count - 1].mine = true
            posts[posts.count - 1].author = "You"
            bucket = old.bucket
            unread = false
            reason = old.reason
        }
        if old.bucket == .later {
            bucket = .later
            wake = old.wake
        }
    }
}

extension Item {
    mutating func endSnooze() {
        wake = nil
        bucket = .needs
        reason = "Snooze ended"
        unread = true
    }

    package mutating func move(to bucket: Bucket, until: Date? = nil) {
        self.historyOnly = nil
        if bucket != .later && !(self.bucket == .later && bucket == .needs) { priorityOverride = nil }
        self.bucket = bucket
        if bucket == .closed || bucket.isFiltered { self.pinned = nil }
        self.wake = until
        if bucket != .needs && bucket != .inbox && bucket != .promotions { self.unread = false }
        if bucket == .needs { self.priority = 3 }
        if bucket == .inbox { self.priority = 1 }
        self.reason = until.map { "Snoozed until " + $0.formatted() } ?? Triage.moved
    }
}
