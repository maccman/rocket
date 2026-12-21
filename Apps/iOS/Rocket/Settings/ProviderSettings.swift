import AuthenticationServices
import RocketCore
import SwiftUI

extension Model {
    /// Testing a replacement can't change the active provider. After success the new
    /// credential needs its own consent, even when it replaces a grant for the same project.
    func saveProvider(
        _ api: DecisionAPI, credential: Credential, access: TriageAccess
    ) async throws -> InboxDecision {
        let decision = try await access.test(api, replacement: credential, project: credential.projectID ?? "")
        try Task.checkCancellation()
        try access.save(api, credential)
        if db.preferences.triage.decisionAPI == api { disableSorting() }
        if api == .geminiOAuth {
            db.preferences.geminiProject = credential.projectID
            save()
            await access.session.reset()
        }
        return decision
    }

    func removeProvider(_ api: DecisionAPI, access: TriageAccess) throws {
        try access.remove(api)
        if db.preferences.triage.decisionAPI == api { chooseSorting(.local) }
        if api == .geminiOAuth {
            db.preferences.geminiProject = nil
            save()
            Task { await access.session.reset() }
        }
    }
}

struct ProviderSettings: View {
    let m: Model
    @State private var engine: TriageEngine
    @Environment(\.webAuthenticationSession) private var browser
    @Environment(\.dismiss) private var dismiss
    private let access = TriageAccess.phone
    @State private var saved = false
    @State private var key = ""
    @State private var project = ""
    @State private var task: Task<Void, Never>?
    @State private var result: String?
    @State private var consent = false
    @State private var removing = false

    init(m: Model, engine: TriageEngine) {
        self.m = m
        _engine = State(initialValue: engine)
    }

    private var cloud: Bool { engine == .geminiOAuth }
    private var enabled: Bool { m.activeSorting == engine }
    private var validProject: Bool { GoogleAccess.validProject(project.trimmed) }
    private var editing: Bool {
        cloud ? project.trimmed != m.db.preferences.geminiProject : !key.isEmpty
    }

    var body: some View {
        Form {
            if let api = engine.decisionAPI {
                if cloud || api == .gemini {
                    Section {
                        Picker("Connect with", selection: $engine) {
                            Text("Google sign-in").tag(TriageEngine.geminiOAuth)
                            Text("API key").tag(TriageEngine.gemini)
                        }.pickerStyle(.segmented).disabled(task != nil)
                    } footer: {
                        Text(
                            "The Gemini Decisions API identifies requests, important updates and routine mail."
                        )
                    }
                }
                connection(api)
                Section {
                    if enabled {
                        Label("Selected for new mail", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.tint)
                        Button("Switch to local rules") {
                            m.chooseSorting(.local)
                            dismiss()
                        }.disabled(task != nil)
                    } else {
                        Button("Use for new mail") { consent = true }
                            .disabled(task != nil || !saved || editing || m.db.mailboxes.isEmpty)
                    }
                } footer: {
                    if m.db.mailboxes.isEmpty {
                        Text("Connect Gmail before choosing a cloud service.")
                    } else if !enabled {
                        Text("You’ll review what to share before switching from \(m.activeSorting.phoneName).")
                    } else {
                        Text(
                            "\(api.rawValue) receives the subject and an excerpt of eligible new mail. Attachments stay on this device."
                        )
                    }
                }
                Link(destination: api.setupPage) {
                    Label(cloud ? "Google Cloud setup" : "Get an API key", systemImage: "arrow.up.right.square")
                }
            }
        }
        .navigationTitle(engine.phoneName).navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: engine, initial: true) { load() }
        .onDisappear {
            task?.cancel()
            key = ""
        }
        .sheet(
            isPresented: $consent,
            onDismiss: {
                if enabled { dismiss() }
            }
        ) {
            consentSheet.presentationDetents([.height(520), .large]).presentationDragIndicator(.visible)
        }
        .confirmationDialog(
            cloud ? "Disconnect Gemini from Google Cloud?" : "Remove the \(engine.phoneName) API key?",
            isPresented: $removing, titleVisibility: .visible
        ) {
            Button(cloud ? "Disconnect" : "Remove key", role: .destructive) {
                guard let api = engine.decisionAPI else { return }
                do {
                    try m.removeProvider(api, access: access)
                    load()
                } catch { result = error.localizedDescription }
            }
        } message: {
            Text(
                "This removes the saved connection from this device and stops sorting with it. Your Gmail accounts stay connected."
            )
        }
    }

    private func connection(_ api: DecisionAPI) -> some View {
        Section {
            if saved {
                Label(
                    cloud ? "Connected to \(m.db.preferences.geminiProject ?? "")" : "Key saved in Keychain",
                    systemImage: "checkmark.circle.fill"
                ).foregroundStyle(.green)
            }
            if cloud {
                TextField("Cloud project ID", text: $project)
                    .keyboardType(.asciiCapable).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .disabled(task != nil)
                if !project.isEmpty && !validProject {
                    Text("Use a 6–30 character project ID that starts with a letter, such as rocket-mail.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if !GoogleSignIn.isConfigured {
                    Text("Google sign-in needs a build with an iOS client ID. You can use an API key instead.")
                        .foregroundStyle(.secondary)
                }
            } else {
                SecureField(saved ? "Replacement API key" : "API key", text: $key)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .privacySensitive().disabled(task != nil)
            }
            if let task {
                HStack {
                    ProgressView()
                    Text("Connecting…")
                    Spacer()
                    Button("Cancel") { task.cancel() }
                }
            } else {
                Button(cloud ? "Sign in and test" : "Test and save") { check(api) }
                    .disabled(cloud ? !validProject || !GoogleSignIn.isConfigured : key.trimmed.isEmpty)
            }
            if let result { Text(result).font(.callout) }
            if saved {
                Button(cloud ? "Disconnect" : "Remove key", role: .destructive) { removing = true }
                    .disabled(task != nil)
            }
        } header: {
            Text(cloud ? "Google Cloud project" : "API key")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if cloud {
                    if let name = GoogleClients.bundled.primary?.name {
                        Text("Use your \(name) account for Google Cloud.")
                    }
                    Text(
                        "This sign-in is separate from Gmail. Google grants broad Cloud access. Rocket uses it only for Gemini Decisions."
                    )
                    Text(
                        "Google bills this project for the fictional test message and any mail you choose to sort. Rocket saves the connection in Keychain after the test."
                    )
                } else {
                    Text(
                        "Rocket tests the key with a fictional message before saving it in Keychain. Provider charges may apply."
                    )
                    if api == .gemini {
                        Text(
                            "Use a paid project for private mail. Google may review free-tier inputs to improve its products."
                        )
                    }
                }
                if saved { Text("Replacing this connection turns off sorting with it.") }
            }
        }
    }

    private var consentSheet: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: "hand.raised.fill").font(.largeTitle).foregroundStyle(.tint)
                Text("Share mail with \(engine.phoneName)?").font(.title2.bold()).multilineTextAlignment(.center)
                Text(
                    "\(engine.phoneName) will receive the subject and an excerpt of eligible new mail from all syncing Gmail accounts, including accounts you add later."
                )
                if cloud, let project = m.db.preferences.geminiProject {
                    Text("Google will bill the project \(project).").fontWeight(.medium)
                }
                Text("Rocket excludes attachments and skips recognized passcodes.")
                    .foregroundStyle(.secondary)
                if !cloud { Text("Your provider may charge for usage.").fontWeight(.medium) }
                Button {
                    m.enableSorting(engine, consent: engine.decisionAPI, access: access)
                    consent = false
                    if !enabled { result = "Save a valid connection and connect Gmail before enabling sorting." }
                } label: {
                    Text("Use \(engine.phoneName)").font(.headline).frame(maxWidth: .infinity, minHeight: 40)
                }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                Button("Cancel", role: .cancel) { consent = false }.frame(minHeight: 44)
            }.padding(24)
        }
    }

    private func load() {
        result = nil
        key = ""
        project =
            m.db.preferences.geminiProject ?? Bundle.main.object(forInfoDictionaryKey: "GeminiProjectID") as? String
            ?? ""
        saved =
            engine.decisionAPI.map(access.contains) == true
            && (!cloud || m.db.preferences.geminiProject != nil && validProject)
    }

    private func check(_ api: DecisionAPI) {
        guard task == nil else { return }
        result = nil
        task = Task {
            defer { task = nil }
            do {
                var replacement: Credential
                if api == .geminiOAuth {
                    guard let attempt = GoogleSignIn(purpose: .gemini), validProject else { return }
                    let response = try await browser.authenticate(
                        using: attempt.authorization, callback: .customScheme(attempt.scheme),
                        additionalHeaderFields: [:])
                    replacement = try await attempt.exchange(response, using: m.access.transport)
                    replacement.projectID = project.trimmed
                } else {
                    guard !key.trimmed.isEmpty else { return }
                    replacement = Credential(token: key.trimmed)
                }
                try Task.checkCancellation()
                let decision = try await m.saveProvider(api, credential: replacement, access: access)
                guard !Task.isCancelled else { return }
                load()
                result = "Test passed. Sample classified as \(decision.category.rawValue). No inbox mail was shared."
            } catch ASWebAuthenticationSessionError.canceledLogin {
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled {
                    result = (error as? DecisionError)?.message(for: api) ?? error.localizedDescription
                }
            }
        }
    }
}

struct ExistingMailSettings: View {
    let m: Model
    @State private var candidates: [DecisionInput]?
    @State private var selection: [DecisionInput]?
    @State private var issue: String?
    private var engine: TriageEngine { m.db.preferences.triage }
    private var review: String {
        if let api = engine.decisionAPI {
            return
                "\(api.rawValue) will receive a subject and excerpt for each selected conversation. Provider charges may apply."
        }
        return
            "Apple Intelligence can sort these messages on this device. Earlier choices and sender rules still apply."
    }

    var body: some View {
        Form {
            if let progress = m.decisions.existingMail {
                Section(progress.running ? "Sorting" : (progress.stopped ? "Stopped" : "Last run")) {
                    if progress.running {
                        ProgressView(value: Double(progress.total - progress.remaining), total: Double(progress.total))
                        LabeledContent("Remaining", value: String(progress.remaining))
                        Button("Stop sorting") { m.decisions.stopExistingMail() }
                    }
                    LabeledContent("Sorted", value: String(progress.sorted))
                    LabeledContent("Hidden", value: String(progress.hidden))
                    LabeledContent(
                        "Skipped", value: String(max(0, progress.total - progress.remaining - progress.sorted)))
                }
            }
            if m.decisions.existingMail?.running != true {
                if let candidates {
                    SettingsIntro(
                        title: "\(candidates.count) eligible conversations", symbol: "tray.2", color: .orange,
                        detail: candidates.isEmpty
                            ? "Your earlier mail is up to date or protected by your choices." : review)
                    if !candidates.isEmpty {
                        Section {
                            if candidates.count > 25 {
                                Button("Newest 25") { selection = Array(candidates.prefix(25)) }
                            }
                            Button("All \(candidates.count) conversations") { selection = candidates }
                        } header: {
                            Text("Choose a batch")
                        } footer: {
                            Text("You can stop at any time. Completed changes stay in Rocket.")
                        }
                    }
                } else {
                    ProgressView("Reviewing local messages…")
                }
            }
            if let issue = issue ?? m.decisions.issue {
                Text(issue).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Sort Existing Mail").navigationBarTitleDisplayMode(.inline)
        .task(id: m.decisions.existingMail?.running == true) {
            guard m.decisions.existingMail?.running != true else { return }
            let items = await m.db.existingMail(contacts: Set(m.photos.contacts.map(\.email)))
            if !Task.isCancelled { candidates = items }
        }
        .confirmationDialog(
            "Sort \(selection?.count ?? 0) conversations with \(engine.phoneName)?",
            isPresented: Binding(get: { selection != nil }, set: { if !$0 { selection = nil } }),
            titleVisibility: .visible, presenting: selection
        ) { batch in
            Button("Sort conversations") {
                issue = nil
                do { try m.triageExistingMail(batch) } catch { issue = error.localizedDescription }
            }
        } message: { _ in
            Text(review)
        }
    }
}
