import RocketCore
import SwiftUI

struct MailHome: View {
    private static let minimumInboxWidth: CGFloat = 310
    @Bindable var m: Model
    @Binding var settings: Bool
    @Environment(\.horizontalSizeClass) private var size
    @State private var mailboxes = false
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var splitWidth: CGFloat = 0
    @State private var readerWidth: CGFloat = 0
    @State private var people = false
    @State private var rule: Item?

    private var path: Binding<[String]> {
        Binding(
            get: { m.route.thread.map { [$0] } ?? [] },
            set: { next in
                if next.isEmpty, m.route.thread != nil { m.back() }
            })
    }

    var body: some View {
        Group {
            if size == .regular {
                NavigationSplitView(columnVisibility: $columns) {
                    inbox.navigationSplitViewColumnWidth(min: Self.minimumInboxWidth, ideal: 370, max: 480)
                } detail: {
                    NavigationStack { selection }
                        .onGeometryChange(for: CGFloat.self) {
                            $0.size.width
                        } action: {
                            readerWidth = $0
                        }
                }
                .navigationSplitViewStyle(.balanced)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.width
                } action: {
                    splitWidth = $0
                }
                .onChange(of: m.route.thread) {
                    // Dismiss the overlay on selection, leaving side-by-side panes alone.
                    if m.route.thread != nil, splitWidth - readerWidth < Self.minimumInboxWidth {
                        columns = .detailOnly
                    }
                }
                .onChange(of: m.route.thread == nil && columns == .detailOnly, initial: true) { _, empty in
                    // If the reader is empty, keep the inbox accessible on
                    // narrow iPads as well as after closing a conversation.
                    if empty { columns = .all }
                }
            } else {
                NavigationStack(path: path) {
                    inbox
                        .navigationDestination(for: String.self) { id in
                            if let item = m.lookup(id) {
                                ThreadView(m: m, item: item, rule: $rule).id(id)
                            }
                        }
                }
            }
        }
        .overlay(alignment: .top) {
            if let notice = m.toolbarNotice {
                // Keep Undo and Dismiss out of the navigation bar's hit targets.
                MailNotice(m: m, notice: notice).padding(.horizontal, 16).padding(.top, 62)
                    .transition(.opacity).id(notice.id)
            }
        }
        .animation(.snappy, value: m.toolbarNotice?.id)
        .sheet(isPresented: $mailboxes) {
            Mailboxes(m: m, settings: $settings, people: $people)
        }
        .sheet(isPresented: $people) { PeopleSheet(m: m) }
        .sheet(item: $m.customSnooze) { item in
            SnoozeSheet(m: m, item: item)
                .presentationDetents([.height(445), .large]).presentationDragIndicator(.visible)
        }
        .sheet(item: $rule) { item in
            if let email = item.mailAccount { NewRule(m: m, account: email, sender: item.correspondent) }
        }
        .sheet(item: $m.composing) { draft in
            MessageEditor(m: m, id: draft.id)
        }
        .onChange(of: m.notificationToOpen, initial: true) { _, thread in
            guard let thread else { return }
            m.notificationThread = nil
            guard m.openMailNotification(thread) else { return }
            settings = false
            mailboxes = false
            people = false
            rule = nil
            m.customSnooze = nil
        }
    }

    private var inbox: some View {
        InboxView(m: m, mailboxes: $mailboxes, rule: $rule, settings: $settings)
    }

    @ViewBuilder private var selection: some View {
        if let item = m.item {
            ThreadView(m: m, item: item, rule: $rule).id(item.id)
        } else {
            ContentUnavailableView {
                Artwork.rocket.resizable().scaledToFit().frame(width: 110).accessibilityHidden(true)
                Text("Select a conversation")
            } actions: {
                Button("New message", systemImage: "square.and.pencil") { m.compose() }
                    .buttonStyle(.bordered)
            }
        }
    }
}

struct MailNotice: View {
    let m: Model
    let notice: ActionNotice

    var body: some View {
        HStack(spacing: 12) {
            Label(notice.text, systemImage: notice.symbol)
                .font(.subheadline.weight(.medium)).lineLimit(3)
            if m.pendingSend != nil || notice.undo != nil {
                Button("Undo") { m.undoToolbarNotice(notice.id) }
                    .font(.headline).frame(minHeight: 44).fixedSize(horizontal: true, vertical: false)
            }
            if m.pendingSend == nil {
                Button {
                    m.dismissToolbarNotice(notice.id)
                } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(.rect)
                }.accessibilityLabel("Dismiss").foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 18).frame(minHeight: 50)
        .glassEffect(.regular, in: .rect(cornerRadius: 25))
        .accessibilityElement(children: .contain)
    }
}

private struct Mailboxes: View {
    let m: Model
    @Binding var settings: Bool
    @Binding var people: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    mailbox(.inbox, "tray.fill", count: m.overview.unread)
                    mailbox(.later, "clock")
                    mailbox(.drafts, "doc", count: m.db.drafts.count)
                    mailbox(.archive, "archivebox")
                }
                Section {
                    mailbox(.newsletters, "newspaper", count: m.overview.newslettersUnread)
                    mailbox(.updates, "bell", count: m.overview.updatesUnread)
                    mailbox(.promotions, "tag", count: m.overview.promotionsUnread)
                    mailbox(.hidden, "eye.slash")
                }
                Section {
                    Button {
                        dismiss()
                        people = true
                    } label: {
                        Label("People", systemImage: "person.2")
                    }
                    Button {
                        dismiss()
                        settings = true
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                }
                if m.db.mailboxes.count > 1 {
                    Section("Accounts") {
                        Button {
                            m.filterMailbox(nil)
                            dismiss()
                        } label: {
                            HStack {
                                Label("All accounts", systemImage: "tray.2")
                                if m.route.filters.mailAccount == nil {
                                    Spacer()
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                        ForEach(m.db.mailboxes) { box in
                            Button {
                                m.filterMailbox(box.email)
                                dismiss()
                            } label: {
                                HStack {
                                    AccountLabel(m: m, box: box)
                                    if m.route.filters.mailAccount == box.email {
                                        Spacer()
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .environment(\.defaultMinListRowHeight, 50)
            .labelStyle(MailboxLabelStyle())
            .navigationTitle("Mailboxes")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
        }
    }

    private func mailbox(_ page: Page, _ icon: String, count: Int = 0) -> some View {
        let selected = m.route.page == page
        return Button {
            m.showMailboxPage(page)
            dismiss()
        } label: {
            HStack {
                Label(page.rawValue, systemImage: icon)
                Spacer()
                if selected {
                    Image(systemName: "checkmark").fontWeight(.semibold)
                } else if count > 0 && m.route.filters.mailAccount == nil {
                    Text(count, format: .number).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }.accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct MailboxLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 14) {
            configuration.icon.foregroundStyle(.tint).frame(width: 24)
            configuration.title.foregroundStyle(Color.primary)
        }
    }
}
