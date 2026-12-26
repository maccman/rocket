import RocketCore
import RocketMetal
import SwiftUI

extension DecisionAPI {
    var displayName: String {
        switch self {
        case .openAI: "OpenAI Decisions"
        case .jev: "Jev by TypeSafe AI"
        case .gemini: "Gemini Decision 2"
        case .geminiOAuth: "Gemini Decision 2 on Google Cloud"
        }
    }

    fileprivate var testNotice: String {
        switch self {
        case .openAI: "Testing sends one example to GPT-6 Luna. OpenAI bills API usage separately from ChatGPT."
        case .jev: "Testing sends one fictional message to Jev. TypeSafe AI charges for API usage."
        case .gemini:
            "Testing sends one fictional message to Google. API charges may apply. Use a paid project for private messages. Google may review free-tier inputs to improve its products."
        case .geminiOAuth:
            "Sign-in requests broad Google Cloud access. Rocket uses it only for Gemini decisions. Testing sends one fictional message. Google bills the selected Cloud project."
        }
    }
}

extension TriageEngine {
    var cloudRecipient: String? {
        decisionAPI?.displayName ?? agent.map { $0 == .claude ? "Claude" : "OpenAI" }
    }
}

struct TriageSettings: View {
    @State private var setup: TriageSetup
    @State private var removing = false
    @State private var removingModel = false

    init(m: Model) {
        _setup = State(initialValue: TriageSetup(model: m))
    }

    private var m: Model { setup.model }
    private var engine: TriageEngine { setup.engine }
    private var enabled: Set<Source> { setup.enabled }
    private var device: DeviceModel { m.deviceModel }
    private var ready: Bool {
        switch engine {
        case .local: false
        case .appleIntelligence: AppleTriage.unavailableReason == nil
        case .onDevice: device.installed && !device.busy && DeviceClassifier.supported
        case .api, .jev, .gemini, .geminiOAuth: setup.saved
        case .codex, .claude: installed
        }
    }

    private var status: String {
        if enabled.isEmpty { return engine.agent == nil ? "Local sorting" : "CLI detected" }
        if m.decisions.issue != nil { return "Using local sorting" }
        if m.decisions.count > 0 {
            let active = m.decisions.processingCount
            return "\(active) in progress · \(m.decisions.count - active) waiting"
        }
        return "Ready"
    }

    private var installed: Bool {
        guard let agent = engine.agent else { return false }
        return Agent.executable(agent, path: setup.cliPath) != nil
    }

    var body: some View {
        Form {
            Section {
                Picker(
                    "Sort with",
                    selection: Binding(get: { engine == .gemini ? .geminiOAuth : engine }, set: { setup.select($0) })
                ) {
                    Text("Local Rules Only").tag(TriageEngine.local)
                    Text("Gemini Decision 2").tag(TriageEngine.geminiOAuth)
                    Text("Apple Intelligence").tag(TriageEngine.appleIntelligence)
                    Text("On-device AI · d3").tag(TriageEngine.onDevice)
                    Text("OpenAI Decisions · API Key").tag(TriageEngine.api)
                    Text("Jev · API Key").tag(TriageEngine.jev)
                    Divider()
                    Text("Codex CLI · ChatGPT").tag(TriageEngine.codex)
                    Text("Claude Code").tag(TriageEngine.claude)
                }.disabled(setup.testing)
                if let agent = engine.agent {
                    HStack(spacing: 10) {
                        Mark(source: agent, size: 20)
                        Text(installed ? status : "CLI not found").foregroundStyle(.secondary)
                        Spacer()
                        if m.decisions.count > 0 { ProgressView().controlSize(.small) }
                        if installed {
                            Button("Test") { setup.check(save: false) }.disabled(setup.testing)
                        } else {
                            Button("Set Up in Agents…") { m.settingsSection = .agents }
                        }
                    }
                } else if engine == .appleIntelligence {
                    HStack(spacing: 10) {
                        Label("Apple Intelligence", systemImage: "apple.intelligence")
                        Spacer()
                        if let reason = AppleTriage.unavailableReason {
                            Text(reason).foregroundStyle(.secondary)
                        } else {
                            if m.decisions.count > 0 { ProgressView().controlSize(.small) }
                            Text(enabled.isEmpty ? "Ready on this Mac" : status).foregroundStyle(.secondary)
                            Button("Test") { setup.check(save: false) }.disabled(setup.testing)
                        }
                    }
                } else if engine == .onDevice {
                    deviceControls
                } else if let api = engine.decisionAPI {
                    if api == .geminiOAuth || api == .gemini {
                        Picker("Connect with", selection: Binding(get: { engine }, set: { setup.select($0) })) {
                            Text("Google sign-in").tag(TriageEngine.geminiOAuth)
                            Text("API key").tag(TriageEngine.gemini)
                        }.pickerStyle(.segmented).disabled(setup.testing)
                    }
                    LabeledContent("Status", value: status)
                    if api == .geminiOAuth { googleAccount } else { apiKey(api) }
                }
                if setup.testing {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(!setup.signingIn ? "Testing with a sample message…" : "Waiting for Google sign-in…")
                        if setup.signingIn {
                            Spacer()
                            Button("Cancel") { setup.cancelTest() }
                        }
                    }
                } else if let problem = setup.failure ?? (engine == .onDevice ? device.issue : nil) ?? m.decisions.issue
                {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).textSelection(.enabled)
                } else if let testResult = setup.testResult {
                    Label(testResult, systemImage: "checkmark.circle").foregroundStyle(.secondary)
                }
            } footer: {
                if let agent = engine.agent {
                    let command = agent == .codex ? "codex login" : "claude auth login"
                    Text(
                        "Sign in from Terminal with \(command). Test sends a fictional message using your plan. Usage limits and any extra usage charges apply."
                    )
                    .textSelection(.enabled)
                } else if engine == .appleIntelligence {
                    Text(
                        "Sorting runs on this Mac without an API key. Test uses a fictional message. If Apple Intelligence can’t classify a message, Rocket keeps the local result."
                    )
                } else if engine == .onDevice {
                    Text(
                        "Classification runs on this Mac. The one-time model download connects to Hugging Face. If the model is unavailable, Rocket uses local rules only."
                    )
                } else if let api = engine.decisionAPI {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(api.testNotice)
                        HStack {
                            if api == .geminiOAuth {
                                Link("Google Cloud Setup", destination: api.setupPage)
                            } else if !setup.saved || setup.replacing {
                                Link("Get an API Key", destination: api.setupPage)
                            }
                            if api == .gemini {
                                Link(
                                    "Gemini API Terms",
                                    destination: URL(string: "https://aistudio.google.com/docs/terms")!)
                            }
                        }
                    }
                } else {
                    Text(
                        "Rocket uses your rules and message details on this Mac."
                    )
                }
                if engine != .local && engine != .onDevice && !m.db.mailboxes.isEmpty {
                    Text(
                        "Find pitches and offers in Go → Promotions. Other filtered mail stays in Go → Hidden. Sorting leaves Gmail’s Inbox and read status unchanged."
                    )
                }
            }
            if engine != .local && (ready || !enabled.isEmpty || m.db.preferences.needsGmailConsent) {
                TriageSources(setup: setup, ready: ready)
            }
            if !m.db.mailboxes.isEmpty {
                Section {
                    ForEach(m.db.mailboxes) { box in
                        Toggle(
                            isOn: Binding(
                                get: { m.db.sharesPriority(box.id) },
                                set: { m.setPrioritySharing($0, for: box.id) })
                        ) {
                            Text(verbatim: box.email).lineLimit(1).truncationMode(.middle)
                            if let issue = m.sharingIssues[box.id] {
                                Text("Priority sharing pending. " + issue.message).foregroundStyle(.orange)
                            } else if m.db.hasReviewsToShare(box.id) {
                                Text("Waiting for Gmail sync")
                            }
                        }.disabled(!m.writable)
                    }
                } header: {
                    Text("Share automatic Priority with iPhone and iPad")
                } footer: {
                    Text(
                        "Rocket shares Priority results for mail from the last seven days using hidden Gmail labels. Anyone with mailbox access can see them. Turning this off leaves existing labels in Gmail."
                    )
                }
            }
            if m.decisions.skippedCount > 0 {
                Section {
                    Button("Retry skipped classifications (\(m.decisions.skippedCount))") {
                        let current = m.decisions.takeSkipped().filter { m.db.isCurrent($0) }
                        m.classify(Set(current.map(\.id)))
                    }
                } footer: {
                    Text("Only unchanged messages with the same provider and permission will be retried.")
                    if !engine.runsOnMac { Text("This uses your plan or API quota.") }
                }
            }
            TriageRules(m: m)
        }
        .onAppear { setup.load() }
        .onDisappear { setup.close() }
        .alert("Remove d3 from this Mac?", isPresented: $removingModel) {
            Button("Remove Model", role: .destructive) {
                m.decisions.reset()
                m.db.preferences.triageSources = nil
                m.save()
                setup.clearFeedback()
                device.remove()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "This frees 3.7 GB and turns off on-device sorting for every source. Existing results stay in your inbox."
            )
        }
        .alert(
            engine == .geminiOAuth ? "Disconnect Gemini?" : "Remove the \(engine.decisionAPI?.rawValue ?? "") API key?",
            isPresented: $removing
        ) {
            Button("Remove", role: .destructive) { setup.remove() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Rocket will remove this credential from Keychain and switch all sources to local sorting.")
        }
    }

    @ViewBuilder private var deviceControls: some View {
        if !DeviceClassifier.supported {
            Label("On-device triage requires an Apple silicon Mac with Metal.", systemImage: "cpu")
        } else if let progress = device.progress {
            HStack {
                VStack(alignment: .leading) {
                    Text(progress == 1 ? "Verifying d3…" : "Downloading d3 · \(progress, format: .percent)")
                    ProgressView(value: progress)
                }
                Button("Cancel") { device.cancel() }
            }
        } else {
            HStack(spacing: 10) {
                Image(systemName: "cpu").foregroundStyle(.secondary)
                VStack(alignment: .leading) {
                    Text("d3 mini · 4B")
                    Text(device.installed ? (enabled.isEmpty ? "Installed on this Mac" : status) : "3.7 GB download")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if m.decisions.count > 0 { ProgressView().controlSize(.small) }
                if device.installed {
                    Button("Test") { setup.check(save: false) }
                } else {
                    Button("Download Model") {
                        setup.clearFeedback()
                        device.install()
                    }
                }
                if device.hasFile {
                    Button("Remove…", role: .destructive) { removingModel = true }
                }
            }.disabled(setup.testing || device.busy)
        }
    }

    @ViewBuilder private var googleAccount: some View {
        if setup.saved && !setup.replacing {
            HStack {
                Label(m.db.preferences.geminiProject ?? "", systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Test") { setup.check(save: false) }
                Button("Change…") { setup.replacing = true }
                Button("Disconnect…", role: .destructive) { removing = true }
            }.disabled(setup.testing)
        } else {
            TextField("Cloud project ID", text: $setup.project, prompt: Text("my-cloud-project"))
                .disabled(setup.testing)
            if !setup.project.trimmed.isEmpty && !GoogleAccess.validProject(setup.project.trimmed) {
                Text("Enter a 6–30 character project ID with lowercase letters, numbers or hyphens.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if setup.desktop == nil {
                Text("Import a Google OAuth desktop client to sign in with this build.").foregroundStyle(.secondary)
            }
            HStack {
                Button(setup.desktop == nil ? "Import Desktop Client…" : "Change Client…") {
                    setup.importClient(DesktopClient.choose)
                }
                Spacer()
                if setup.replacing {
                    Button("Cancel") { setup.cancelReplacement() }
                }
                Button("Sign In with Google") { setup.check(save: true) }
                    .disabled(!setup.canSignIn)
            }.disabled(setup.testing)
            if setup.replacing && !enabled.isEmpty {
                Text("After signing in, choose which sources to enable for the new account.").foregroundStyle(
                    .secondary)
            }
        }
    }

    @ViewBuilder private func apiKey(_ api: DecisionAPI) -> some View {
        if !setup.saved || setup.replacing {
            if setup.replacing && !enabled.isEmpty {
                Text("After saving a new key, choose the sources to enable for that project.")
                    .foregroundStyle(.secondary)
            }
            HStack {
                let label = api == .jev ? "TypeSafe API key" : "\(api.rawValue) API key"
                SecureField(label, text: $setup.key, prompt: Text(label))
                    .labelsHidden().textFieldStyle(.roundedBorder).onSubmit { setup.check(save: true) }
                if setup.replacing {
                    Button("Cancel") { setup.cancelReplacement() }
                }
                Button("Test and Save") { setup.check(save: true) }
                    .disabled(setup.key.trimmed.isEmpty)
            }.disabled(setup.testing)
        } else {
            HStack {
                Label("Saved in Keychain", systemImage: "key").foregroundStyle(.secondary)
                Spacer()
                Button("Test") { setup.check(save: false) }
                Button("Replace…") { setup.replacing = true }
                Button("Remove…", role: .destructive) { removing = true }
            }.disabled(setup.testing)
        }
    }
}
