import RocketCore
import SwiftUI

extension Bucket {
    var destinationName: String {
        switch self {
        case .needs, .inbox: "Inbox"
        case .closed: "Archive"
        default: rawValue
        }
    }

    var destinationSymbol: String {
        switch self {
        case .needs, .inbox: "tray.fill"
        case .closed: "archivebox.fill"
        case .hidden: "eye.slash.fill"
        case .promotions: "tag.fill"
        case .active: "paperplane.fill"
        case .later: "clock.fill"
        }
    }
}

struct SortingRules: View {
    let m: Model
    @State private var adding = false

    var body: some View {
        List {
            ForEach(m.db.mailboxes) { mailbox in
                let rules = m.db.rules.reversed().filter { $0.mailAccount == mailbox.email }
                if !rules.isEmpty {
                    Section {
                        ForEach(rules) { rule in
                            LabeledContent {
                                Text(rule.bucket.destinationName)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: rule.subject)
                                    Text(rule.phrase.isEmpty ? "Sender" : "Subject or preview")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }.onDelete { indices in
                            let ids = Set(indices.map { rules[$0].id })
                            m.db.rules.removeAll { ids.contains($0.id) }
                        }
                    } header: {
                        Text(verbatim: mailbox.email)
                    } footer: {
                        Text("The most recent matching rule wins. Swipe left to delete a rule.")
                    }
                }
            }
            if m.db.mailboxes.isEmpty {
                Section {
                    NavigationLink {
                        ConnectGmail(m: m)
                    } label: {
                        Label("Connect Gmail", systemImage: "plus.circle")
                    }
                } footer: {
                    Text("Rules apply to incoming mail for the account you choose.")
                }
            } else {
                Button {
                    adding = true
                } label: {
                    Label("New rule", systemImage: "plus.circle.fill")
                }
            }
        }
        .navigationTitle("Sorting Rules").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $adding) {
            NewRule(m: m, account: m.db.mailboxes.first?.email ?? "")
        }
    }
}

struct NewRule: View {
    let m: Model
    @State var account: String
    @State var sender = ""
    @State private var phrase = ""
    @State private var matchSender = true
    @State private var bucket = Bucket.inbox
    @State private var issue: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Picker("Account", selection: $account) {
                    ForEach(m.db.mailboxes) { box in Text(verbatim: box.email).tag(box.email) }
                }
                Section {
                    Picker("Match", selection: $matchSender) {
                        Text("Sender").tag(true)
                        Text("Phrase").tag(false)
                    }.pickerStyle(.segmented)
                    if matchSender {
                        TextField("Sender address", text: $sender)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.emailAddress)
                    } else {
                        TextField("Subject or preview contains", text: $phrase)
                    }
                    if let issue { Text(issue).font(.callout).foregroundStyle(.red) }
                } header: {
                    Text("Match")
                } footer: {
                    Text(
                        matchSender
                            ? "Rocket matches the sender’s email address."
                            : "Rocket looks for this phrase in the subject or preview of new messages.")
                }
                Section {
                    ForEach([Bucket.inbox, .promotions, .closed, .hidden], id: \.self) { destination in
                        Button {
                            bucket = destination
                        } label: {
                            HStack {
                                PreferenceLabel(
                                    destination.destinationName, destination.destinationSymbol,
                                    destination == .promotions ? .orange : destination == .closed ? .gray : .blue)
                                Spacer()
                                if bucket == destination { Image(systemName: "checkmark").foregroundStyle(.tint) }
                            }
                        }
                        .foregroundStyle(.primary).accessibilityAddTraits(bucket == destination ? .isSelected : [])
                    }
                } header: {
                    Text("Move to")
                } footer: {
                    Text("Moving messages in Rocket leaves the Gmail inbox unchanged.")
                }
            }
            .navigationTitle("New Rule").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save rule", systemImage: "checkmark", action: save)
                        .disabled((matchSender ? sender : phrase).trimmed.isEmpty)
                }
            }
        }
    }

    private func save() {
        do {
            guard m.db.mailbox(for: account) != nil else { throw Problem("Choose a connected account.") }
            let rule = Rule(
                .gmail, sender: matchSender ? try Address.email(sender.trimmed) : "",
                phrase: matchSender ? "" : phrase.trimmed, bucket: bucket, mailAccount: account)
            try m.persistChanges { $0.rules.append(rule) }
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}
