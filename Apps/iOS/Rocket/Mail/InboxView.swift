import Observation
import RocketCore
import SwiftUI

extension Model {
    func pullToRefresh(only connection: Connection?) async {
        let targets = Set(connection.map { [$0] } ?? db.connections)
        let busy = syncing.intersection(targets).map { ($0, lastSync($0)) }
        refresh(manual: true, only: connection)
        await waitForRefresh(of: targets)
        // A pending label write can own the connection when the user pulls.
        // Reuse a concurrent inbox check, but don't mistake a write for one.
        guard !Task.isCancelled, !busy.isEmpty else { return }
        for (id, last) in busy where lastSync(id) == last && issues[id] == nil {
            startSync(id, mode: .manual)
        }
        await waitForRefresh(of: targets)
    }

    private func waitForRefresh(of targets: Set<Connection>) async {
        guard !syncing.isDisjoint(with: targets) else { return }
        let progress = Observations { self.syncing.isDisjoint(with: targets) }
        for await finished in progress {
            if finished || Task.isCancelled { break }
        }
    }
}

struct InboxView: View {
    @Bindable var m: Model
    @Binding var mailboxes: Bool
    @Binding var rule: Item?
    @Binding var settings: Bool
    @FocusState private var focused: Bool
    @AppStorage("inboxTint") private var tint = InboxTint.dawn
    @Environment(\.verticalSizeClass) private var height

    private var isSearch: Bool { m.route.page == .search }
    private var filters: Bool { m.route.filters != InboxFilters() }

    var body: some View {
        VStack(spacing: 0) {
            header
            messages
        }
        .background {
            LinearGradient(
                stops: [
                    .init(color: isSearch ? Color.paper : tint.color, location: 0.05),
                    .init(color: Color.paper, location: 0.44),
                ], startPoint: .top, endPoint: .bottom
            ).ignoresSafeArea()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { searchBar }
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: m.focusSearch) { focused = true }
        .onChange(of: m.route.thread) { if m.route.thread != nil { focused = false } }
        .onChange(of: m.route.query) { m.searchLimit = 100 }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button {
                    mailboxes = true
                } label: {
                    HStack(spacing: 7) {
                        Text(m.route.page.rawValue).font(height == .compact ? .title2.bold() : .largeTitle.bold())
                            .tracking(-0.8).lineLimit(1).minimumScaleFactor(0.72)
                        Image(systemName: "chevron.down").font(.caption.bold()).foregroundStyle(.secondary)
                            .frame(width: 25, height: 25).background(.secondary.opacity(0.13), in: .circle)
                    }.frame(minHeight: 44)
                }
                .buttonStyle(.plain).accessibilityLabel("Mailboxes").accessibilityValue(m.route.page.rawValue)
                .accessibilityIdentifier("mailboxes")
                Spacer()
                if let box = m.syncWarning, !m.db.preferences.showSample || !m.db.mailboxes.isEmpty {
                    Button {
                        settings = true
                    } label: {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(.orange).frame(
                            width: 40, height: 44)
                    }.accessibilityLabel(m.syncStatus(box))
                }
                filterMenu
            }
            if m.route.page == .inbox {
                Picker(
                    "Inbox",
                    selection: Binding(
                        get: { m.inboxScope }, set: { m.chooseScope($0) }
                    )
                ) {
                    ForEach(InboxScope.allCases, id: \.self) { scope in
                        let count = m.inboxUnread(scope)
                        Text(count > 0 ? "\(scope.rawValue)  \(count.formatted())" : scope.rawValue)
                            .accessibilityLabel(scope.rawValue)
                            .accessibilityValue(count > 0 ? "\(count) unread" : "")
                            .tag(scope)
                    }
                }.pickerStyle(.segmented)
            }
            if filters {
                Button {
                    m.route.filters = InboxFilters()
                } label: {
                    HStack {
                        Text(m.route.filters.labels.joined(separator: " · ")).lineLimit(1)
                        Image(systemName: "xmark.circle.fill")
                    }.font(.subheadline)
                }.accessibilityHint("Clear filters")
            }
        }
        .padding(.horizontal, 19).padding(.top, height == .compact ? 0 : 8).padding(.bottom, 8)
    }

    private var filterMenu: some View {
        Menu {
            Toggle("Unread only", systemImage: "envelope.badge", isOn: $m.route.filters.unreadOnly)
            if m.route.page == .inbox && m.inboxScope == .priority {
                Toggle("Newest first", systemImage: "arrow.down", isOn: $m.newest)
            }
            if !m.db.mailboxes.isEmpty {
                Picker(
                    "Account",
                    selection: Binding(
                        get: { m.route.filters.mailAccount }, set: { m.filterMailbox($0) }
                    )
                ) {
                    Text("All accounts").tag(String?.none)
                    ForEach(m.db.mailboxes) { box in
                        Text(verbatim: box.email).tag(Optional(box.email))
                    }
                }
            }
            if filters { Button("Clear filters") { m.route.filters = InboxFilters() } }
            Divider()
            Button("Settings", systemImage: "gearshape") { settings = true }
        } label: {
            Image(systemName: filters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
                .font(.headline).foregroundStyle(filters ? Color.accentColor : .primary)
                .frame(width: 44, height: 44).glassEffect(.regular.interactive(), in: .circle)
        }.accessibilityLabel("Filter messages")
    }

    @ViewBuilder private func importProgress(_ box: Mailbox) -> some View {
        if m.db.preferences.refreshMinutes == 0 && !m.syncing.contains(box.id) {
            Button("Continue importing Gmail", systemImage: "arrow.clockwise") {
                m.refresh(manual: true, only: box.id)
            }.listRowBackground(Color.clear)
        } else {
            Button {
                settings = true
            } label: {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(box.importDescription).font(.footnote)
                }
            }.listRowBackground(Color.clear)
        }
    }

    private var messages: some View {
        let rows = isSearch && m.route.query.trimmed.isEmpty ? m.recentIDs.compactMap(m.visibleItem) : m.rows
        let progress = isSearch ? nil : m.activeImport
        let historyBelow = !rows.isEmpty && (progress?.loadingRecent == true || progress?.loadingOlder == true)
        return List {
            if let progress, !historyBelow { importProgress(progress) }
            if m.route.page == .drafts {
                MailDraftRows(m: m)
            }
            if isSearch, !rows.isEmpty {
                Text(m.route.query.trimmed.isEmpty ? "Recent" : "Messages").font(.title3.bold())
                    .listRowSeparator(.hidden).listRowBackground(Color.clear)
            }
            ForEach(rows) { item in
                if isSearch, !m.matches(in: item).isEmpty {
                    ForEach(m.matches(in: item).reversed()) { hit in
                        conversation(item, hit: hit)
                    }
                } else {
                    conversation(item, hit: nil)
                }
            }
            if m.priorityRemainder > 0 {
                Button("Show \(m.priorityRemainder) more") { m.route.expandedPriority = true }
                    .listRowBackground(Color.clear)
            }
            if isSearch { GmailSearchRows(m: m) }
            if let progress, historyBelow { importProgress(progress) }
            if rows.isEmpty, progress == nil, m.gmailSearch?.loading == nil,
                m.route.page != .drafts || m.visibleDrafts.isEmpty
            {
                empty.listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .refreshable {
            if !m.db.mailboxes.isEmpty {
                await m.pullToRefresh(only: m.db.mailbox(for: m.route.filters.mailAccount)?.id)
            } else {
                m.notify("Sample mail is stored on this device")
            }
        }
        .id(m.route.page)
    }

    @ViewBuilder private var empty: some View {
        if m.searching {
            HStack {
                Spacer()
                ProgressView()
                Spacer()
            }
        } else if isSearch {
            if m.route.query.trimmed.isEmpty {
                ContentUnavailableView(
                    "Search mail", systemImage: "magnifyingglass",
                    description: Text("Find a person, subject or phrase in your inbox."))
            } else {
                ContentUnavailableView.search(text: m.route.query)
            }
        } else if m.db.mailboxes.isEmpty && !m.db.preferences.showSample {
            ContentUnavailableView {
                Label("No accounts", systemImage: "envelope")
            } actions: {
                Button("Connect Gmail") { settings = true }.buttonStyle(.borderedProminent)
                Button("Show sample inbox") { m.db.preferences.showSample = true }
            }
        } else if m.route.page == .inbox, !m.db.preferences.showSample, !m.restoringGmail, let warning = m.syncWarning {
            ContentUnavailableView {
                Label("Mail may be out of date", systemImage: "exclamationmark.triangle")
            } description: {
                Text(m.syncStatus(warning))
            } actions: {
                Button("Review sync settings") { settings = true }
                if m.inboxScope == .priority { Button("Show all mail") { m.chooseScope(.all) } }
            }
        } else if filters {
            ContentUnavailableView {
                Label("No matching mail", systemImage: "line.3.horizontal.decrease")
            } actions: {
                Button("Clear filters") { m.route.filters = InboxFilters() }
            }
        } else if m.inboxScope == .priority {
            ContentUnavailableView {
                Label("You’re all caught up", systemImage: "checkmark.circle")
            } actions: {
                Button("Show all mail") { m.chooseScope(.all) }
            }
        } else {
            ContentUnavailableView("No messages", systemImage: "tray")
        }
    }

    @ViewBuilder private func conversation(_ item: Item, hit: MessageMatch?) -> some View {
        let preview = m.lookup(item.id) == nil
        let highlighted = item.id == m.route.thread && (hit == nil || hit?.id == m.selectedMatch)
        Button {
            focused = false
            m.open(item.id, match: hit?.id)
        } label: {
            InboxRow(m: m, item: item, hit: hit, preview: preview)
        }
        .buttonStyle(.plain)
        .listRowBackground(highlighted ? Color.accentColor.opacity(0.14) : Color.clear)
        .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 20))
        .listRowSeparator(.hidden, edges: .top)
        .listRowSeparator(.visible, edges: .bottom)
        .accessibilityIdentifier("thread-\(item.id)")
        .contextMenu { if !preview { MessageActions(m: m, item: item, rule: $rule) } }
        .swipeActions(edge: .trailing) {
            if !preview {
                if item.inInbox || m.route.page.isMailSection {
                    Button("Archive", systemImage: "archivebox") { m.move(item, to: .closed) }.tint(.indigo)
                } else {
                    Button("Inbox", systemImage: "tray") {
                        m.move(item, to: item.bucket.isFiltered ? .inbox : .needs)
                    }.tint(.blue)
                }
                if item.inInbox || item.bucket == .later || m.route.page.isMailSection {
                    Button("Snooze", systemImage: "clock") { m.customSnooze = item }.tint(.orange)
                }
            }
        }
        .swipeActions(edge: .leading) {
            if !preview {
                Button(item.unread ? "Read" : "Unread", systemImage: item.unread ? "envelope.open" : "envelope.badge") {
                    m.toggleRead(item)
                }.tint(.blue)
                if item.inInbox {
                    Button(item.pinned == true ? "Unpin" : "Pin", systemImage: "pin") { m.togglePin(item) }
                        .tint(.orange)
                }
            }
        }
        .onAppear { if !preview { m.prefetchSummary(id: item.id) } }
        .onDisappear { m.summaries.cancelPrefetch(id: item.id) }
    }

    private var searchBar: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 12) {
                if isSearch {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass").font(.headline)
                        TextField("Search mail", text: $m.route.query)
                            .focused($focused).submitLabel(.search)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                        if !m.route.query.isEmpty {
                            Button("Clear", systemImage: "xmark.circle.fill") { m.route.query = "" }
                                .labelStyle(.iconOnly).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 18).frame(minHeight: 54)
                    .glassEffect(.regular, in: .capsule)
                    Button {
                        focused = false
                        m.closeSearch()
                    } label: {
                        Image(systemName: "xmark").frame(width: 50, height: 50)
                    }.glassEffect(.regular.interactive(), in: .circle).accessibilityLabel("Close search")
                } else {
                    Button {
                        m.startSearch()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "magnifyingglass").font(.title3.weight(.medium))
                            Text("Search mail").foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(.horizontal, 19).frame(minHeight: 56).contentShape(.capsule)
                    }.glassEffect(.regular.interactive(), in: .capsule).keyboardShortcut("f")
                    Button {
                        m.compose()
                    } label: {
                        Image(systemName: "square.and.pencil").font(.title3.weight(.medium))
                            .frame(width: 56, height: 56)
                    }.glassEffect(.regular.interactive(), in: .circle)
                        .accessibilityLabel("New message").keyboardShortcut("n")
                }
            }.buttonStyle(.plain)
        }
        .padding(.horizontal, 16).padding(.vertical, height == .compact ? 2 : 8)
    }
}
