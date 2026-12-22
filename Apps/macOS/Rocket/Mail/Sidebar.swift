import RocketCore
import SwiftUI

enum SidebarMode: String, CaseIterable {
    case automatic = "Automatic"
    case expanded = "Icons and Text"
    case icons = "Icons Only"

    static let preference = "sidebarMode"
}

struct SidebarPicker: View {
    @AppStorage(SidebarMode.preference) private var mode: SidebarMode = .automatic

    var body: some View {
        Picker("Sidebar", selection: $mode) {
            ForEach(SidebarMode.allCases, id: \.self) {
                Text($0 == .icons ? "Avatars Only" : $0 == .expanded ? "Full List" : "Automatic")
            }
        }.help("Automatic uses avatars only in narrow windows")
    }
}

struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        return view
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

struct ReaderTitle: View {
    let m: Model

    var body: some View {
        HStack(spacing: 6) {
            if m.showingContacts, m.item != nil {
                Tool("chevron.left", "Back to contact") { m.back() }
            }
            title
        }.padding(.leading, 12)
    }

    @ViewBuilder private var title: some View {
        if let first = m.firstMessage {
            conversation(first.recipientTitle, subject: first.message.subject) { size in
                ContactAvatar(name: first.recipientTitle, email: first.post.avatarEmail, size: size)
            }
            // The toolbar can still propose the width of “New Message” during Send.
            .fixedSize(horizontal: true, vertical: false)
            .help(first.recipients)
        } else if m.newMessage != nil {
            Text("New Message").font(.system(size: 15, weight: .semibold))
        } else if let item = m.item {
            let context = item.mailAccount ?? (item.context.isEmpty ? item.source.rawValue : item.context)
            let name = m.conversationName(for: item)
            conversation(name, subject: (item.sample ? "Sample · " : "") + item.title) { size in
                ConversationAvatar(item: item, name: name, size: size)
            }.help(
                [name == item.sender ? nil : item.sender, item.title, context].compactMap { $0 }.joined(separator: "\n")
            )
        } else if m.route.page != .people {
            Text(m.route.page.rawValue).font(.headline)
        }
    }

    private func conversation(_ name: String, subject: String, @ViewBuilder avatar: (CGFloat) -> some View) -> some View
    {
        HStack(spacing: 9) {
            avatar(34)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name).font(.system(size: 14, weight: .semibold))
                Text(subject, highlighting: m.searchPhrase).font(.system(size: 12)).foregroundStyle(.secondary)
            }.lineLimit(1).truncationMode(.tail)
        }.frame(maxWidth: 315, alignment: .leading)
    }
}

struct SidebarToolbar: View {
    @Bindable var m: Model
    let compact: Bool
    let toggle: () -> Void
    private enum Control { case options, search, compose }
    @State private var hovered: Control?
    @Namespace private var highlight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let name = compact ? "Expand Sidebar" : "Show Avatars Only"
        HStack(spacing: 11) {
            Button(action: toggle) {
                Image(systemName: "sidebar.left").frame(width: 38, height: 38).contentShape(.circle)
            }
            .accessibilityLabel(name)
            .help(name + "  " + Shortcut.toggleSidebar.label)
            .glassEffect(.regular.interactive(), in: .circle)

            HStack(spacing: 0) {
                viewOptions
                    .controlSize(.large)
                    .frame(width: 36, height: 38)
                    .background { rollover(.options) }
                if !compact {
                    Button(action: m.startSearch) {
                        icon("magnifyingglass").background { rollover(.search) }
                    }
                    .accessibilityLabel("Search Conversations")
                    .help("Search Conversations  " + Shortcut.search.label)
                }
                Button {
                    m.compose()
                } label: {
                    icon("square.and.pencil", x: -1, y: -1).background { rollover(.compose) }
                }
                .accessibilityLabel("New Message")
                .help("New message  " + Shortcut.newMessage.label)
            }
            .padding(.horizontal, 4)
            .animation(reduceMotion ? nil : .smooth(duration: 0.16), value: hovered)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
        .font(.system(size: 16.5))
        .buttonStyle(.plain)
        .padding(.trailing, compact ? 0 : 9)
    }

    private func icon(_ symbol: String, x: CGFloat = 0, y: CGFloat = 0) -> some View {
        Image(systemName: symbol)
            .offset(x: x, y: y)
            .frame(width: 36, height: 38)
            .contentShape(.rect)
    }

    private func rollover(_ id: Control) -> some View {
        Color.clear.contentShape(.rect)
            .onHover { inside in
                if inside { hovered = id } else if hovered == id { hovered = nil }
            }
            .overlay {
                if hovered == id {
                    Circle().fill(.primary.opacity(0.07)).padding(1)
                        .matchedGeometryEffect(id: "hover", in: highlight)
                }
            }
    }

    private var viewOptions: some View {
        let filtered = m.route.filters != .init()
        return Menu {
            if m.route.page.supportsAccountFilter {
                ConversationFilterMenu(m: m)
                Divider()
                if m.inboxScope == .priority {
                    Picker("Sort", selection: $m.newest) {
                        Text("Importance").tag(false)
                        Text("Most recent").tag(true)
                    }
                }
            }
            ConversationLayoutMenu()
            Divider()
            Button("Connections…") { m.showSettings(.connections) }
            Button("Sync Now") { m.refresh(manual: true) }
            Button("Keyboard Shortcuts") { m.showKeys = true }
        } label: {
            icon(filtered ? "line.3.horizontal.decrease.circle.fill" : "slider.horizontal.3")
                .foregroundStyle(filtered ? Color.accentColor : .primary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .accessibilityLabel("View options")
        .accessibilityValue(filtered ? "Filters active" : "")
        .help("View options")
    }
}

extension EnvironmentValues {
    @Entry var revealMailboxes = false
}

private struct SidebarGradient: View {
    private var appearance = SidebarAppearance()

    var body: some View {
        if appearance.usesGradient {
            let tint = appearance.tint.color
            LinearGradient(
                colors: [tint.opacity(0.08), tint.opacity(0.24), tint.opacity(0.02)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

struct Sidebar: View {
    let m: Model
    var compact = false
    @State private var optionHeld = false
    @AppStorage(ConversationLayout.preference) private var layout: ConversationLayout = .sender
    @AppStorage(ConversationLayout.previews) private var showPreviews = true
    @State private var nearTop = true
    @State private var visibleIDs = Set<String>()

    private enum Anchor { case top }

    private struct SummaryTarget: Equatable {
        let id: String
        let revision: String
    }

    private var preparesSummaries: Bool { m.inboxScope == .priority && m.automaticSummaries }

    private var summaryTargets: [SummaryTarget] {
        guard preparesSummaries else { return [] }
        return m.visiblePriorityRows(visibleIDs).map { SummaryTarget(id: $0.id, revision: $0.revision) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if m.showingContacts {
                PeopleView(m: m, title: mailboxPicker)
            } else {
                mailbox
            }
            MailActivity(m: m, compact: compact)
        }
        .background {
            SidebarGradient().ignoresSafeArea()
            InboxKeyMonitor(matching: .flagsChanged) { event in
                optionHeld = event.modifierFlags.contains(.option)
                return false
            }
        }
        // The key-up event can go to a different window.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            optionHeld = false
        }
    }

    @ViewBuilder private var mailbox: some View {
        if !compact {
            mailboxHeader
            if let search = m.gmailSearch {
                GmailSearchStatus(m: m, search: search, count: search.rows(in: m).count)
                    .padding(.horizontal, 20).padding(.bottom, 8)
            } else if let query = m.gmailQuery() {
                SearchGmailButton(m: m, query: query)
                    .padding(.horizontal, 20).padding(.bottom, 8)
            }
            if m.route.filters != .init() {
                HStack {
                    Text(m.route.filters.labels.joined(separator: " · "))
                        .font(.callout.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Button("Clear Filters", systemImage: "xmark.circle.fill") {
                        m.route.filters = .init()
                    }.buttonStyle(.plain).labelStyle(.iconOnly).foregroundStyle(.secondary)
                }.padding(.horizontal, 20).padding(.bottom, 6)
            }
        }
        conversations
            .environment(\.revealMailboxes, optionHeld && m.route.filters.mailAccount == nil)
    }

    private var mailboxPicker: some View {
        Menu {
            destination(.inbox, "tray")
            destination(.archive, "archivebox")
            destination(.later, "clock")
            destination(.hidden, "eye.slash")
            Divider()
            destination(.newsletters, "newspaper")
            destination(.updates, "bell")
            destination(.promotions, "tag")
            Divider()
            destination(.drafts, "doc.text")
            destination(.people, "person.2")
        } label: {
            Text(m.route.page.rawValue).font(.system(size: m.route.page == .people ? 24 : 19, weight: .bold))
        }.menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize()
            .help("Mailboxes").accessibilityLabel("Mailboxes, " + m.route.page.rawValue)
    }

    private var mailboxHeader: some View {
        HStack(spacing: 8) {
            if m.route.page == .search {
                Text("Search Results").font(.system(size: 19, weight: .bold))
                Spacer()
                if let progress = m.indexing {
                    ProgressView(value: Double(progress.done), total: Double(progress.total))
                        .progressViewStyle(.circular).controlSize(.small)
                        .accessibilityLabel("Indexing messages on this Mac")
                        .help(
                            "Indexing messages on this Mac for related results (\(progress.done) of \(progress.total))")
                }
            } else {
                mailboxPicker
                Spacer(minLength: 4)
                if m.route.page == .inbox {
                    InboxScopePicker(
                        selection: Binding(get: { m.inboxScope }, set: { m.chooseScope($0) }),
                        priority: m.inboxUnread(.priority), all: m.inboxUnread(.all))
                } else {
                    Button {
                        m.showMailboxPage(.inbox)
                    } label: {
                        ViewThatFits(in: .horizontal) {
                            Label("Back to Inbox", systemImage: "arrow.left").fixedSize()
                            Label("Inbox", systemImage: "arrow.left").fixedSize()
                        }
                    }.buttonStyle(.plain).foregroundStyle(Color.accentColor).accessibilityLabel("Back to Inbox")
                }
            }
        }.frame(height: 30).padding(.leading, 19).padding(.trailing, 15)
            .padding(.top, m.route.page == .inbox ? 13 : 3).padding(.bottom, m.route.page == .inbox ? 13 : 8)
    }

    private func destination(_ page: Page, _ symbol: String) -> some View {
        Button(page.rawValue, systemImage: symbol) { m.showMailboxPage(page) }
            .disabled(m.route.page == page)
    }

    private var conversations: some View {
        let list = m.rows
        let scope = m.route.page == .inbox ? m.inboxScope : nil
        let summaries = summaryTargets
        let localStart = m.gmailSearch.map { $0.rows(in: m).count }
        let index = m.conversations
        let selected = m.newMessage?.id.uuidString ?? m.gmailSearch?.openingID ?? m.route.thread ?? m.selection
        let target = m.readerSearch.flatMap { search in
            selected == search.thread ? SearchResultGroup.Target(thread: search.thread, match: search.current.id) : nil
        }
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: compact ? 4 : 1) {
                    if let first = m.firstMessage {
                        HStack {
                            Image(systemName: "paperplane.circle.fill").font(.system(size: 40)).foregroundStyle(.tint)
                            if !compact {
                                VStack(alignment: .leading) {
                                    Text(verbatim: first.recipientTitle).font(.headline).help(first.recipients)
                                    Text(verbatim: first.message.text).foregroundStyle(.secondary)
                                }.lineLimit(1)
                                Spacer(minLength: 0)
                            }
                        }.padding(12).background(Color.highlight, in: .rect(cornerRadius: 10))
                    }
                    if let draft = m.draftRow {
                        DraftRow(m: m, draft: draft, avatarsOnly: compact, layout: layout, showPreviews: showPreviews)
                            .id(draft.id.uuidString)
                    }
                    ForEach(list.enumerated(), id: \.element.id) { offset, item in
                        if offset == localStart && !compact {
                            Text("On This Mac").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.leading, 13).padding(.top, 10).padding(.bottom, 4)
                        }
                        let preview = m.gmailSearch != nil && m.lookup(item.id) == nil
                        if m.searchPhrase != nil && !preview {
                            SearchResultGroup(
                                m: m, item: item, compact: compact, layout: layout, showPreviews: showPreviews
                            )
                            .id(item.id)
                        } else {
                            ConversationRow(
                                avatarsOnly: compact, m: m, item: item, last: index.latest(in: item), layout: layout,
                                previewOnly: preview, showPreviews: showPreviews
                            )
                            .id(item.id)
                        }
                    }
                    if m.priorityRemainder > 0 {
                        Button(compact ? "More" : "Show \(m.priorityRemainder) more") {
                            m.route.expandedPriority = true
                        }.buttonStyle(.link).padding(.vertical, 10)
                    }
                    if m.hasMore {
                        Button("More") { m.searchLimit += 100 }.buttonStyle(.link).padding(.vertical, 10)
                    }
                    if list.isEmpty && m.newMessage == nil && !compact {
                        Text(
                            m.searching
                                ? "Searching…" : m.route.page == .search ? "No local matches" : "No conversations"
                        )
                        .foregroundStyle(.secondary).padding(.vertical, 20)
                    }
                }.scrollTargetLayout(isEnabled: preparesSummaries)
                    .padding(.horizontal, compact ? 0 : 10).padding(.vertical, compact ? 7 : 0)
                    .id(Anchor.top)
            }.scrollIndicators(.hidden)
                .onChange(of: scope) { old, new in
                    guard old != nil, new != nil else { return }
                    proxy.scrollTo(Anchor.top, anchor: .top)
                }
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    // Treat a slight scroll (less than half a compact row) as still viewing the top.
                    geometry.contentOffset.y + geometry.contentInsets.top < 28
                } action: { _, value in
                    nearTop = value
                }
                .transaction { transaction in
                    // SwiftUI otherwise keeps the previous first row in place, hiding new mail just above it.
                    if nearTop && scope != nil {
                        transaction.scrollContentOffsetAdjustmentBehavior = .disabled
                    }
                }
                .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.1) { visibleIDs = Set($0) }
                .onChange(of: summaries) { old, new in
                    for row in old where !new.contains(row) { m.summaries.cancelPrefetch(id: row.id) }
                }
                .onDisappear {
                    for row in summaries { m.summaries.cancelPrefetch(id: row.id) }
                }
                .task(id: summaries) {
                    guard !summaries.isEmpty else { return }
                    // Let scrolling settle before extracting text and starting the on-device model.
                    do {
                        try await Task.sleep(for: .milliseconds(200))
                        for row in summaries {
                            try Task.checkCancellation()
                            m.prefetchSummary(id: row.id)
                            await Task.yield()
                        }
                    } catch {}
                }
                .task(id: selected) {
                    await Task.yield()
                    if let selected, !Task.isCancelled { proxy.scrollTo(selected) }
                }
                .task(id: target) {
                    guard let target else { return }
                    await Task.yield()
                    if !Task.isCancelled { proxy.scrollTo(target) }
                }
        }
    }
}

struct SelectedTab: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Capsule().fill(.white.opacity(scheme == .light ? 1 : 0.2))
            .shadow(color: .black.opacity(0.15), radius: 1.6, y: 0.8)
            .overlay { if contrast == .increased { Capsule().strokeBorder(.primary) } }
    }
}

private struct InboxScopePicker: View {
    @Binding var selection: InboxScope
    let priority: Int
    let all: Int
    @Namespace private var positions
    @GestureState private var dragging: InboxScope?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
    @FocusState private var focused: InboxScope?
    @State private var hovered: InboxScope?

    var body: some View {
        HStack(spacing: 0) {
            ForEach(InboxScope.allCases, id: \.self) { scope in
                tab(scope)
            }
        }
        .background {
            SelectedTab()
                .matchedGeometryEffect(id: dragging ?? selection, in: positions, isSource: false)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: dragging ?? selection)
        .simultaneousGesture(
            DragGesture(minimumDistance: 3)
                .updating($dragging) { value, state, _ in state = scope(at: value.location.x) }
                .onEnded { value in
                    let target = scope(at: value.location.x)
                    if target != selection { selection = target }
                }
        )
        .padding(2).background(.primary.opacity(0.07), in: .capsule)
        .fixedSize()
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { key in
            let leading = (key.key == .leftArrow) == (direction == .leftToRight)
            let scope: InboxScope = leading ? .priority : .all
            focused = scope
            if selection != scope { selection = scope }
            return .handled
        }
        .accessibilityRepresentation {
            Picker("Inbox view", selection: $selection) {
                ForEach(InboxScope.allCases, id: \.self) { scope in
                    let count = scope == .priority ? priority : all
                    Text(scope.rawValue).accessibilityValue(count > 0 ? "\(count) unread" : "").tag(scope)
                }
            }.pickerStyle(.segmented)
        }
    }

    private var priorityWidth: CGFloat { priority > 0 ? 99 : 71 }
    private var allWidth: CGFloat { all > 0 ? 81 : 53 }

    private func scope(at x: CGFloat) -> InboxScope {
        let leading = direction == .leftToRight ? x < priorityWidth : x >= allWidth
        return leading ? .priority : .all
    }

    private func tab(_ scope: InboxScope) -> some View {
        let selected = (dragging ?? selection) == scope
        let count = scope == .priority ? priority : all
        return Button {
            if selection != scope { selection = scope }
        } label: {
            HStack(spacing: 5) {
                Text(scope.rawValue).font(.system(size: 13, weight: .medium))
                if count > 0 {
                    Text(count > 999 ? "999+" : String(count))
                        .font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .frame(width: scope == .priority ? priorityWidth : allWidth, height: 25).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focused($focused, equals: scope)
        .background(.primary.opacity(hovered == scope && !selected ? 0.05 : 0), in: .capsule)
        .onHover { hovered = $0 ? scope : nil }
        .matchedGeometryEffect(id: scope, in: positions)
        .help(scope.rawValue + (count > 0 ? " · \(count) unread" : "") + (scope == .priority ? "  ⌘1" : "  ⌘2"))
    }
}

private struct DraftRow: View {
    let m: Model
    let draft: MailDraft
    let avatarsOnly: Bool
    let layout: ConversationLayout
    let showPreviews: Bool
    @State private var hovering = false

    private var active: Bool { m.newMessage?.id == draft.id }
    private var expanded: Bool { !avatarsOnly && layout != .compact && m.route.page != .search }

    var body: some View {
        let recipient = draft.to.trimmed.isEmpty ? "New Message" : draft.to
        let subject = draft.subject.isEmpty ? draft.suggestedSubject ?? "" : draft.subject
        let subjectFirst = layout == .subject && !subject.isEmpty
        let title = subjectFirst ? subject : recipient
        let subtitle = subjectFirst ? recipient : subject
        let preview =
            showPreviews ? draft.text.singleLine.fallback(draft.files.map(\.name).joined(separator: ", ")) : ""
        Button {
            if !active { m.composing = draft }
        } label: {
            if avatarsOnly {
                avatar(44).sidebarAvatar(selected: active)
            } else {
                ConversationRowLabel(layout: layout, expanded: expanded, hasPreview: expanded && !preview.isEmpty) {
                    avatar(layout.avatarSize)
                } content: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(verbatim: title).font(layout.titleFont)
                            if !draft.files.isEmpty { Image(systemName: "paperclip").font(.caption) }
                            Spacer(minLength: 0)
                        }
                        if expanded && !subtitle.isEmpty {
                            Text(verbatim: subtitle).font(layout.subtitleFont.weight(.medium)).help(subtitle)
                        }
                        if !preview.isEmpty || (!expanded && !subtitle.isEmpty) {
                            Text(verbatim: preview.isEmpty ? subtitle : "Draft · " + preview)
                                .font(layout.subtitleFont)
                                .foregroundStyle(expanded ? Color.primary.opacity(0.68) : Color.secondary)
                        }
                    }.lineLimit(1).padding(.trailing, active ? 30 : 0)
                }
            }
        }
        .buttonStyle(ConversationButtonStyle(selected: active && !avatarsOnly, hovering: hovering, expanded: expanded))
        .accessibilityAddTraits(active ? .isSelected : [])
        .help("Draft · " + recipient).accessibilityLabel("Draft · " + recipient)
        .contextMenu {
            Button("New Message") { m.compose() }
            Button("Manage Drafts…") { m.showMailboxPage(.drafts) }
        }
        .overlay(alignment: avatarsOnly ? .topTrailing : .trailing) {
            if active {
                let action = draft.isEmpty ? "Cancel" : "Discard Draft"
                Button {
                    m.discardNewMessage(draft.id)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 17))
                        .symbolRenderingMode(.hierarchical)
                        .background(.background, in: .circle)
                        .frame(width: 26, height: 26).contentShape(.rect)
                }
                .buttonStyle(.plain).disabled(m.composeImport.busy)
                .accessibilityLabel(action).help(action)
                .padding(.trailing, avatarsOnly ? 0 : 8)
                .offset(x: avatarsOnly ? 4 : 0, y: avatarsOnly ? -3 : 0)
            }
        }
        .onHover { hovering = $0 }
    }

    private func avatar(_ size: CGFloat) -> some View {
        Image(systemName: "square.and.pencil").font(.system(size: size * 0.45, weight: .medium))
            .foregroundStyle(.white).frame(width: size, height: size)
            .background(Color.accentColor.gradient, in: .circle)
    }
}
