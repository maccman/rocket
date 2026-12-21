import RocketCore
import SwiftUI

struct ReplyRecipients: View {
    // Keep the reviewed envelope pinned to this snapshot until InlineReply revalidates it.
    @State private var reply: InlineReply
    @State private var team: ReplyRecipientReview
    @State private var next: ConversationRecipients?
    @State private var editing: ReplyField?
    @State private var entry = ""
    @State private var issue: String?
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var type

    init(reply: InlineReply) {
        let review = ReplyRecipientReview(in: reply.conversation, for: reply.mode)
        _reply = State(initialValue: reply)
        _team = State(initialValue: review)
        _next = State(initialValue: reply.changed ? review.preview(in: reply.conversation).proposed : reply.recipients)
    }

    private var isTeam: Bool { reply.mode == .team }

    var body: some View {
        NavigationStack {
            Form {
                if reply.changed {
                    Text("The conversation changed. Check this updated list before you continue.")
                        .foregroundStyle(.secondary).listRowBackground(Color.clear)
                }
                if isTeam {
                    Section {
                        ForEach(reply.conversation.members) { person in
                            Toggle(
                                isOn: Binding(
                                    get: { team.selected.contains(person.email) },
                                    set: { chosen in
                                        team.include(person.email, chosen)
                                        next = team.preview(in: reply.conversation).proposed
                                    })
                            ) {
                                VStack(alignment: .leading) {
                                    Text(person.name)
                                    Text(verbatim: person.email).font(.footnote).foregroundStyle(.secondary)
                                }
                            }.tint(Color.teamGreen)
                        }
                    } footer: {
                        Label("Only these teammates will get the team email.", systemImage: "lock.fill")
                            .foregroundStyle(Color.teamGreen)
                    }
                } else if let next {
                    if case .customer = reply.mode {
                        Picker(
                            "Reply to",
                            selection: Binding(
                                get: { next.senderOnly },
                                set: { flag in
                                    self.next = reply.conversation.recipients(for: reply.mode, senderOnly: flag)
                                    editing = nil
                                    issue = nil
                                })
                        ) {
                            Text("Reply all").tag(false)
                            Text("Sender only").tag(true)
                        }.pickerStyle(.segmented).listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                            .disabled(!entry.trimmed.isEmpty)
                    }
                    Section {
                        ForEach(ReplyField.allCases, id: \.self) { field in
                            addresses(field, in: next)
                        }
                    } footer: {
                        if !next.bcc.isEmpty {
                            Label(
                                "Addresses on Bcc are hidden from other recipients. Team messages stay in a separate email.",
                                systemImage: "lock.fill"
                            ).foregroundStyle(.indigo)
                        } else if next.senderOnly {
                            Text("Only the sender will receive your reply.")
                        }
                    }
                } else {
                    Text("Rocket couldn’t verify these addresses. Check the latest message.")
                }
                if let issue { Text(issue).foregroundStyle(.red).font(.footnote) }
            }
            .navigationTitle(isTeam ? "Team recipients" : "Recipients")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(role: .cancel) { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    guard let next else { return }
                    do {
                        try reply.address(next)
                        dismiss()
                    } catch { issue = error.localizedDescription }
                } label: {
                    Text("Done").fontWeight(.semibold).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(next?.to.isEmpty != false || !entry.trimmed.isEmpty)
                .padding(.horizontal, 20).padding(.vertical, 8)
            }
        }
        .presentationDetents(type.isAccessibilitySize ? [.large] : [.fraction(0.63), .large])
        .presentationDragIndicator(.visible)
    }

    private func addresses(_ field: ReplyField, in recipients: ConversationRecipients) -> some View {
        let fields = recipients.fields
        let canEdit = !recipients.senderOnly
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(field.rawValue).foregroundStyle(.secondary).frame(minWidth: 34, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(fields[field], id: \.self) { email in
                    Menu {
                        ForEach(ReplyField.allCases.filter { $0 != field }, id: \.self) { destination in
                            Button("Move to \(destination.rawValue)") {
                                update(fields) { $0.move(email, to: destination) }
                            }
                        }
                        Button("Remove", role: .destructive) { update(fields) { $0.remove(email) } }
                    } label: {
                        Text(verbatim: email).foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                    }.buttonStyle(.plain).disabled(!canEdit || !entry.trimmed.isEmpty).accessibilityHint(
                        "Move or remove address")
                }
                if editing == field {
                    HStack {
                        TextField("Email address", text: $entry).focused($focused)
                            .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .submitLabel(.done).onSubmit { add(field, to: fields) }
                        Button("Add", systemImage: "checkmark.circle.fill") { add(field, to: fields) }
                            .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
                    }
                } else if !canEdit && fields[field].isEmpty {
                    Text("None").foregroundStyle(.tertiary)
                }
            }
            if canEdit && editing != field {
                Button {
                    editing = field
                    focused = true
                } label: {
                    if fields[field].isEmpty {
                        Text("Add address").frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    } else {
                        Image(systemName: "plus.circle").frame(width: 44, height: 44)
                    }
                }.disabled(!entry.trimmed.isEmpty).accessibilityLabel("Add \(field.rawValue) address")
            }
        }.buttonStyle(.borderless).listRowInsets(.vertical, 3)
    }

    private func add(_ field: ReplyField, to fields: ReplyFields) {
        update(fields, adding: true) { value in
            let addresses = try ReplyFields.resolve(entry, people: reply.model.db.people)
            try value.add(addresses, to: field)
        }
    }

    private func update(_ fields: ReplyFields, adding: Bool = false, change: (inout ReplyFields) throws -> Void) {
        do {
            var value = fields
            try change(&value)
            let checked = try reply.conversation.editedReply(value, for: reply.mode)
            issue = checked.fields == value ? nil : "Teammates hidden from the customer stay on Bcc."
            next = checked
            if adding {
                entry = ""
                editing = nil
            }
        } catch { issue = error.localizedDescription }
    }
}
