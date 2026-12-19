import RocketCore
import SwiftUI

extension Model {
    func savedName(for email: String, account: String) -> String? {
        db.people.first { $0.email == email }?.name ?? photos.google[account]?.names[email]
    }

    func toName(for email: String, account: String, thread: Item?) -> String? {
        if let saved = savedName(for: email, account: account) {
            return Address.contactName(saved, for: email)
        }
        guard let thread, thread.mailAccount == account, !thread.sample else { return nil }
        return thread.authenticatedName(for: email)
    }

    func conversationName(for item: Item) -> String {
        item.conversationName { savedName(for: $0, account: item.mailAccount ?? "") }
    }

    func recentRecipients(from account: String) -> [String] {
        recentContacts(from: account).map(\.email)
    }

    func recentContacts(from account: String) -> [PhotoContact] {
        let items = recentIDs.compactMap(visibleItem) + Array(rows.prefix(40))
        return items.filter { $0.sample ? account.isEmpty : $0.mailAccount == account }.flatMap { item in
            item.posts.suffix(8).reversed().compactMap { post -> PhotoContact? in
                guard let mail = post.mail, mail.uncertainAudience != true else { return nil }
                if post.mine {
                    guard mail.to.count == 1, let email = mail.to.first else { return nil }
                    return PhotoContact(email: email, name: email)
                }
                return PhotoContact(email: mail.from, name: post.author.singleLine)
            }
        }
    }
}

struct NewMessageRecipients: View {
    typealias Field = ComposeView.Field
    let m: Model
    let from: String
    let history: RecipientHistory
    @Binding var to: String
    @Binding var cc: String
    @Binding var showCc: Bool
    @Binding var edit: Field?
    var focus: FocusState<Field?>.Binding
    let next: Field
    // Only the last token in the active field can be both valid and still being typed.
    @State private var typing: Field?
    @State private var highlighted: String?
    @State private var recent: [String] = []
    @State private var histories: [Connection: RecipientHistory] = [:]

    private var otherMailboxes: [Mailbox] {
        guard m.db.mailbox(for: from) != nil else { return [] }
        return m.db.mailboxes.filter { $0.email != from }
    }

    private var samples: [PhotoContact] {
        guard m.db.preferences.showSample, m.db.mailboxes.isEmpty else { return [] }
        return Samples.members.map { PhotoContact(email: $0.email, name: $0.name) }
    }

    private func name(_ email: String) -> String {
        m.savedName(for: email, account: from)
            ?? samples.first { $0.email == email }?.name ?? history.names[email] ?? email
    }

    // A suggestion button can take keyboard focus while the user is still editing Cc.
    private var editing: Field {
        switch focus.wrappedValue {
        case .to: .to
        case .cc: .cc
        default: edit ?? .to
        }
    }

    private var includesCc: Bool { showCc || !cc.isEmpty || editing == .cc }

    private var addresses: DraftAddresses { DraftAddresses(to: to, cc: cc, people: m.db.people) }

    private func finishAddress() {
        let addresses = self.addresses
        guard let targets = addresses.to, !targets.isEmpty else {
            focus.wrappedValue = .to
            return
        }
        guard addresses.cc != nil else {
            focus.wrappedValue = .cc
            return
        }
        focus.wrappedValue = next
    }

    var body: some View {
        let targets = RecipientEntry(to, people: m.db.people, editingLast: typing == .to)
        let copies = RecipientEntry(cc, people: m.db.people, editingLast: typing == .cc)
        let picking =
            edit != nil || focus.wrappedValue == .to || focus.wrappedValue == .cc
            || targets.addresses.isEmpty || !targets.input.isEmpty || !copies.input.isEmpty
        let search = picking ? search(for: editing == .cc ? copies : targets) : nil
        VStack(spacing: 0) {
            address("To", text: $to, field: .to, entry: targets, search: search)
            if includesCc { address("Cc", text: $cc, field: .cc, entry: copies, search: search) }
            if let search {
                picker(search)
            } else {
                addressed(to: targets.addresses, cc: copies.addresses)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Cc may need to mount before it can take focus.
        .task(id: edit) {
            guard let edit, focus.wrappedValue != edit else { return }
            await Task.yield()
            if !Task.isCancelled { focus.wrappedValue = edit }
        }
        .onChange(of: focus.wrappedValue) { _, field in
            if let field, field != typing { typing = nil }
            switch field {
            case .to, .cc: edit = field
            case .subject, .body:
                edit = nil
                showCc = false
            case nil: break
            }
        }
        .task(id: from) {
            highlighted = nil
            recent = m.recentRecipients(from: from)
        }
        .task(id: otherMailboxes) {
            // Load independently so the selected mailbox never waits on the others.
            let db = m.db
            var snapshots: [Connection: RecipientHistory] = [:]
            for box in otherMailboxes {
                snapshots[box.id] = await db.recipientHistory(for: box)
                if Task.isCancelled { return }
            }
            histories = snapshots
        }
    }

    private func search(for entry: RecipientEntry) -> RecipientSearch {
        RecipientSearch(
            entry.searchText, people: m.db.people, contacts: (m.photos.google[from]?.contacts ?? []) + samples,
            history: history, otherField: editing == .cc ? to : cc,
            otherHistories: otherMailboxes.compactMap { histories[$0.id] })
    }

    private func accept(_ completed: String, in field: Field) {
        let entry = RecipientEntry(completed, people: m.db.people)
        if field == .cc { cc = entry.text } else { to = entry.text }
        typing = nil
        highlighted = nil
        focus.wrappedValue = field
    }

    private func picker(_ search: RecipientSearch) -> some View {
        let field = editing
        let suggestions = search.query.isEmpty ? search.recent(recent) : []
        let others = search.matches.filter { person in !suggestions.contains { $0.id == person.id } }
        return VStack(spacing: 8) {
            if search.matches.isEmpty {
                if search.query.isEmpty, let targets = addresses.to, !targets.isEmpty, let copies = addresses.cc {
                    addressed(to: targets, cc: copies)
                } else {
                    emptySearch(search)
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            if !suggestions.isEmpty {
                                heading("Recent")
                                HStack(alignment: .top, spacing: 6) {
                                    ForEach(suggestions) { person in
                                        Button {
                                            accept(search.completing(person), in: field)
                                        } label: {
                                            VStack(spacing: 8) {
                                                ContactAvatar(
                                                    name: person.name, email: person.email,
                                                    agent: person.kind == .agent, size: 52)
                                                Text(verbatim: person.name).lineLimit(1).font(.body.weight(.medium))
                                                if suggestions.contains(where: {
                                                    $0.id != person.id && $0.name == person.name
                                                }) {
                                                    Text(verbatim: person.email).font(.caption).foregroundStyle(
                                                        .secondary
                                                    )
                                                    .lineLimit(1).truncationMode(.middle)
                                                }
                                            }.frame(maxWidth: 118).padding(.vertical, 9)
                                        }.buttonStyle(Hover(active: highlighted == person.id)).help(person.email)
                                            .id(person.id)
                                    }
                                    if suggestions.count < 4 { Spacer(minLength: 0) }
                                }
                            }
                            if !others.isEmpty { heading(search.query.isEmpty ? "Contacts" : "Matches") }
                            ForEach(others) { person in
                                Button {
                                    accept(search.completing(person), in: field)
                                } label: {
                                    contact(person.name, person.email, kind: person.kind) {
                                        if let handle = person.handle {
                                            Text(handle).foregroundStyle(.secondary).lineLimit(1)
                                        } else if let account = person.otherAccount {
                                            Text("In \(account)").font(.callout).foregroundStyle(.secondary)
                                                .lineLimit(1).truncationMode(.middle).help(account)
                                        }
                                    }
                                }.buttonStyle(Hover(active: highlighted == person.id))
                            }
                        }
                    }
                    .onChange(of: highlighted) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                    .id(search.query)
                }
            }
        }
        .padding(.top, 6)
        .onChange(of: [to, cc]) { highlighted = nil }
        .onChange(of: editing) { highlighted = nil }
        .onDisappear { highlighted = nil }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 10).padding(.top, 16).padding(.bottom, 6)
    }

    private func address(
        _ title: String, text: Binding<String>, field: Field, entry: RecipientEntry, search: RecipientSearch?
    ) -> some View {
        let binding = Binding(
            get: { entry },
            set: { changed in
                typing = changed.input.isEmpty ? nil : field
                text.wrappedValue = changed.text
            })
        return HStack(alignment: .top, spacing: 10) {
            RecipientRow(
                title: title, entry: binding, people: m.db.people, name: name, focus: focus, field: field,
                submit: {
                    guard let search else { return }
                    if entry.input.isEmpty && highlighted == nil {
                        finishAddress()
                    } else if let completed = search.submitting(highlighted: highlighted) {
                        accept(completed, in: field)
                    } else {
                        highlighted = search.matches.first?.id
                    }
                },
                step: { offset in
                    guard let search, !search.matches.isEmpty else { return false }
                    let preferred = search.query.isEmpty ? search.recent(recent) : []
                    let matches =
                        preferred + search.matches.filter { person in !preferred.contains { $0.id == person.id } }
                    let index = matches.firstIndex { $0.id == highlighted } ?? -1
                    highlighted = matches[min(matches.count - 1, max(0, index + offset))].id
                    return true
                })
            if !includesCc && field == .to {
                Button("Cc") {
                    showCc = true
                    edit = .cc
                }.buttonStyle(.link).help("Add Cc").frame(height: 30)
            }
        }
        .padding(.horizontal, 4).padding(.vertical, 10)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func emptySearch(_ search: RecipientSearch) -> some View {
        let query = search.query
        return VStack(spacing: 8) {
            if let valid = search.typedAddress {
                Button {
                    if let completed = search.submitting(highlighted: nil) { accept(completed, in: editing) }
                } label: {
                    contact(valid, valid) { Image(systemName: "return").foregroundStyle(.secondary) }
                }.buttonStyle(Hover())
                Spacer()
            } else {
                Image(
                    systemName: query.isEmpty
                        ? "bubble.left.and.bubble.right.fill" : "person.crop.circle.badge.questionmark"
                )
                .font(.system(size: 38)).symbolRenderingMode(.hierarchical).foregroundStyle(Color.accentColor)
                Text(query.isEmpty ? "Start a conversation" : "No matching contacts").font(.headline)
                Text(
                    query.isEmpty
                        ? "Enter an email address or add contacts in People."
                        : "Enter a full email address to message someone new."
                )
                .foregroundStyle(.secondary)
            }
        }.frame(maxHeight: .infinity)
    }

    private func addressed(to: [String], cc: [String]) -> some View {
        let all = to + cc.filter { !to.contains($0) }
        return VStack(spacing: 0) {
            Spacer(minLength: 12)
            Button {
                focus.wrappedValue = .to
            } label: {
                VStack(spacing: 8) {
                    HStack(spacing: -14) {
                        ForEach(all.prefix(4), id: \.self) { email in
                            let agent = m.db.people.first { $0.email == email }?.kind == .agent
                            ContactAvatar(name: name(email), email: email, agent: agent, size: all.count == 1 ? 80 : 62)
                                .padding(2).background(Color.paper, in: .circle)
                        }
                    }
                    Text(verbatim: all.map(name).joined(separator: ", "))
                        .font(.title2.weight(.semibold)).lineLimit(2)
                    if all.count > 1 || name(to[0]) != to[0] {
                        Text(verbatim: all.joined(separator: "  ·  ")).foregroundStyle(.secondary).lineLimit(2)
                    }
                }.multilineTextAlignment(.center).truncationMode(.middle).contentShape(.rect)
            }.buttonStyle(.plain).help("Edit recipients")
            Spacer(minLength: 12)
        }
    }

    private func contact<Accessory: View>(
        _ name: String, _ email: String, kind: Identity.Kind? = nil, @ViewBuilder accessory: () -> Accessory
    ) -> some View {
        HStack(spacing: 12) {
            ContactAvatar(name: name, email: email, agent: kind == .agent, size: 36)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(name).font(.system(size: 14, weight: .medium))
                    if let kind, kind != .human { Text(kind.rawValue).font(.caption).foregroundStyle(.secondary) }
                }
                if name != email {
                    Text(verbatim: email).font(.callout).foregroundStyle(.secondary)
                }
            }.lineLimit(1).truncationMode(.middle)
            Spacer()
            accessory()
        }.padding(.horizontal, 10).frame(height: 52)
    }
}
