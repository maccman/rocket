import RocketCore
import SwiftUI

/// Turning on automatic triage never retroactively shares the user's inbox.
struct ExistingMailTriage: View {
    let m: Model
    @State private var candidates: [DecisionInput]?
    @State private var review: [DecisionInput]?
    @State private var problem: String?

    private var running: Bool { m.decisions.existingMail?.running == true }
    private var coolingDown: Bool { m.decisions.retryAfter > m.clock }
    private var provider: String {
        let engine = m.db.preferences.triage
        return engine.decisionAPI?.displayName ?? engine.agent?.rawValue ?? "this Mac"
    }

    var body: some View {
        settingsRow.alert(
            "Triage existing Gmail?",
            isPresented: Binding(
                get: { review != nil }, set: { if !$0 { review = nil } }),
            presenting: review
        ) { inputs in
            if inputs.count > 25 {
                Button("Newest 25") { start(Array(inputs.prefix(25))) }
            }
            Button(inputs.count > 25 ? "Triage All \(inputs.count)" : "Triage \(inputs.count)") { start(inputs) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            if m.db.preferences.triage.runsOnMac {
                Text(
                    "\(m.db.preferences.triage.localModelName) will sort these conversations on this Mac, newest first. You can stop at any time. Your Gmail inbox stays unchanged."
                )
            } else {
                Text(
                    "Rocket will send subject and message excerpts to \(provider), newest first. This uses your plan or API quota. You can stop at any time. Your Gmail inbox stays unchanged."
                )
            }
        }
    }

    private var settingsRow: some View {
        HStack(spacing: 12) {
            if let pass = m.decisions.existingMail, pass.running {
                ProgressView(value: Double(pass.total - pass.remaining), total: Double(pass.total))
                    .progressViewStyle(.circular).controlSize(.small)
                VStack(alignment: .leading, spacing: 3) {
                    Text(pass.processing > 0 ? "Sorting existing mail" : "Existing mail queued")
                    Text("\(pass.processing) in progress · \(pass.waiting) waiting · \(pass.sorted) sorted")
                        .foregroundStyle(.secondary).monospacedDigit()
                    if pass.refused > 0 {
                        Text("\(pass.refused) skipped by the model").foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("Stop") { m.decisions.stopExistingMail() }
                    .help("Keep completed results and stop sorting existing mail")
            } else if m.db.activeMailboxes.isEmpty {
                Text("Resume Gmail sync to sort existing mail.").foregroundStyle(.secondary)
            } else if let inputs = candidates {
                let candidates = inputs.filter { !m.decisions.liveGmailIDs.contains($0.id) }
                let skipped = candidates.count { m.decisions.wasRefused($0) }
                let waiting = candidates.count - skipped
                VStack(alignment: .leading, spacing: 3) {
                    if candidates.isEmpty {
                        Text("No existing mail awaiting triage")
                    } else if waiting > 0 {
                        Text(
                            waiting == 1 ? "1 conversation awaiting triage" : "\(waiting) conversations awaiting triage"
                        )
                    }
                    if skipped > 0 {
                        Text(
                            skipped == 1
                                ? "Apple Intelligence skipped 1 conversation"
                                : "Apple Intelligence skipped \(skipped) conversations"
                        )
                    }
                    if !candidates.isEmpty {
                        Group {
                            if m.decisions.existingMail?.stopped == true {
                                Text("Triage stopped")
                            } else if coolingDown {
                                Text("Triage paused after an error")
                            } else if waiting > 0 {
                                Text("Existing mail triage is idle")
                            }
                        }.foregroundStyle(.secondary)
                    }
                    if let pass = m.decisions.existingMail, pass.sorted > 0 {
                        Text("Last run · \(pass.sorted) sorted · \(pass.hidden) hidden").foregroundStyle(.secondary)
                    }
                    if let problem { Text(problem).foregroundStyle(.orange) }
                }
                Spacer()
                if !candidates.isEmpty {
                    Button(waiting == 0 ? "Retry Skipped Mail…" : "Triage Existing Mail…") { review = candidates }
                        .disabled(coolingDown)
                }
            } else {
                ProgressView().controlSize(.small)
                Text("Checking existing Gmail…").foregroundStyle(.secondary)
            }
        }
        .task(id: running ? nil : m.dbGeneration) {
            candidates = nil
            guard !running, !m.db.activeMailboxes.isEmpty else { return }
            let inputs = await m.db.existingMail(contacts: [])
            guard !Task.isCancelled else { return }
            candidates = inputs
        }
    }

    private func start(_ inputs: [DecisionInput]) {
        problem = nil
        do {
            try m.triageExistingMail(inputs)
        } catch {
            problem = error.localizedDescription
        }
    }
}
