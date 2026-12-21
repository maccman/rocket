import RocketCore
import SwiftUI

extension TriageEngine {
    var phoneName: String {
        if self == .gemini || self == .geminiOAuth { return "Gemini Decision 2" }
        if self == .appleIntelligence { return "Apple Intelligence" }
        return decisionAPI?.rawValue ?? "Local rules"
    }
}

extension Model {
    var sortsNewGmail: Bool {
        db.preferences.triage != .local && db.preferences.triageSources?.contains(.gmail) == true
    }

    /// Switching engines always invalidates work and permission for the old provider.
    func chooseSorting(_ engine: TriageEngine) {
        guard engine == .local || engine == .appleIntelligence || engine.decisionAPI != nil,
            engine != db.preferences.triage
        else { return }
        decisions.reset()
        db.preferences.selectTriage(engine)
        save()
    }

    func disableSorting() {
        decisions.reset()
        db.preferences.triageSources = []
        save()
    }

    func enableSorting(_ engine: TriageEngine, consent: DecisionAPI? = nil, access: TriageAccess = TriageAccess()) {
        guard !db.mailboxes.isEmpty else { return }
        if let api = engine.decisionAPI {
            guard consent == api, access.contains(api) else { return }
            if api == .geminiOAuth {
                guard GoogleAccess.validProject(db.preferences.geminiProject ?? "") else { return }
            }
        } else {
            guard engine == .appleIntelligence, AppleTriage.unavailableReason == nil else { return }
        }
        chooseSorting(engine)
        db.preferences.triageSources = [.gmail]
        save()
    }
}

struct TriageSettings: View {
    @Bindable var m: Model
    @State private var testing: Task<Void, Never>?
    @State private var testResult: String?
    private var engine: TriageEngine { m.db.preferences.triage }

    var body: some View {
        Form {
            Section {
                localOption(.local, "list.bullet", .teal)
                localOption(.appleIntelligence, "sparkles", .purple)
                    .disabled(AppleTriage.unavailableReason != nil && engine != .appleIntelligence)
                if engine == .appleIntelligence {
                    Toggle(
                        "Sort new Gmail",
                        isOn: Binding(
                            get: { m.sortsNewGmail },
                            set: { enabled in
                                if enabled { m.enableSorting(.appleIntelligence) } else { m.disableSorting() }
                            }
                        )
                    ).disabled(!m.sortsNewGmail && (m.db.mailboxes.isEmpty || AppleTriage.unavailableReason != nil))
                }
            } header: {
                Text("On this device")
            } footer: {
                if let reason = AppleTriage.unavailableReason {
                    Text(reason)
                } else if engine == .appleIntelligence && m.db.mailboxes.isEmpty {
                    Text("Connect Gmail to sort new mail with Apple Intelligence.")
                } else {
                    Text(
                        "Your rules always take precedence. Apple Intelligence can sort incoming mail while Rocket is open."
                    )
                }
            }
            Section {
                provider(engine == .gemini ? .gemini : .geminiOAuth, detail: "Google sign-in or API key")
                provider(.api)
                provider(.jev)
            } header: {
                Text("Cloud providers")
            } footer: {
                if let api = engine.decisionAPI, m.sortsNewGmail {
                    Text("\(api.rawValue) receives a subject and excerpt from each eligible new Gmail message.")
                } else {
                    Text(
                        "Connect a provider to help identify important mail. Sharing excerpts is off until you allow it. Charges may apply."
                    )
                }
            }
            Section {
                NavigationLink {
                    SortingRules(m: m)
                } label: {
                    LabeledContent {
                        Text(m.db.rules.count, format: .number)
                    } label: {
                        PreferenceLabel("Sorting rules", "list.bullet", .blue)
                    }
                }
                NavigationLink {
                    LearningSettings(m: m)
                } label: {
                    LabeledContent {
                        Text((m.db.priorityCorrections ?? []).count, format: .number)
                    } label: {
                        PreferenceLabel("Priority learning", "star.fill", .orange)
                    }
                }
            } header: {
                Text("Priority")
            } footer: {
                Text(
                    "Use Mark as Priority or Remove from Priority in a conversation to teach Rocket which mail needs your attention."
                )
            }
            Section {
                NavigationLink("Sort existing mail") { ExistingMailSettings(m: m) }
                    .disabled(!m.db.canTriageExistingMail)
                if let progress = m.decisions.existingMail, progress.running {
                    ProgressView(value: Double(progress.total - progress.remaining), total: Double(progress.total)) {
                        Text("\(progress.remaining) remaining")
                    }
                }
            } header: {
                Text("Existing mail")
            } footer: {
                Text(
                    m.db.canTriageExistingMail
                        ? "Review older conversations in a separate pass. Rocket keeps the original messages in Gmail."
                        : "Enable sorting for a connected account to review earlier mail.")
            }
            if engine != .local {
                Section {
                    if let testing {
                        HStack {
                            ProgressView()
                            Text("Testing…")
                            Spacer()
                            Button("Cancel") { testing.cancel() }
                        }
                    } else {
                        Button("Test with a sample message") { test() }
                    }
                    if let testResult { Text(testResult).font(.callout) }
                    if let issue = m.decisions.issue { Text(issue).font(.callout).foregroundStyle(.secondary) }
                    if m.decisions.skippedCount > 0 {
                        Button("Retry skipped messages (\(m.decisions.skippedCount))") {
                            let current = m.decisions.takeSkipped().filter { m.db.isCurrent($0) }
                            m.classify(Set(current.map(\.id)))
                        }
                    }
                } footer: {
                    Text("Testing uses a fictional message. A cloud provider may charge for tests and retries.")
                }
            }
        }
        .navigationTitle("Triage").navigationBarTitleDisplayMode(.inline)
        .onDisappear { testing?.cancel() }
        .onChange(of: engine) { testResult = nil }
    }

    private func localOption(_ option: TriageEngine, _ icon: String, _ color: Color) -> some View {
        let selected = engine == option || (option == .local && engine.decisionAPI != nil && !m.sortsNewGmail)
        return Button {
            m.chooseSorting(option)
        } label: {
            HStack {
                PreferenceLabel(option.phoneName, icon, color)
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }
        }.foregroundStyle(.primary).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func provider(_ option: TriageEngine, detail: String? = nil) -> some View {
        NavigationLink {
            ProviderSettings(m: m, engine: option)
        } label: {
            LabeledContent {
                if engine == option {
                    Text(m.sortsNewGmail ? "On" : "Off")
                }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(option.phoneName)
                    if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
                }
            }
        }.accessibilityIdentifier(option.phoneName)
    }

    private func test() {
        testResult = nil
        testing = Task {
            defer { testing = nil }
            do {
                let result: InboxDecision
                if let api = engine.decisionAPI {
                    result = try await TriageAccess().test(
                        api, replacement: nil, project: m.db.preferences.geminiProject ?? "")
                } else {
                    result = try await AppleTriage.test()
                }
                try Task.checkCancellation()
                testResult = "Test complete. The sample was classified as \(result.category.rawValue)."
            } catch {
                guard !Task.isCancelled else { return }
                if let api = engine.decisionAPI, let error = error as? DecisionError {
                    testResult = error.message(for: api)
                } else {
                    testResult = error.localizedDescription
                }
            }
        }
    }
}

private struct LearningSettings: View {
    let m: Model
    @State private var confirm = false

    var body: some View {
        let history = m.db.priorityCorrections ?? []
        let included = history.filter(\.priority).count
        Form {
            SettingsIntro(
                title: history.count == 1 ? "1 choice" : "\(history.count) choices", symbol: "star.fill",
                color: .orange,
                detail: "Rocket uses your recent corrections to rank similar conversations on this device.")
            Section("Your feedback") {
                LabeledContent {
                    Text(included, format: .number)
                } label: {
                    PreferenceLabel("Marked as Priority", "arrow.up", .green)
                }
                LabeledContent {
                    Text(history.count - included, format: .number)
                } label: {
                    PreferenceLabel("Removed from Priority", "arrow.down", .gray)
                }
            }
            Section {
                Button("Reset learning", role: .destructive) { confirm = true }.disabled(history.isEmpty)
            } footer: {
                Text(
                    "Resetting clears learned preferences. Pinned conversations, individual priority choices and sorting rules stay in place."
                )
            }
        }
        .navigationTitle("Priority Learning").navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Reset priority learning?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Reset learning", role: .destructive) {
                m.forgetUndo { $0.priorityID != nil }
                m.db.priorityCorrections = nil
                m.save()
            }
        }
    }
}
