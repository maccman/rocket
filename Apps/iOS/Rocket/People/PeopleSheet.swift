import RocketCore
import SwiftUI
import UniformTypeIdentifiers

struct PeopleSheet: View {
    let m: Model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var adding = false
    @State private var importing = false
    @State private var contacts: [Identity]?
    @State private var exporting = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            let search = query.trimmed
            let people = m.db.people.filter { $0.matches(search) }
            let saved = Set(m.db.people.map(\.email))
            let google = m.photos.contacts.filter {
                !saved.contains($0.email)
                    && (search.isEmpty || $0.name.localizedStandardContains(search)
                        || $0.email.localizedStandardContains(search))
            }
            List {
                section("Team", people: people.filter { $0.isOnTeam(m.db.teammates) })
                section("Contacts", people: people.filter { !$0.isOnTeam(m.db.teammates) })
                if !google.isEmpty {
                    Section("Google Contacts") {
                        ForEach(google) { contact in
                            let person = Identity(name: contact.name, email: contact.email)
                            row(person)
                        }
                    }
                }
            }
            .overlay {
                if google.isEmpty && people.isEmpty {
                    if search.isEmpty {
                        ContentUnavailableView {
                            Label("No contacts yet", systemImage: "person.2")
                        } description: {
                            Text("Save a name and a handle, or add a teammate to start private discussions.")
                        } actions: {
                            Button("Add a contact") { adding = true }.buttonStyle(.borderedProminent)
                        }
                    } else {
                        ContentUnavailableView.search(text: query)
                    }
                }
            }
            .navigationTitle("People")
            .searchable(text: $query, prompt: "Name, handle or email")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
                ToolbarItemGroup(placement: .primaryAction) {
                    Menu {
                        Button("Import directory", systemImage: "square.and.arrow.down") { importing = true }
                        Button("Export directory", systemImage: "square.and.arrow.up") { exporting = true }
                            .disabled(m.db.people.isEmpty)
                    } label: {
                        Image(systemName: "ellipsis")
                    }.accessibilityLabel("Directory options")
                    Button("Add person", systemImage: "plus") { adding = true }
                }
            }
            .sheet(isPresented: $adding) { PersonEditor(m: m, person: Identity()) }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
                Task {
                    do {
                        let loaded = try await DirectoryFile.read(try result.get())
                        _ = try Identity.validated(m.db.people + loaded)
                        contacts = loaded
                    } catch { self.error = error.localizedDescription }
                }
            }
            .fileExporter(
                isPresented: $exporting, document: DirectoryFile(people: m.db.people),
                contentType: .json, defaultFilename: "Rocket Contacts"
            ) { result in
                if case .failure(let failure) = result { error = failure.localizedDescription }
            }
            .alert(
                "Import \(contacts?.count ?? 0) contacts?",
                isPresented: Binding(
                    get: { contacts != nil }, set: { if !$0 { contacts = nil } }), presenting: contacts
            ) { loaded in
                Button("Import") {
                    do {
                        let people = try Identity.validated(m.db.people + loaded)
                        try m.updatePeople(people, teammates: m.db.teammates, notice: "Contacts imported")
                    } catch { self.error = error.localizedDescription }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("These contacts will be saved on this device. Only import a directory you trust.")
            }
            .alert(
                "Couldn’t update directory",
                isPresented: Binding(
                    get: { error != nil }, set: { if !$0 { error = nil } })
            ) {
                Button("OK") { error = nil }
            } message: {
                Text(error ?? "")
            }
            .safeAreaInset(edge: .bottom) {
                if let notice = m.toolbarNotice, notice.undo != nil { MailNotice(m: m, notice: notice) }
            }
        }
    }

    @ViewBuilder private func section(_ title: String, people: [Identity]) -> some View {
        if !people.isEmpty {
            Section(title) {
                ForEach(people) { person in row(person) }
            }
        }
    }

    private func row(_ person: Identity) -> some View {
        NavigationLink {
            PersonDetails(m: m, person: person, close: { dismiss() })
        } label: {
            HStack(spacing: 12) {
                ContactAvatar(
                    name: person.name, email: person.email, agent: person.kind == .agent,
                    group: person.kind == .group, size: 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text(person.name).font(.headline)
                    Text(verbatim: person.email).font(.subheadline).foregroundStyle(.secondary)
                }
            }.padding(.vertical, 4)
        }
        .accessibilityIdentifier("person-\(person.id.isEmpty ? person.email : person.id)")
    }
}

private struct DirectoryFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let people: [Identity]

    init(people: [Identity]) { self.people = people }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw Problem("Choose a JSON file.") }
        people = try Identity.validated(JSONDecoder().decode([Identity].self, from: data))
    }

    @concurrent static func read(_ url: URL) async throws -> [Identity] {
        let file = try MailFile.read(url, remaining: MailFile.limit)
        return try Identity.validated(JSONDecoder().decode([Identity].self, from: file.data))
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return FileWrapper(regularFileWithContents: try encoder.encode(people))
    }
}
