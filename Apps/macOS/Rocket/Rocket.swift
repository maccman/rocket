import Combine
import Network
import RocketCore
import SwiftUI

struct RocketApp: App {
    @State private var model: Model
    @Environment(\.openWindow) private var openWindow

    init() {
        let model = Model()
        MailNotifications.install(in: model)
        _model = State(initialValue: model)
    }

    private var appearance: ColorScheme? {
        switch model.db.preferences.appearance {
        case "Dark": .dark
        case "Light": .light
        default: nil
        }
    }

    var body: some Scene {
        Window("Rocket", id: "main") {
            RootView(model: model).environment(model.photos)
                .preferredColorScheme(appearance)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    model.stop()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
                    model.save()
                }
        }
        .windowToolbarStyle(.unified)
        .onChange(of: model.notificationToOpen, initial: true) { _, thread in
            guard let thread else { return }
            model.notificationThread = nil
            openWindow(id: "main")
            NSApp.activate()
            model.openMailNotification(thread)
        }
        .defaultSize(width: model.setupStep == nil ? 1150 : 960, height: model.setupStep == nil ? 778 : 650)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Rocket") {
                    var options: [NSApplication.AboutPanelOptionKey: Any] = [:]
                    if let repo = Bundle.main.object(forInfoDictionaryKey: "RocketRepository") as? String,
                        !repo.isEmpty, let url = URL(string: "https://github.com/\(repo)/releases/latest")
                    {
                        options[.credits] = NSAttributedString(string: "Latest Release", attributes: [.link: url])
                    }
                    NSApp.orderFrontStandardAboutPanel(options: options)
                }
                if model.updates.configured {
                    Button("Check for Updates…") { model.updates.check() }.disabled(!model.updates.canCheck)
                }
            }
            CommandGroup(replacing: .newItem) {
                if model.setupStep == nil {
                    Button("New Message…") {
                        model.compose()
                        openWindow(id: "main")
                    }.keyboardShortcut(Shortcut.newMessage.binding)
                    Button("Quick Lookup…") { model.toggleLookup() }.keyboardShortcut(Shortcut.quickLookup.binding)
                    if model.showingContacts && model.item == nil {
                        Button("Find People") { model.contactBook.focusSearch += 1 }.keyboardShortcut(
                            Shortcut.search.binding)
                    } else {
                        Button("Search Conversations") { model.startSearch() }.keyboardShortcut(Shortcut.search.binding)
                    }
                    Button("Sync Now") { model.refresh(manual: true) }.keyboardShortcut(Shortcut.sync.binding)
                }
            }
            CommandGroup(replacing: .sidebar) {
                if model.setupStep == nil {
                    Button("Toggle Avatar Sidebar") { model.toggleSidebar += 1 }.keyboardShortcut(
                        Shortcut.toggleSidebar.binding)
                    SidebarPicker().pickerStyle(.menu)
                    ConversationLayoutMenu()
                    if model.route.page.supportsAccountFilter {
                        Menu("Filter") { ConversationFilterMenu(m: model) }
                    }
                }
            }
            CommandMenu("Go") {
                if model.setupStep == nil {
                    Button("Back") { model.back() }.keyboardShortcut(Shortcut.back.binding).disabled(
                        model.backStack.isEmpty)
                    Button("Forward") { model.forward() }.keyboardShortcut(Shortcut.forward.binding).disabled(
                        model.forwardStack.isEmpty)
                    Divider()
                    Button("Priority") { model.chooseScope(.priority) }.keyboardShortcut(Shortcut.priority.binding)
                    Button("All") { model.chooseScope(.all) }.keyboardShortcut(Shortcut.all.binding)
                    Button("Archive") { model.showMailboxPage(.archive) }.keyboardShortcut(Shortcut.archive.binding)
                    Divider()
                    Button("Newsletters") { model.showMailboxPage(.newsletters) }.keyboardShortcut(
                        Shortcut.newsletters.binding)
                    Button("Updates") { model.showMailboxPage(.updates) }.keyboardShortcut(Shortcut.updates.binding)
                    Button("Promotions") { model.showMailboxPage(.promotions) }.keyboardShortcut(
                        Shortcut.promotions.binding)
                    Button(Page.drafts.rawValue) { model.showMailboxPage(.drafts) }.keyboardShortcut(
                        Shortcut.drafts.binding)
                    Button("Connections") { model.showSettings(.connections) }.keyboardShortcut(
                        Shortcut.connections.binding)
                    Divider()
                    Button("Later") { model.showMailboxPage(.later) }
                    Button("Hidden") { model.showMailboxPage(.hidden) }
                    Button("People") { model.showMailboxPage(.people) }
                }
            }
            CommandGroup(replacing: .help) {
                Button("Set Up Rocket…") {
                    model.resumeSetup()
                    openWindow(id: "main")
                }.disabled(!model.canResumeSetup)
                Button("Sample Inbox…") {
                    openWindow(id: "main")
                    model.showSamples = true
                }.disabled(model.setupStep != nil)
                Menu("Troubleshooting") {
                    Button("Show Local Data in Finder") {
                        model.save()
                        NSWorkspace.shared.open(LocalPaths.support)
                    }
                }
                Button("Keyboard Shortcuts") { model.showKeys = true }.keyboardShortcut(Shortcut.showKeys.binding)
            }
        }

        Settings {
            PreferencesView(m: model).environment(model.photos)
                .preferredColorScheme(appearance)
                .onDisappear { model.save() }
        }
    }
}

struct RootView: View {
    @Bindable var model: Model
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @AppStorage(SidebarMode.preference) private var sidebarMode: SidebarMode = .automatic
    @State private var narrow = false
    @State private var expandedForSearch = false
    @State private var historyAccount: String?

    private var compact: Bool { sidebarMode == .icons || (sidebarMode == .automatic && narrow) }
    private var avatarsOnly: Bool { compact && !expandedForSearch }

    private var visibility: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { compact ? .detailOnly : .all },
            set: { value in
                if compact != (value == .detailOnly) { flipSidebar() }
            })
    }

    private func flipSidebar() {
        sidebarMode = avatarsOnly ? .expanded : .icons
        expandedForSearch = false
    }

    private var replySheet: Binding<MailDraft?> {
        Binding(
            get: { model.composing?.thread == nil ? nil : model.composing },
            set: { value in
                if model.newMessage == nil { model.composing = value }
            })
    }

    @ViewBuilder private var reader: some View {
        if let draft = model.newMessage ?? model.firstMessage?.message {
            ComposeView(m: model, draft: draft).id(draft.id)
        } else if let item = model.item {
            if item.usesTimeline {
                ConversationView(m: model, item: item).id(item.id)
            } else {
                ThreadView(m: model, item: item).id(item.id)
            }
        } else if model.route.page == .people {
            ContactProfile(m: model)
        } else {
            Listing(m: model)
        }
    }

    private var split: some View {
        NavigationSplitView(columnVisibility: visibility) {
            Sidebar(m: model)
                .frame(minWidth: 310, idealWidth: 337, maxWidth: 420)
                .navigationSplitViewColumnWidth(min: 310, ideal: 337, max: 420)
                .toolbar(removing: .sidebarToggle)
                .toolbar {
                    if !compact { ToolbarSpacer(.flexible, placement: .primaryAction) }
                    ToolbarItem(placement: .primaryAction) {
                        SidebarToolbar(m: model, compact: avatarsOnly, toggle: flipSidebar)
                    }.sharedBackgroundVisibility(.hidden)
                }
        } detail: {
            HStack(spacing: 0) {
                if compact {
                    // Show names and search hits in place. Opening the split sidebar can widen
                    // the window past the Automatic threshold and leave it expanded after search.
                    Sidebar(m: model, compact: avatarsOnly)
                        .frame(width: model.showingContacts || expandedForSearch ? 264 : 86)
                        .background(SidebarMaterial().ignoresSafeArea())
                        .overlay(alignment: .trailing) { Divider().ignoresSafeArea() }
                }
                VStack(spacing: 0) {
                    if model.route.page == .inbox && model.newMessage == nil {
                        InboxNotices(m: model)
                    }
                    if model.route.page == .search {
                        ConversationSearchBar(m: model)
                    }
                    reader.frame(maxWidth: .infinity, maxHeight: .infinity)
                    if model.route.page == .search,
                        let mailbox = model.db.mailbox(for: model.route.filters.mailAccount ?? historyAccount)
                            ?? model.db.mailboxes.first
                    {
                        MailHistoryBar(m: model, mailbox: mailbox, selection: $historyAccount).id(mailbox.id)
                    }
                }.background(Color.paper)
                    .modifier(ReaderToolbar(model: model, compact: compact))
            }
            .navigationTitle("")
        }
        // The avatar strip supplies its own material. Keep the reader toolbar backed when the split sidebar closes.
        .containerBackground(compact || reduceTransparency ? Color.shell : Color.clear, for: .window)
        .frame(minWidth: 880, minHeight: 560)
        .onGeometryChange(for: Bool.self) {
            $0.size.width < 1000
        } action: {
            narrow = $0
        }
        .onChange(of: model.toggleSidebar) { flipSidebar() }
        .onChange(of: model.focusSearch) { expandedForSearch = true }
        .onChange(of: model.route.page) { if model.route.page != .search { expandedForSearch = false } }
        .onChange(of: sidebarMode) { expandedForSearch = false }
        .task(
            id: SearchRefresh(
                request: model.searchRequest, revision: model.searchRequest == nil ? 0 : model.searchRevision)
        ) {
            await model.runSearch()
        }
        .onChange(of: model.route.query) { model.searchLimit = 100 }
        .onChange(of: model.route.filters) { model.selection = nil }
        .onChange(of: model.inboxScope) { model.selection = nil }
        .disabled(model.quickLookup != nil)
        .accessibilityHidden(model.quickLookup != nil)
        .overlay {
            if let lookup = model.quickLookup {
                LookupPanel(m: model, compact: compact, lookup: lookup)
            }
        }
    }

    @ViewBuilder private var mainContent: some View {
        if let step = model.setupStep {
            Onboarding(m: model, step: step)
        } else {
            split
                .modifier(
                    AttachmentDrop(
                        title: model.firstMessage != nil
                            ? "Attach to next message"
                            : model.newMessage == nil ? "New message with attachments" : "Attach to message",
                        accept: model.attachToMessage)
                )
                .background {
                    InboxKeyMonitor { event in
                        model.handleInboxKey(event, editor: event.window?.firstResponder as? NSText)
                    }
                }
        }
    }

    private var windowContent: some View {
        mainContent
            .onOpenURL { model.handleOpenURL($0) }
            .onChange(of: model.db.mcpAccounts, initial: true) { model.configureMCP() }
            .onChange(of: model.settingsRequest) { openSettings() }
            .onChange(of: model.db.preferences.showSample) { _, visible in
                if !visible { model.clearSampleNavigation() }
            }
            .sheet(item: replySheet) { draft in ComposeView(m: model, draft: draft) }
            .sheet(item: $model.customSnooze) { item in SnoozeSheet(m: model, item: item) }
            .sheet(isPresented: $model.showSamples) { SampleSettings(m: model) }
            .sheet(isPresented: $model.showKeys) { KeysView() }
            .alert("Rocket", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
                Button("OK") { model.error = nil }
            } message: {
                Text(model.error ?? "")
            }
            .onAppear {
                if model.setupStep == nil,
                    model.route.page == .inbox && model.route.thread == nil && model.newMessage == nil,
                    let row = model.rows.first(where: { !$0.unread || $0.sample })
                {
                    model.open(row.id)
                }
                NSApp.setActivationPolicy(.regular)
                NSApp.activate(ignoringOtherApps: true)
                model.appActive = NSApp.isActive
                model.scheduleIndex()
            }
            .onDisappear { model.stop() }
    }

    var body: some View {
        windowContent
            .onChange(of: model.dockUnread, initial: true) { _, count in
                NSApp.dockTile.badgeLabel = count == 0 ? nil : String(count)
            }
            .onChange(of: model.dbGeneration) {
                // Reading one thread and receiving another can leave the badge unchanged.
                model.mailNotifications?.removeStale()
            }
            .onChange(of: model.clock) { model.mailNotifications?.removeStale() }
            .onChange(of: model.canNotifyAboutMail, initial: true) { _, ready in
                if ready { model.mailNotifications?.requestAccess() }
            }
            .onReceive(
                DistributedNotificationCenter.default().publisher(for: AgentNotice.wake).receive(on: RunLoop.main)
            ) {
                _ in
                model.importReports()
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
                model.wake()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                model.becameActive()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                model.appActive = false
            }
            .task(id: model.useMacPhotos ? model.appActive : nil) {
                await model.refreshContactPhotos()
            }
            .task(id: model.nextRefresh) { await model.waitForRefresh() }
            .task(id: model.mailReview) { await model.prepareMail() }
            .task(id: model.outreachScan) { await model.reviewOutreach() }
            .task {
                model.updates.start()
                await model.restoreGmail()
                model.refresh(manual: false, immediateGmail: true)
                let network = NWPathMonitor()
                network.pathUpdateHandler = { path in
                    guard path.status == .satisfied else { return }
                    Task { @MainActor in
                        if model.retries.values.contains(where: \.offline) { model.wake(fromSleep: false) }
                    }
                }
                network.start(queue: .main)
                defer { network.cancel() }
                while !Task.isCancelled {
                    model.periodicCheck()
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                }
            }
    }
}

/// A separate Settings window can be key while the inbox remains onscreen.
/// Only dispatch shortcuts to the window hosting this view.
struct InboxKeyMonitor: NSViewRepresentable {
    var matching: NSEvent.EventTypeMask = .keyDown
    let handle: (NSEvent) -> Bool

    final class Coordinator {
        var monitor: Any?
        var handle: ((NSEvent) -> Bool)?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: matching) {
            [weak view, weak coordinator] event in
            guard let window = view?.window, event.window === window, window.isKeyWindow,
                window.attachedSheet == nil
            else { return event }
            return coordinator?.handle?(event) == true ? nil : event
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { context.coordinator.handle = handle }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
    }
}

extension Color {
    static func paired(_ light: Int, _ dark: Int) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                let code = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
                return NSColor(
                    srgbRed: CGFloat(code >> 16) / 255, green: CGFloat((code >> 8) & 255) / 255,
                    blue: CGFloat(code & 255) / 255, alpha: 1)
            })
    }
    static let shell = Color(nsColor: .windowBackgroundColor)
    static let paper = Color(nsColor: .textBackgroundColor)
    static let ink = Color(nsColor: .labelColor)
    static let dim = Color(nsColor: .secondaryLabelColor)
    static let faint = Color(nsColor: .secondaryLabelColor)
    static let rule = Color(nsColor: .separatorColor).opacity(0.6)
    static let edge = Color(nsColor: .separatorColor)
    static let sun = Color(nsColor: .systemOrange)
    static let highlight = Color(nsColor: .unemphasizedSelectedContentBackgroundColor)
}

struct Hover: ButtonStyle {
    var active = false
    @State private var over = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle())
            .background(
                configuration.isPressed
                    ? Color.ink.opacity(0.12)
                    : active ? Color.highlight : over ? Color.ink.opacity(0.045) : Color.clear,
                in: .rect(cornerRadius: 8)
            )
            .onHover { over = $0 }
    }
}

struct Tool: View {
    let symbol: String
    let help: String
    var action: () -> Void
    init(_ symbol: String, _ help: String, action: @escaping () -> Void) {
        self.symbol = symbol
        self.help = help
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(Color.dim).frame(
                width: 30, height: 30)
        }
        .buttonStyle(Hover()).help(help).accessibilityLabel(help)
    }
}

struct Key: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 11, weight: .medium)).foregroundStyle(Color.faint)
            .padding(.horizontal, 5).frame(minWidth: 19, minHeight: 18).background(
                Color.paper.opacity(0.6), in: .rect(cornerRadius: 4)
            )
            .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(Color.edge, lineWidth: 0.7) }
    }
}

struct Mark: View {
    let source: Source
    var size: CGFloat = 16
    private static let images: [Source: NSImage] = Dictionary(
        uniqueKeysWithValues: Source.allCases.compactMap { source -> (Source, NSImage)? in
            let name = source == .codex ? "openai" : source.rawValue.lowercased()
            let path =
                Bundle.main.url(forResource: name, withExtension: "svg", subdirectory: "Marks")
                ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(
                    "Resources/Marks/\(name).svg")
            guard let image = NSImage(contentsOf: path) else { return nil }
            return (source, image)
        })
    var body: some View {
        Group {
            if let image = Self.images[source] {
                Image(nsImage: image).renderingMode(source == .gmail ? .original : .template)
                    .resizable().scaledToFit()
                    .foregroundStyle(
                        source == .claude
                            ? Color(red: 0.83, green: 0.44, blue: 0.32)
                            : Color.ink)
            } else {
                Image(systemName: source.agent ? "sparkles" : "tray")
            }
        }.frame(width: size, height: size).accessibilityLabel(source.rawValue)
    }
}
