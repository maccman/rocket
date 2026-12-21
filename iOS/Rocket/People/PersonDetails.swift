import PhotosUI
import RocketCore
import SwiftUI

struct PersonDetails: View {
    let m: Model
    let person: Identity
    let close: () -> Void
    @State private var editing = false
    @State private var removing = false
    @State private var issue: String?
    @State private var photo: PhotosPickerItem?
    @State private var ids: [String]?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            VStack(spacing: 10) {
                ContactAvatar(
                    name: person.name, email: person.email, agent: person.kind == .agent,
                    group: person.kind == .group, size: 92)
                Text(person.name).font(.title2.bold())
                Text(verbatim: person.email).textSelection(.enabled)
                if !person.handle.isEmpty {
                    Text(verbatim: "@\(person.handle) · \(person.kind.rawValue)").foregroundStyle(.secondary)
                }
                if person.isOnTeam(m.db.teammates) {
                    Label("On my team", systemImage: "lock.fill").foregroundStyle(Color.teamGreen)
                }
                Button("New message", systemImage: "square.and.pencil") {
                    close()
                    m.compose(address: person.email)
                }.buttonStyle(.borderedProminent).accessibilityIdentifier("message-contact")
            }
            .frame(maxWidth: .infinity).listRowBackground(Color.clear)
            Section {
                PhotosPicker(selection: $photo, matching: .images) {
                    Label("Choose photo", systemImage: "photo")
                }
                if m.photos.hasCustom(person.email) {
                    Button("Remove custom photo", role: .destructive) {
                        do { try m.photos.customize(person.email, with: nil) } catch {
                            issue = error.localizedDescription
                        }
                    }
                }
            } footer: {
                Text("Custom photos stay on this device.")
            }
            if let ids, !ids.isEmpty {
                Section("Recent conversations") {
                    ForEach(ids, id: \.self) { id in
                        if let item = m.visibleItem(id) {
                            Button {
                                close()
                                m.open(id)
                            } label: {
                                InboxRow(m: m, item: item, hit: nil, preview: false)
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
            if !person.handle.isEmpty {
                Button("Remove contact", role: .destructive) { removing = true }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(person.handle.isEmpty ? "Add to Rocket" : "Edit") { editing = true }
            }
        }
        .sheet(isPresented: $editing) {
            PersonEditor(m: m, person: person, original: person.handle.isEmpty ? nil : person, saved: { dismiss() })
        }
        .task(id: photo) {
            guard let photo else { return }
            do {
                let files = try await AttachmentSource.image(photo).load(remaining: 12_000_000, store: m.attachments)
                try Task.checkCancellation()
                guard let image = files.first else { throw Problem("Choose a different photo.") }
                try m.photos.customize(person.email, with: image.data)
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
        .task(id: m.dbGeneration) {
            let result = await m.db.recentConversations(with: person.email, index: m.conversations)
            if !Task.isCancelled { ids = result }
        }
        .alert("Remove \(person.name)?", isPresented: $removing) {
            Button("Remove", role: .destructive) {
                do {
                    guard m.db.people.contains(person) else { throw Problem("Open the updated contact and try again.") }
                    let change = m.db.removingContact(person)
                    try m.updatePeople(change.people, teammates: change.teammates, notice: "Contact removed")
                    dismiss()
                } catch { issue = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your email history and Google Contacts will stay unchanged.")
        }
        .alert(
            "Couldn’t change contact",
            isPresented: Binding(
                get: { issue != nil }, set: { if !$0 { issue = nil } })
        ) {
            Button("OK") {}
        } message: {
            Text(issue ?? "")
        }
    }
}

struct PersonEditor: View {
    let m: Model
    @State var person: Identity
    var original: Identity?
    var saved: (() -> Void)?
    @State private var team: Bool?
    @State private var issue: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $person.name).textContentType(.name)
                    TextField("Email address", text: $person.email)
                        .keyboardType(.emailAddress).textContentType(.emailAddress)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("@handle", text: $person.handle).textInputAutocapitalization(.never)
                        .autocorrectionDisabled().keyboardType(.asciiCapable)
                    Picker("Type", selection: $person.kind) {
                        ForEach(Identity.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                } footer: {
                    Text("Type @ and the handle in To, Cc or Bcc to address a message.")
                }
                if person.kind != .group {
                    Section {
                        Toggle(
                            "On my team",
                            isOn: Binding(
                                get: { team ?? (m.db.teammates?.contains(person.email.trimmed.lowercased()) == true) },
                                set: { team = $0 }))
                    } footer: {
                        Text(
                            "Team members can receive private team emails. Check the exact address before adding someone."
                        )
                    }
                }
                if let issue { Text(issue).foregroundStyle(.red) }
            }
            .onChange(of: person.email) { team = nil }
            .navigationTitle(original == nil ? "New contact" : "Edit contact")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(
                        person.name.trimmed.isEmpty || person.email.isEmpty
                            || person.handle.isEmpty)
                }
            }
        }
    }

    private func save() {
        do {
            if let original, !m.db.people.contains(original) {
                throw Problem("Open the updated contact and try again.")
            }
            let change = try m.db.savingContact(person, replacing: original, onTeam: person.kind == .group ? nil : team)
            try m.updatePeople(change.people, teammates: change.teammates, notice: "Contact saved")
            dismiss()
            saved?()
        } catch { issue = error.localizedDescription }
    }
}
