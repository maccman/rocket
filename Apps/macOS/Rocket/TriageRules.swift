import RocketCore
import SwiftUI

struct TriageRules: View {
    let m: Model
    @State private var rules = false

    var body: some View {
        Section {
            LabeledContent("Sorting rules") { Button("Manage Rules…") { rules = true } }
            PriorityLearningSettings(m: m)
        } footer: {
            Text("Mark a conversation as Priority or Not Priority to teach Rocket what matters to you.")
        }
        .sheet(isPresented: $rules) {
            SettingsSheet(title: "Sorting Rules") {
                Form {
                    Section {
                        if m.db.rules.isEmpty {
                            Text("Use the ••• menu in a conversation to create a rule for a sender or phrase.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(m.db.rules) { rule in
                            HStack {
                                Mark(source: rule.source)
                                VStack(alignment: .leading) {
                                    Text(rule.subject).lineLimit(2).help(rule.subject)
                                    if m.db.mailboxes.count > 1, let account = rule.mailAccount {
                                        Text(account).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Text(rule.bucket.label).foregroundStyle(.secondary)
                                Button("Remove") { m.db.rules.removeAll { $0.id == rule.id } }
                                    .accessibilityLabel("Remove rule for \(rule.subject)")
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct PriorityLearningSettings: View {
    let m: Model
    @State private var resetting = false

    var body: some View {
        LabeledContent("Priority learning") {
            if m.db.priorityCorrections?.isEmpty == false {
                Button("Reset Learning…", role: .destructive) { resetting = true }
                    .alert("Reset Priority learning for all accounts?", isPresented: $resetting) {
                        Button("Reset Learning", role: .destructive) {
                            m.db.priorityCorrections = nil
                            m.forgetUndo { $0.priorityID != nil }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text(
                            "This clears learned preferences and correction history. Individual messages keep the priority you chose."
                        )
                    }
            } else {
                Text("No corrections yet").foregroundStyle(.secondary)
            }
        }
    }
}
