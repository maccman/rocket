import RocketCore
import SwiftUI

extension Model {
    /// Use the same visibility, priority and sorting rules as the inbox without opening or reading a thread.
    func setupPreview(_ scope: InboxScope) -> (items: [Item], priority: Int, all: Int) {
        let key = ListRequest(Route(scope: scope), newest: newest, scope: scope, now: clock)
        var all = 0
        var priority = 0
        let focus = inboxFocus
        let showReports = showsAgentNotifications
        let items = db.filtered(newest: key.newest, index: conversations, priorityAt: scope == .priority ? clock : nil)
        {
            guard key.includes($0), !$0.sample, showReports || !$0.isNotification else { return false }
            all += 1
            if scope == .all && focus.includes($0, at: clock) { priority += 1 }
            return true
        }
        return (Array(items.prefix(4)), scope == .priority ? items.count : priority, all)
    }
}

struct InboxPreview: View {
    let m: Model
    @State private var scope = InboxScope.priority
    @State private var details = false
    @FocusState private var focusedThread: String?
    @FocusState private var focusedPriority: String?

    private var failed: [Mailbox] {
        m.db.activeMailboxes.filter { m.issues[$0.id] != nil || m.keychainRequired.contains($0.id) }
    }

    private func status(empty: Bool) -> (title: String, detail: String, action: String, symbol: String) {
        let active = m.db.activeMailboxes
        if active.isEmpty {
            return (
                "Sync is paused", "Your downloaded mail is available. Resume sync to check for new messages.",
                "Sync details", "pause.circle"
            )
        }
        if !failed.isEmpty {
            if empty {
                return (
                    "Waiting for your mail",
                    "Gmail is connected, but Rocket couldn’t finish syncing. You can retry now or open your inbox and sync later.",
                    "View sync issue", "exclamationmark.triangle"
                )
            }
            return (
                "Some mail couldn’t sync",
                "Gmail is connected. Check the affected account and retry when you’re ready.", "View sync issue",
                "exclamationmark.triangle"
            )
        }
        if let box = m.activeImport, m.db.preferences.refreshMinutes == 0 && !m.syncing.contains(box.id) {
            return (
                "Your import is waiting", "You have manual sync enabled. Continue the import from sync details.",
                "Sync details", "pause.circle"
            )
        }
        if m.activeImport != nil || m.restoringGmail || !m.syncing.isEmpty {
            return (
                "Your mail is syncing", "You can start reading now. More mail will appear as Rocket syncs.",
                "Sync details", "arrow.triangle.2.circlepath"
            )
        }
        if active.count < m.db.mailboxes.count || active.contains(where: { m.lastSync($0.id) == nil }) {
            return (
                "Your inbox", "Check sync details to see which accounts are up to date.", "Sync details", "info.circle"
            )
        }
        return (
            "Your inbox is ready", "Start with conversations that need you. Switch to All for the rest.", "Synced",
            "checkmark.circle"
        )
    }

    var body: some View {
        let preview = m.setupPreview(scope)
        let shortcutID = focusedPriority ?? focusedThread ?? preview.items.first(where: \.canCorrectPriority)?.id
        let interrupted = preview.all == 0 && !failed.isEmpty
        let state = status(empty: preview.all == 0)
        SetupPane(title: state.title, subtitle: state.detail, back: { m.showSetup(.assistant) }) {
            if interrupted {
                MailboxProgress(m: m)
            } else {
                HStack {
                    Picker("Inbox", selection: $scope) {
                        Text("Priority  \(preview.priority)").tag(InboxScope.priority)
                        Text("All  \(preview.all)").tag(InboxScope.all)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.large)
                    Spacer()
                    Button(state.action, systemImage: state.symbol) { details = true }.buttonStyle(SetupLink())
                }
                VStack(spacing: 0) {
                    if preview.items.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "tray").font(.title).foregroundStyle(.secondary)
                            Text(preview.all == 0 ? "No conversations here yet" : "Nothing in Priority yet").font(
                                .headline)
                            if preview.all > 0 {
                                Text("You can move a conversation here from All.").foregroundStyle(.secondary)
                                Button("Show All") { scope = .all }.buttonStyle(SetupLink())
                            }
                        }.padding(40).frame(maxWidth: .infinity)
                    } else {
                        ForEach(preview.items) { item in
                            if item.id != preview.items.first?.id { Divider() }
                            row(item)
                        }
                    }
                }.setupCard()
                if let message = m.message, m.reversal?.priorityID != nil {
                    HStack {
                        Label(message, systemImage: "checkmark").foregroundStyle(.secondary)
                        Spacer()
                        Button("Undo") { m.undo() }.buttonStyle(SetupLink()).keyboardShortcut("z")
                    }.padding(13).setupCard()
                } else if preview.all > 0 {
                    SetupHint("info.circle", "Change Priority with the arrows or ⇧P. Your mail stays in All.")
                }
            }
        } actions: {
            if interrupted {
                Button("Open inbox") { m.finishSetup(scope: scope) }.buttonStyle(SetupLink())
            } else {
                Button {
                    m.finishSetup(scope: scope)
                } label: {
                    HStack {
                        Text("Open \(scope.rawValue)")
                        Image(systemName: "arrow.right")
                    }
                }.buttonStyle(SetupPrimary()).keyboardShortcut(.defaultAction)
            }
        }
        .onAppear { scope = m.db.preferences.preferAll == true ? .all : .priority }
        .background {
            InboxKeyMonitor { event in
                guard m.setupStep == .inbox, event.rocketShortcut == .changePriority,
                    let item = preview.items.first(where: { $0.id == shortcutID }),
                    let action = m.priorityAction(item)
                else { return false }
                if !event.isARepeat { m.correctPriority(item, to: action == .priority) }
                return true
            }
        }
        .sheet(isPresented: $details) {
            VStack(alignment: .leading, spacing: 20) {
                Text("Gmail sync").font(.title2.bold())
                ScrollView { MailboxProgress(m: m) }.frame(maxHeight: 380).scrollBounceBehavior(.basedOnSize)
                HStack {
                    Spacer()
                    Button("Done") { details = false }.keyboardShortcut(.defaultAction)
                }
            }.frame(width: 480).padding(24)
        }
    }

    private func row(_ item: Item) -> some View {
        let name = m.conversationName(for: item)
        return HStack(spacing: 15) {
            Button {
                m.finishSetup(scope: scope, opening: item)
            } label: {
                HStack(spacing: 13) {
                    ConversationAvatar(item: item, name: name, size: 37)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: name).font(.system(size: 15, weight: .semibold))
                        Text(verbatim: item.title).foregroundStyle(.secondary)
                    }.lineLimit(1)
                    Spacer()
                    Text(item.date, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                        .font(.callout).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).focusable().focused($focusedThread, equals: item.id)
            if item.canCorrectPriority {
                PriorityButton(m: m, item: item)
                    .focusable().focused($focusedPriority, equals: item.id)
                    .buttonStyle(.plain).labelStyle(.iconOnly).font(.title3).foregroundStyle(Color.rocket)
            }
        }.padding(.horizontal, 16).padding(.vertical, 12)
    }
}
