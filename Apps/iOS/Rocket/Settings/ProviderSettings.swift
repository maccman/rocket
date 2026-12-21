import RocketCore
import SwiftUI

struct ProviderSettings: View {
    let m: Model
    let engine: TriageEngine
    private let access = TriageAccess()
    @State private var hasKey = false
    @State private var key = ""
    @State private var task: Task<Void, Never>?
    @State private var result: String?
    @State private var consent = false
    @State private var removing = false

    private var enabled: Bool { m.db.preferences.triage == engine && m.sortsNewGmail }

    var body: some View {
        Form {
            if let api = engine.decisionAPI {
                Section {
                    if hasKey {
                        Label("Key saved in Keychain", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                    SecureField(hasKey ? "Replacement API key" : "API key", text: $key)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .privacySensitive().disabled(task != nil)
                    if let task {
                        HStack {
                            ProgressView()
                            Text("Testing…")
                            Spacer()
                            Button("Cancel") { task.cancel() }
                        }
                    } else {
                        Button("Test and save") { check(api) }
                            .disabled(key.trimmed.isEmpty)
                    }
                    if let result { Text(result).font(.callout) }
                    if hasKey {
                        Button("Remove key", role: .destructive) { removing = true }.disabled(task != nil)
                    }
                } header: {
                    Text("API key")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(
                            "Rocket tests the key with a fictional message before saving it in Keychain. This step shares no inbox mail. Replacing a key turns off sorting with that provider."
                        )
                        if api == .gemini {
                            Text(
                                "Use a paid project for private mail. Google may review free-tier inputs to improve its products."
                            )
                        }
                    }
                }
                Section {
                    Toggle(
                        "Sort new Gmail",
                        isOn: Binding(
                            get: { enabled },
                            set: { if $0 { consent = true } else { m.disableSorting() } }
                        )
                    ).disabled(task != nil || (!enabled && (!hasKey || m.db.mailboxes.isEmpty)))
                } header: {
                    Text("Gmail")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if m.db.mailboxes.isEmpty { Text("Connect Gmail to enable sorting.") }
                        Text(
                            "When you turn this on, \(api.rawValue) receives the subject and an excerpt of each eligible new message. Attachments stay out."
                        )
                    }
                }
                Link(destination: api.setupPage) { Label("Get an API key", systemImage: "arrow.up.right.square") }
            }
        }
        .navigationTitle(engine.phoneName).navigationBarTitleDisplayMode(.inline)
        .onAppear { hasKey = engine.decisionAPI.map(access.contains) ?? false }
        .onDisappear {
            task?.cancel()
            key = ""
        }
        .sheet(isPresented: $consent) {
            consentSheet.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
        .confirmationDialog(
            "Remove the \(engine.phoneName) API key?", isPresented: $removing, titleVisibility: .visible
        ) {
            Button("Remove key", role: .destructive) {
                guard let api = engine.decisionAPI else { return }
                if m.db.preferences.triage == engine { m.chooseSorting(.local) }
                do {
                    try access.remove(api)
                    result = nil
                    hasKey = false
                } catch { result = error.localizedDescription }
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
                Text("Rocket excludes attachments and skips recognized passcodes. Your provider may charge for usage.")
                    .foregroundStyle(.secondary)
                Button {
                    m.enableSorting(engine, consent: engine.decisionAPI, access: access)
                    consent = false
                    if !enabled { result = "Save a valid API key and connect Gmail before enabling sorting." }
                } label: {
                    Text("Allow cloud sorting").font(.headline).frame(maxWidth: .infinity, minHeight: 40)
                }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                Button("Cancel", role: .cancel) { consent = false }.frame(minHeight: 44)
            }.padding(24)
        }
    }

    private func check(_ api: DecisionAPI) {
        let replacement = Credential(token: key.trimmed)
        guard !replacement.token.isEmpty, task == nil else { return }
        result = nil
        task = Task {
            defer { task = nil }
            do {
                _ = try await access.test(api, replacement: replacement, project: "")
                try Task.checkCancellation()
                if enabled { m.disableSorting() }
                try access.save(api, replacement)
                key = ""
                hasKey = true
                result = "Test passed. No inbox mail was shared."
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
