import RocketCore
import SwiftUI

extension TriageEngine {
    var phoneName: String {
        if self == .gemini || self == .geminiOAuth { return "Gemini Decision 2" }
        if self == .appleIntelligence { return "Apple Intelligence" }
        return decisionAPI?.rawValue ?? "Local rules"
    }
}

extension TriageAccess {
    static var phone: TriageAccess {
        #if DEBUG
            let env = ProcessInfo.processInfo.environment
            if LocalPaths.testID != nil {
                // Exercise provider selection without opening Keychain or sending anything.
                var fixture = TriageAccess()
                fixture.contains = { _ in env["ROCKET_TEST_PROVIDER"] == "1" }
                fixture.read = { _ in throw DecisionError.offline }
                fixture.save = { _, _ in throw DecisionError.offline }
                fixture.remove = { _ in throw DecisionError.offline }
                fixture.verify = { _, _ in throw DecisionError.offline }
                return fixture
            }
        #endif
        return TriageAccess()
    }
}

extension Model {
    var sortsNewGmail: Bool {
        db.preferences.triage != .local && db.preferences.triageSources?.contains(.gmail) == true
    }

    /// A saved connection is not a selection until sorting is authorized.
    var activeSorting: TriageEngine {
        let engine = db.preferences.triage
        guard sortsNewGmail, engine == .appleIntelligence || engine.decisionAPI != nil else { return .local }
        return engine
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

    func enableSorting(_ engine: TriageEngine, consent: DecisionAPI? = nil, access: TriageAccess = .phone) {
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
    @Environment(\.scenePhase) private var scenePhase
    @State private var unavailable = AppleTriage.unavailableReason
    @State private var configuring: TriageEngine?
    private var engine: TriageEngine { m.activeSorting }

    var body: some View {
        Form {
            Section {
                choice(.local, "On device", "checklist", [.teal, .mint])
                choice(
                    .appleIntelligence,
                    unavailable ?? (m.db.mailboxes.isEmpty ? "Connect Gmail to use this" : "On device"),
                    "apple.intelligence", [.orange, .pink, .purple, .blue]
                )
                .disabled(unavailable != nil || m.db.mailboxes.isEmpty)
                choice(
                    m.db.preferences.triage == .gemini ? .gemini : .geminiOAuth,
                    "Cloud · Google sign-in or API key", "sparkle", [.blue, .indigo, .purple])
                choice(.api, "Cloud · API key", nil, [Color(white: 0.25), .black])
                choice(.jev, "Cloud · API key", "bolt.fill", [.orange, .red])
            } header: {
                Text("Sort new mail with")
            } footer: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(
                        "Rocket uses your Mac’s Priority decisions automatically. For messages that arrive here first, your rules apply before the method you choose above."
                    )
                    if let api = engine.decisionAPI {
                        Text("\(api.rawValue) receives the subject and an excerpt of eligible new mail.")
                    } else {
                        Text("Cloud services only receive mail after you give permission.")
                    }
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
        .navigationDestination(item: $configuring) { option in
            ProviderSettings(m: m, engine: option)
        }
        .onChange(of: scenePhase) { if scenePhase == .active { unavailable = AppleTriage.unavailableReason } }
        .onDisappear { testing?.cancel() }
        .onChange(of: engine) {
            testing?.cancel()
            testResult = nil
        }
    }

    private func choice(_ option: TriageEngine, _ detail: String, _ symbol: String?, _ colors: [Color]) -> some View {
        let selected = engine == option
        return Button {
            if option == .local {
                m.chooseSorting(.local)
            } else if option == .appleIntelligence {
                m.enableSorting(.appleIntelligence)
            } else if option == .geminiOAuth, !selected,
                TriageAccess.phone.contains(.gemini), !TriageAccess.phone.contains(.geminiOAuth)
            {
                configuring = .gemini
            } else {
                configuring = option
            }
        } label: {
            HStack(spacing: 12) {
                Group {
                    if let symbol {
                        Image(systemName: symbol).font(.system(size: 18, weight: .semibold))
                    } else {
                        Image("OpenAIMark").resizable().scaledToFit().frame(width: 23, height: 23)
                    }
                }
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(
                    LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: .rect(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.phoneName).foregroundStyle(.primary)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(selected ? Color.accentColor : Color(uiColor: .tertiaryLabel))
            }
            .padding(.vertical, 4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(option.phoneName)
        .accessibilityLabel(option.phoneName)
        .accessibilityValue(detail)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(option.decisionAPI == nil ? "" : "Opens connection and sharing settings")
    }

    private func test() {
        testResult = nil
        testing = Task {
            defer { testing = nil }
            do {
                let result: InboxDecision
                if let api = engine.decisionAPI {
                    result = try await TriageAccess.phone.test(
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
