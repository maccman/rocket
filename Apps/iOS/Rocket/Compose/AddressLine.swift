import RocketCore
import SwiftUI

enum MessageField: Hashable {
    case address(ReplyField)
    case subject, body
}

struct AddressLine: View {
    let m: Model
    let field: ReplyField
    let from: String
    let history: RecipientHistory
    let excluded: String
    @Binding var value: String
    var focus: FocusState<MessageField?>.Binding
    @State private var typing = false
    @State private var picking = false
    @State private var query = ""

    private var active: Bool { focus.wrappedValue == .address(field) }
    private var entry: RecipientEntry { RecipientEntry(value, people: m.db.people, editingLast: typing) }
    private var samples: [PhotoContact] {
        guard m.db.preferences.showSample, m.db.mailboxes.isEmpty else { return [] }
        return Samples.members.map { PhotoContact(email: $0.email, name: $0.name) }
    }

    private func search(_ text: String) -> RecipientSearch {
        RecipientSearch(
            text, people: m.db.people, contacts: (m.photos.google[from]?.contacts ?? []) + samples,
            history: history, otherField: excluded)
    }

    private func name(_ email: String) -> String {
        m.savedName(for: email, account: from)
            ?? samples.first { $0.email == email }?.name ?? history.names[email] ?? email
    }

    var body: some View {
        let current = entry
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                Text(field.rawValue).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(current.addresses, id: \.self) { address in
                        Menu {
                            Text(verbatim: address)
                            Button("Copy address", systemImage: "doc.on.doc") { UIPasteboard.general.string = address }
                            Button("Remove", systemImage: "minus.circle", role: .destructive) {
                                var edited = current
                                edited.addresses.removeAll { $0 == address }
                                value = edited.text
                            }
                        } label: {
                            Text(verbatim: name(address)).font(.body.weight(.medium))
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .background(Color.accentColor.opacity(0.11), in: .capsule)
                                .frame(minHeight: 44)
                        }.accessibilityLabel("\(name(address)), \(address)")
                    }
                    TextField(
                        "",
                        text: Binding(
                            get: { current.input },
                            set: { input in
                                let updated = entry.replacingInput(with: input, people: m.db.people)
                                typing = !updated.input.isEmpty
                                value = updated.text
                            }), prompt: Text(current.addresses.isEmpty ? "Name or email" : "Add address")
                    )
                    .textContentType(.emailAddress).textInputAutocapitalization(.never)
                    .keyboardType(.emailAddress).autocorrectionDisabled().submitLabel(.next)
                    .focused(focus, equals: .address(field))
                    .accessibilityLabel(field.rawValue).accessibilityIdentifier("compose-\(field.rawValue)")
                    .onSubmit { finish() }
                    .frame(height: active || current.addresses.isEmpty || !current.input.isEmpty ? 44 : 0)
                    .clipped()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect).onTapGesture { focus.wrappedValue = .address(field) }
                Button {
                    query = current.input
                    picking = true
                } label: {
                    Image(systemName: "plus.circle").font(.title3).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Choose \(field.rawValue) recipient")
            }.frame(minHeight: 53)
            if active && !picking {
                let results = search(current.searchText)
                let choices = results.query.isEmpty ? results.recent(m.recentRecipients(from: from)) : results.matches
                ForEach(choices.prefix(4)) { match in
                    suggestion(match)
                }
            }
        }
        .onChange(of: active) { if !active { typing = false } }
        .sheet(isPresented: $picking) {
            NavigationStack {
                let results = search((current.addresses + [query]).joined(separator: ", "))
                List(results.matches) { match in suggestion(match) }
                    .overlay {
                        if results.matches.isEmpty {
                            ContentUnavailableView.search(text: query)
                        }
                    }
                    .navigationTitle("Add to \(field.rawValue)")
                    .navigationBarTitleDisplayMode(.inline)
                    .searchable(
                        text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Name or email"
                    )
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button(role: .cancel) { picking = false } }
                    }
            }
        }
    }

    private func suggestion(_ match: RecipientSearch.Match) -> some View {
        Button {
            var updated = entry
            updated.addresses.append(match.email)
            updated.input = ""
            typing = false
            value = updated.text
            picking = false
            focus.wrappedValue = .subject
        } label: {
            HStack {
                ContactAvatar(name: match.name, email: match.email)
                VStack(alignment: .leading) {
                    Text(verbatim: match.name).lineLimit(1)
                    if match.email != match.name {
                        Text(verbatim: match.email).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }.padding(.vertical, 5).frame(maxWidth: .infinity, minHeight: 50, alignment: .leading).contentShape(.rect)
        }.buttonStyle(.plain).accessibilityIdentifier("address-\(match.email)")
    }

    private func finish() {
        let search = search(entry.searchText)
        guard let completed = search.submitting(highlighted: nil) else { return }
        let updated = RecipientEntry(completed, people: m.db.people)
        guard updated.input.isEmpty else { return }
        value = updated.text
        typing = false
        focus.wrappedValue = .subject
    }
}
