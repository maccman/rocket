import RocketCore
import SwiftUI

struct InboxNotices: View {
    let m: Model
    var body: some View {
        if m.db.preferences.onboarding?.deferred == true {
            HStack(spacing: 10) {
                if m.db.mailboxes.isEmpty {
                    Label(
                        m.db.preferences.showSample ? "Sample inbox" : "Connect your first account", systemImage: "tray"
                    )
                } else {
                    Label("Finish setting up Rocket", systemImage: "gearshape")
                }
                Spacer()
                Button(m.db.mailboxes.isEmpty ? "Connect Gmail" : "Finish setup") {
                    m.resumeSetup()
                }.disabled(!m.canResumeSetup).buttonStyle(.link).tint(.rocket)
                Button("Dismiss", systemImage: "xmark") {
                    m.db.preferences.onboarding = nil
                    m.save()
                }.labelStyle(.iconOnly).buttonStyle(.plain).help("Dismiss. You can return in Help → Set Up Rocket.")
            }.padding(.horizontal, 22).padding(.vertical, 8).background(.bar)
        }
        if m.route.page == .inbox, let source = m.syncWarning {
            HStack {
                Label(m.syncStatus(source), systemImage: "exclamationmark.triangle")
                Spacer()
                if m.keychainRequired.contains(source), !m.paused(source) {
                    Button("Allow Access…") { m.refresh(manual: true, only: source) }
                        .disabled(m.syncing.contains(source))
                } else if m.paused(source) || (m.issues[source] != nil && m.retries[source]?.retryAt == nil) {
                    Button("Connections") { m.showSettings(.connections) }
                } else {
                    Button("Retry") { m.refresh(manual: true, only: source) }.disabled(
                        m.syncing.contains(source) || (m.retries[source]?.blockedUntil ?? .distantPast) > m.clock)
                }
            }.font(.callout).padding(.horizontal, 22).padding(.vertical, 6)
        }
        if m.route.page == .inbox && m.reportIssue {
            HStack {
                Text("Some agent reports couldn’t be imported.")
                Spacer()
                Button("Show Files") { NSWorkspace.shared.open(m.store.rejectedReports) }
                Button("Retry") {
                    do {
                        try m.store.retryRejected()
                        m.reportIssue = false
                        m.importReports()
                    } catch { m.error = error.localizedDescription }
                }
                Button("Dismiss") { m.reportIssue = false }
            }.font(.callout).padding(.horizontal, 22).padding(.vertical, 6)
        }
    }
}

struct ConversationSearchBar: View {
    let m: Model
    @FocusState private var focused: Bool

    private var query: Binding<String> {
        Binding(
            get: { m.route.query },
            set: { value in
                // AppKit can commit the same text again when a result opens.
                guard m.route.page == .search, value != m.route.query else { return }
                if value.isEmpty {
                    m.closeSearch()
                } else {
                    m.leaveNewMessage()
                    m.route.thread = nil
                    m.route.query = value
                    m.selection = nil
                }
            })
    }

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(
                    m.route.filters.mailAccount == nil ? "Search all conversations" : "Search this account", text: query
                )
                .textFieldStyle(.plain).focused($focused)
                .onExitCommand { m.closeSearch() }
                .onSubmit { if let item = m.active { m.open(item.id) } }
                if !m.route.query.isEmpty {
                    Button("Clear Search", systemImage: "xmark.circle.fill") { m.closeSearch() }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }.padding(.horizontal, 10).frame(height: 29).background(.primary.opacity(0.055), in: .capsule)
            if let search = m.readerSearch { MatchControls(m: m, search: search) }
            Button("Done") { m.closeSearch() }.buttonStyle(.link)
        }
        .padding(.horizontal, 20).padding(.vertical, 8)
        .task(id: m.focusSearch) {
            if m.route.thread == nil {
                await Task.yield()
                focused = true
            }
        }
        .onChange(of: m.route.thread) { if m.route.thread != nil { focused = false } }
    }
}

struct Listing: View {
    let m: Model

    var body: some View {
        VStack(spacing: 0) {
            let list = m.rows
            if m.route.page == .drafts && !m.visibleDrafts.isEmpty { OutboxView(m: m) }
            if m.searching || (m.gmailSearch?.loading != nil && list.isEmpty) {
                Spacer()
                ProgressView("Searching…").controlSize(.small)
                Spacer()
            } else if list.isEmpty && !(m.route.page == .drafts && !m.visibleDrafts.isEmpty) {
                Spacer()
                ContentUnavailableView {
                    Label(emptyTitle, systemImage: m.route.page == .search ? "magnifyingglass" : "tray")
                } description: {
                    Text(emptyHint)
                } actions: {
                    if needsConnection {
                        Button("Connect Accounts") { m.showSettings(.connections) }
                    } else if filtered || m.inboxScope != .all {
                        if m.route.filters.reportsOnly && !m.db.items.contains(where: \.isNotification) {
                            Button("Set Up Agents") { m.showSettings(.agents) }
                        }
                        Button(filtered ? "Clear Filters" : "Show All") {
                            if filtered { m.route.filters = .init() } else { m.chooseScope(.all) }
                        }
                    }
                }
                Spacer()
            } else {
                ContentUnavailableView("Select a conversation", systemImage: "bubble.left.and.bubble.right")
            }
        }
    }

    private var needsConnection: Bool {
        m.db.connections.isEmpty && m.route.page == .inbox && !filtered && !m.db.preferences.showSample
    }
    private var filtered: Bool { m.route.filters != .init() }
    private var emptyTitle: String {
        if m.route.page == .search, m.gmailSearch == nil { return "No results on this Mac" }
        if m.gmailSearch?.failures.isEmpty == false { return "No local results" }
        if filtered { return "No matching conversations" }
        if m.route.page == .inbox && m.syncWarning != nil { return "No conversations on this Mac" }
        if m.route.page == .inbox && m.activeImport?.preparing == true { return "Preparing your inbox…" }
        if needsConnection { return "Connect your first account" }
        if m.inboxScope == .priority { return "All quiet" }
        return switch m.route.page {
        case .search: "No results"
        case .newsletters: "No newsletters yet"
        case .updates: "No updates yet"
        case .promotions: "No promotions yet"
        case .drafts: "No drafts"
        case .inbox: "You’re all caught up"
        default: "Nothing here yet"
        }
    }
    private var emptyHint: String {
        if m.gmailSearch?.failures.isEmpty == false { return "Check Gmail in the sidebar and try again." }
        if m.gmailSearch == nil, m.gmailQuery() != nil {
            return "Choose Search Gmail in the sidebar to send this query to Gmail."
        }
        if filtered { return "Change your filters or press Esc to clear them." }
        if m.route.page == .inbox && m.activeImport?.preparing == true {
            return "Recent conversations will appear here as Gmail syncs."
        }
        if needsConnection { return "Choose the accounts you want to see in Rocket." }
        if m.inboxScope != .all { return "Choose All to see the rest of your inbox." }
        return switch m.route.page {
        case .search: "Try a different name or phrase."
        case .newsletters: "Newsletters and editorial digests from Gmail appear here."
        case .promotions: "Cold pitches, offers and marketing campaigns from Gmail appear here."
        case .updates: "Receipts, delivery notices and account updates from Gmail appear here."
        case .drafts: "Unsent messages appear here."
        case .archive: "Conversations you archive in Rocket appear here."
        case .hidden: "Automated updates and threads you hide appear here."
        case .later: "Use the clock to snooze a conversation. Press L for tomorrow at 9 AM or ⇧L to pick a time."
        default: "New threads will appear here."
        }
    }
}

struct ConversationFilterMenu: View {
    @Bindable var m: Model

    var body: some View {
        if m.route.filters != .init() {
            Button("Clear Filters", systemImage: "xmark.circle") { m.route.filters = .init() }
            Divider()
        }
        if m.route.page == .inbox || m.route.page.isMailSection {
            Toggle("Unread only", isOn: $m.route.filters.unreadOnly)
            if m.route.page == .inbox { Toggle("Agent reports only", isOn: $m.route.filters.reportsOnly) }
            Divider()
        }
        if !m.route.page.isMailSection {
            Picker(
                "Source",
                selection: Binding(
                    get: { m.route.filters.source },
                    set: { value in
                        m.route.filters.source = value
                        m.route.filters.mailAccount = nil
                    })
            ) {
                Text("All sources").tag(nil as Source?)
                ForEach(Source.allCases) { src in Text(src.rawValue).tag(Optional(src)) }
            }
        }
        if m.db.mailboxes.count > 1 {
            Picker(
                "Gmail account",
                selection: Binding(
                    get: { m.route.filters.mailAccount },
                    set: { account in m.filterMailbox(account) })
            ) {
                Text("All accounts").tag(nil as String?)
                ForEach(m.db.mailboxes) { box in Text(verbatim: box.email).tag(Optional(box.email)) }
            }
        }
        Picker("Category", selection: $m.route.filters.category) {
            Text("All categories").tag(nil as InboxCategory?)
            ForEach(InboxCategory.allCases, id: \.self) { category in
                Text(category.rawValue).tag(Optional(category))
            }
        }
    }
}

extension Item {
    var ruleBuckets: [Bucket] {
        source == .gmail ? [.needs, .inbox, .promotions, .hidden] : [.needs, .inbox, .hidden]
    }
}

struct MoveOptions: View {
    var m: Model
    let item: Item
    var body: some View {
        if m.route.page.isMailSection && item.bucket == .inbox {
            Button("Move to Inbox") { m.move(item, to: .inbox) }
        }
        ForEach(
            Bucket.allCases.filter {
                $0 != item.bucket && $0 != .later && ($0 != .inbox || !item.inInbox || m.route.page.isMailSection)
                    && ($0 != .promotions || (item.source == .gmail && m.route.page != .promotions))
            }, id: \.self
        ) { bucket in
            Button("Move to \(bucket.label)") {
                m.move(item, to: bucket)
            }
        }
        SnoozeMenu(m: m, item: item)
        if item.isNotification && item.reportStatus != nil {
            Toggle(
                "Only alert on changes",
                isOn: Binding(
                    get: { item.changesOnly != false },
                    set: { enabled in
                        m.change(
                            item, \.changesOnly, to: enabled,
                            notice: enabled ? "Alert on changes only" : "Alert on every report")
                    }
                ))
        }
        if (!item.source.agent || item.isNotification) && !item.sample {
            Menu("Always sort \(item.correspondent) into") {
                ForEach(item.ruleBuckets, id: \.self) { bucket in
                    Button(bucket.label) {
                        m.move(
                            item, to: bucket,
                            rule: Rule(
                                item.source, sender: item.correspondent, bucket: bucket, mailAccount: item.mailAccount))
                    }
                }
            }
        }
    }
}
