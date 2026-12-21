import RocketCore
import SwiftUI

/// The full reply editor keeps raw To and Cc text editable while previewing
/// resolved handles. Request updates keep their original addresses.
struct ReplyAddresses: View {
    typealias Field = ComposeView.Field
    let m: Model
    @Binding var draft: MailDraft
    let history: RecipientHistory
    let showCc: Bool
    @FocusState.Binding var focus: Field?

    var body: some View {
        Group {
            addressRow("To", text: $draft.to, field: .to)
            if showCc || !draft.cc.isEmpty { addressRow("Cc", text: $draft.cc, field: .cc) }
        }.disabled(draft.record.update != nil)
    }

    private func addressPreview(_ text: String, field: Field) -> String? {
        guard let addresses = try? Address.resolve(text, people: m.db.people) else { return nil }
        let thread = m.db.threadID(for: draft).flatMap(m.lookup)
        let labels = addresses.map { email in
            guard field == .to, let name = m.toName(for: email, account: draft.from, thread: thread) else {
                return email
            }
            return "\(name) <\(email)>"
        }
        guard labels != addresses || text.contains(/(?:^|[,;\s])@/) else { return nil }
        return labels.joined(separator: ", ")
    }

    private func addressRow(_ title: String, text: Binding<String>, field: Field) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).foregroundStyle(Color.dim).frame(width: 56, alignment: .leading)
                TextField(field == .to ? "Email address or @handle" : "Optional", text: text)
                    .textFieldStyle(.plain).focused($focus, equals: field)
                    .onSubmit { focus = .subject }
                Menu {
                    if m.db.people.isEmpty { Text("Add contacts in People") }
                    ForEach(m.db.people) { person in
                        Button("@\(person.handle) · \(person.email)") {
                            let current = text.wrappedValue.trimmed
                            text.wrappedValue =
                                current + (current.isEmpty || current.hasSuffix(",") ? "" : ", ") + person.email
                        }
                    }
                } label: {
                    Image(systemName: "person.crop.circle.badge.plus")
                }.fixedSize()
            }.frame(height: 38)
            if let emails = addressPreview(text.wrappedValue, field: field) {
                Text(verbatim: emails).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).padding(.leading, 64)
                    .padding(.bottom, 8).help(emails)
            }
            if focus == field, let last = text.wrappedValue.last, !last.isWhitespace, last != ",", last != ";" {
                let search = RecipientSearch(
                    text.wrappedValue, people: m.db.people, contacts: m.photos.google[draft.from]?.contacts ?? [],
                    history: history, otherField: field == .to ? draft.cc : draft.to)
                if search.query.count > 1 || search.query.hasPrefix("@") {
                    ForEach(search.matches.prefix(4)) { person in
                        Button {
                            text.wrappedValue = search.completing(person) + ", "
                        } label: {
                            HStack {
                                if let handle = person.handle, let kind = person.kind {
                                    Text(handle).fontWeight(.medium)
                                    Text(person.name).foregroundStyle(Color.dim)
                                    Text(kind.rawValue).font(.caption).foregroundStyle(Color.faint)
                                } else {
                                    ContactAvatar(name: person.name, email: person.email, size: 22)
                                    Text(person.name)
                                }
                                Spacer()
                                if person.name != person.email { Text(person.email).foregroundStyle(.secondary) }
                            }.lineLimit(1).truncationMode(.middle).padding(.horizontal, 9).frame(height: 29)
                        }.buttonStyle(Hover()).padding(.leading, 56)
                    }
                }
            }
            Divider()
        }
    }
}
