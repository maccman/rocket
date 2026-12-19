import AppKit
import RocketCore
import SwiftUI

/// The sidebar and reader share a handle, not a snapshot of an editable contact.
@MainActor @Observable final class ContactBook {
    var handle: String?
    var query = ""
    var editing: Identity?
    var removing: Identity?
    var importing: [Identity]?
    var focusSearch = 0
    var teamExpanded = true
    var othersExpanded = true

    struct Directory {
        let team: [Identity]
        let others: [Identity]
        let selected: Identity?
    }

    func directory(in db: Inbox) -> Directory {
        let search = query.trimmed
        let people = db.people.filter { $0.matches(search) }
        let team = people.filter { $0.isOnTeam(db.teammates) }
        let others = people.filter { !$0.isOnTeam(db.teammates) }
        return Directory(
            team: team, others: others,
            selected: people.first { $0.handle == handle } ?? team.first ?? others.first)
    }

    func reveal(_ person: Identity, in db: Inbox) {
        handle = person.handle
        if !person.matches(query.trimmed) { query = "" }
        if person.isOnTeam(db.teammates) { teamExpanded = true } else { othersExpanded = true }
    }

    func load(in m: Model) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let people = try Identity.validated(JSONDecoder().decode([Identity].self, from: Data(contentsOf: url)))
            _ = try Identity.validated(m.db.people + people)
            importing = people
        } catch { m.error = error.localizedDescription }
    }
}

struct PeopleView<Title: View>: View {
    let m: Model
    let title: Title
    @FocusState private var finding: Bool
    private var book: ContactBook { m.contactBook }

    var body: some View {
        @Bindable var book = book
        let directory = book.directory(in: m.db)
        let selection = directory.selected?.handle
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                title
                Spacer(minLength: 4)
                Menu {
                    Button("Import Directory…") { book.load(in: m) }
                    Button("Export Directory…") { export() }.disabled(m.db.people.isEmpty)
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 17)).frame(width: 30, height: 30)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Directory options").help("Directory options")
                Tool("person.badge.plus", "Add person") { book.editing = Identity() }
            }.padding(.leading, 19).padding(.trailing, 13).padding(.top, 5)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").accessibilityHidden(true)
                TextField("Find people", text: $book.query)
                    .textFieldStyle(.plain).foregroundStyle(.primary).focused($finding)
                    .onSubmit { if let person = directory.selected { choose(person) } }
                    .onExitCommand {
                        if book.query.isEmpty { finding = false } else { book.query = "" }
                    }
                if !book.query.isEmpty {
                    Button("Clear search", systemImage: "xmark.circle.fill") {
                        book.query = ""
                        finding = true
                    }.buttonStyle(.plain).labelStyle(.iconOnly)
                } else if m.item == nil && m.newMessage == nil {
                    Text(Shortcut.search.label).font(.caption).accessibilityHidden(true)
                }
            }
            .foregroundStyle(Color.dim).padding(.horizontal, 10).frame(height: 32)
            .background(Color.ink.opacity(0.055), in: .rect(cornerRadius: 9))
            .overlay { if finding { RoundedRectangle(cornerRadius: 9).stroke(Color.accentColor, lineWidth: 2) } }
            .padding(.horizontal, 17).padding(.vertical, 12)
            .onChange(of: book.focusSearch) { finding = true }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        section(
                            "My team", people: directory.team, team: true, expanded: $book.teamExpanded,
                            selection: selection)
                        section(
                            directory.team.isEmpty ? "Contacts" : "Other contacts", people: directory.others,
                            team: false, expanded: $book.othersExpanded, selection: selection)
                        if selection == nil {
                            Text(m.db.people.isEmpty ? "No contacts yet" : "No people found")
                                .foregroundStyle(.secondary).padding(.top, 22)
                        }
                    }.padding(.horizontal, 10).padding(.bottom, 12)
                }
                .onChange(of: selection, initial: true) {
                    if let selection { proxy.scrollTo(selection) }
                }
                .focusable()
                .onMoveCommand { direction in
                    guard direction == .up || direction == .down else { return }
                    let visible =
                        (book.teamExpanded || !book.query.isEmpty ? directory.team : [])
                        + (book.othersExpanded || !book.query.isEmpty ? directory.others : [])
                    guard !visible.isEmpty else { return }
                    let index = visible.firstIndex { $0.handle == selection }
                    let next = (index ?? (direction == .down ? -1 : visible.count)) + (direction == .down ? 1 : -1)
                    if visible.indices.contains(next) { choose(visible[next]) }
                }
            }
        }
        .sheet(item: $book.editing) { person in ContactEditor(m: m, person: person, original: person) }
        .alert(
            "Import \(book.importing?.count ?? 0) contacts?",
            isPresented: Binding(get: { book.importing != nil }, set: { if !$0 { book.importing = nil } }),
            presenting: book.importing
        ) { people in
            Button("Add Contacts") {
                do {
                    let updated = try Identity.validated(m.db.people + people)
                    try m.updatePeople(updated, teammates: m.db.teammates, notice: "Contacts imported")
                } catch { m.error = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("These contacts will be added on this Mac. Only import directories you trust.")
        }
        .alert(
            "Remove this contact?",
            isPresented: Binding(get: { book.removing != nil }, set: { if !$0 { book.removing = nil } }),
            presenting: book.removing
        ) { person in
            Button("Remove", role: .destructive) {
                guard m.db.people.contains(person) else {
                    m.error = "Contact changed. Review it again before removing."
                    return
                }
                do {
                    let change = m.db.removingContact(person)
                    try m.updatePeople(change.people, teammates: change.teammates, notice: "Contact removed")
                } catch { m.error = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func choose(_ person: Identity) {
        finding = false
        book.reveal(person, in: m.db)
        if m.route.thread != nil { m.back() } else { m.leaveNewMessage() }
    }

    @ViewBuilder private func section(
        _ title: String, people: [Identity], team: Bool, expanded: Binding<Bool>, selection: String?
    ) -> some View {
        if !people.isEmpty {
            Button {
                expanded.wrappedValue.toggle()
            } label: {
                HStack(spacing: 5) {
                    Text(title)
                    if team { Image(systemName: "lock").font(.system(size: 10)) }
                    Spacer()
                    if book.query.isEmpty {
                        Image(systemName: expanded.wrappedValue ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10))
                    }
                }
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 10).frame(height: 32).contentShape(.rect)
            }
            .buttonStyle(.plain).disabled(!book.query.isEmpty)
            .padding(.top, team ? 0 : 7)
            if expanded.wrappedValue || !book.query.isEmpty {
                ForEach(people) { person in
                    let active = selection == person.handle
                    Button {
                        choose(person)
                    } label: {
                        HStack(spacing: 11) {
                            DirectoryAvatar(person: person, size: 35)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(verbatim: person.name).font(.system(size: 14, weight: .medium))
                                    ContactKind(person: person)
                                }
                                Text(verbatim: "@" + person.handle).font(.system(size: 12)).foregroundStyle(.secondary)
                            }.lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 9).frame(height: 53)
                        .background(active ? Color.paired(0xE2E7FC, 0x364575) : .clear, in: .rect(cornerRadius: 11))
                    }
                    .buttonStyle(Hover())
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .help(person.name + " · " + person.email)
                    .contextMenu { ContactActions(m: m, person: person, includeEdit: true) }
                    .accessibilityActions { ContactActions(m: m, person: person, includeEdit: true) }
                }
            }
        }
    }

    func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Rocket People.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(m.db.people).write(to: url, options: .atomic)
        } catch { m.error = error.localizedDescription }
    }
}

struct ContactActions: View {
    let m: Model
    let person: Identity
    var includeEdit = false

    var body: some View {
        if includeEdit {
            Button("Message") { m.compose(address: person.email) }
            Button("Edit…") { m.contactBook.editing = person }
            Divider()
        }
        Button("Choose Photo…") {
            do { try m.photos.customize(person.email) } catch {
                m.error = error.localizedDescription
            }
        }
        if m.photos.hasCustom(person.email) {
            Button("Remove Custom Photo") {
                do { try m.photos.customize(person.email, remove: true) } catch {
                    m.error = error.localizedDescription
                }
            }
        }
        Divider()
        Button("Remove…", role: .destructive) { m.contactBook.removing = person }
    }

}

struct ContactEditor: View {
    let m: Model
    @State var person: Identity
    let original: Identity
    @Environment(\.dismiss) var dismiss
    @State var issue: String?
    @State private var onTeam: Bool?
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(original.handle.isEmpty ? "New contact" : "Edit contact").font(.title2.weight(.medium))
            TextField("Display name", text: $person.name)
            TextField("@handle", text: $person.handle)
            TextField("Email address", text: $person.email)
            Picker("Type", selection: $person.kind) {
                ForEach(Identity.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            if person.kind != .group {
                Toggle(
                    "On my team",
                    isOn: Binding(
                        get: { onTeam ?? (m.db.teammates?.contains(person.email.trimmed.lowercased()) == true) },
                        set: { onTeam = $0 }))
                Text("Team members can be selected for internal discussions. Check their exact email address.").font(
                    .callout
                ).foregroundStyle(Color.dim)
            }
            if let issue { Text(issue).foregroundStyle(Color.sun) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    do {
                        guard original.handle.isEmpty || m.db.people.contains(original) else {
                            throw Problem("Contact changed. Reopen it before editing.")
                        }
                        let change = try m.db.savingContact(
                            person, replacing: original.handle.isEmpty ? nil : original,
                            onTeam: person.kind == .group ? nil : onTeam)
                        try m.updatePeople(change.people, teammates: change.teammates, notice: "Contact saved")
                        m.contactBook.reveal(change.contact, in: m.db)
                        dismiss()
                    } catch { issue = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.textFieldStyle(.roundedBorder).frame(width: 410).padding(24)
            .onChange(of: person.email) { onTeam = nil }
    }
}
