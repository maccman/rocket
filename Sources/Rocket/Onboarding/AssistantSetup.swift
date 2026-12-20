import RocketCore
import SwiftUI

/// Consent belongs to the mailbox and executable the user reviewed, even if sync or Settings
/// changes the available accounts while the CLI is checking its login.
struct SuggestionGrant: Equatable {
    let account: Connection
    let email: String
    let agent: MessageHook.Harness
    let executable: String
    let access: MCPAccess?
}

extension Model {
    var showsAgentNotifications: Bool {
        get { db.preferences.showAgentNotifications != false }
        set { db.preferences.showAgentNotifications = newValue }
    }

    func suggestionGrant(for agent: MessageHook.Harness, account: Connection) -> SuggestionGrant? {
        guard messageHooks.installer != nil, agent.source != nil,
            let executable = agent.executable(in: db.preferences),
            let box = db.activeMailboxes.first(where: { $0.id == account }),
            db.preferences.messageHooks?[account.key] == nil
        else { return nil }
        return SuggestionGrant(
            account: account, email: box.email, agent: agent, executable: executable,
            access: db.preferences.mcpAccess?[account.key])
    }

    func setupAssistant(_ agent: MessageHook.Harness, grant: SuggestionGrant?, reports: Bool) async throws {
        guard let source = agent.source, setupStep == .assistant else { throw CancellationError() }
        guard let installer = messageHooks.installer else {
            throw Problem("Open the packaged Rocket app to install its command-line tool and inbox skill.")
        }
        let path = db.preferences.paths[agent.pathKey] ?? ""
        let executable = try await CLITriage(agent: source, path: path).checkLogin()
        try Task.checkCancellation()
        guard setupStep == .assistant else { throw CancellationError() }
        let reviewed = grant.flatMap { suggestionGrant(for: agent, account: $0.account) }
        guard agent.executable(in: db.preferences) == executable, grant == reviewed,
            installer.config.command == messageHooks.installer?.config.command
        else { throw Problem("Your mailbox or assistant changed. Review your choices and try again.") }

        let folder: SkillFolder = agent == .codex ? .agents : .claude
        guard let path = folder.relativePath else { throw Problem("Choose a skill folder in Settings → Agents.") }
        let home = installer.process.home
        let library = SkillLibrary(
            source: SkillLibrary.bundledSkills, destination: home.appendingPathComponent(path),
            support: store.url.deletingLastPathComponent())
        let command = ReportCommand(home: home, command: URL(fileURLWithPath: installer.config.command))
        let copy = library.inspect(.inbox)
        guard !copy.overwrites, copy.status != .blocked else {
            throw Problem("Check the rocket-inbox skill in Settings → Agents → Manage Skills before installing.")
        }
        if command.status != .installed || copy.status != .current {
            try command.installInbox(copy, from: library)
        }
        try persistChanges { inbox in
            inbox.preferences.agent = source
            inbox.preferences.showAgentNotifications = reports
            if let grant {
                let key = grant.account.key
                var access = inbox.preferences.mcpAccess ?? [:]
                access[key] = .update
                inbox.preferences.mcpAccess = access
                var hooks = inbox.preferences.messageHooks ?? [:]
                hooks[key] = MessageHook(agent: agent)
                inbox.preferences.messageHooks = hooks
            }
            inbox.preferences.onboarding = inbox.preferences.onboarding?.moving(to: .inbox)
        }
    }
}

struct AssistantSetup: View {
    let m: Model
    @State private var agent = MessageHook.Harness.codex
    @State private var reports = true
    @State private var grant: SuggestionGrant?
    @State private var reviewing = false
    @State private var tools = false
    @State private var checking: Task<Void, Never>?
    @State private var issue: String?
    @State private var detected: Set<MessageHook.Harness> = []

    private var installed: Bool { detected.contains(agent) }
    private var existing: Bool { m.db.preferences.messageHooks?.isEmpty == false }
    private var company: String { agent == .codex ? "OpenAI" : "Anthropic" }
    private var options: [SuggestionGrant] {
        m.db.activeMailboxes.compactMap { m.suggestionGrant(for: agent, account: $0.id) }
    }
    private var suggestionDetail: String {
        if let grant { return "\(grant.email) · Read and update" }
        if m.db.activeMailboxes.isEmpty { return "Resume sync on the Gmail step to enable suggestions." }
        if !installed { return "Install \(agent.rawValue) to enable automatic suggestions." }
        if m.messageHooks.installer == nil { return "Open the packaged Rocket app to enable suggestions." }
        return "You can also ask for a draft when you need one."
    }

    var body: some View {
        SetupPane(
            title: "Choose a writing assistant",
            subtitle: "Get draft replies right in the thread. Only you can send them.",
            back: { m.showSetup(.priority) }
        ) {
            VStack(spacing: 11) {
                option(.codex, source: .codex, account: "ChatGPT")
                option(.claude, source: .claude, account: "Anthropic")
            }
            VStack(spacing: 0) {
                if existing {
                    SetupLabel("New mail suggestions", "Manage existing automatic runs in Settings → Agents.").padding(
                        14)
                } else {
                    Toggle(
                        isOn: Binding(
                            get: { grant != nil },
                            set: { enabled in
                                if enabled { reviewing = true } else { grant = nil }
                            })
                    ) {
                        SetupLabel("Suggest replies to new mail", suggestionDetail)
                    }.padding(12).disabled(options.isEmpty && grant == nil)
                }
                Divider()
                Toggle(isOn: $reports) {
                    SetupLabel("Show agent notifications", "See completed tasks and questions in your inbox.")
                }.padding(12)
            }.toggleStyle(.switch).setupCard()
            if !installed, let source = agent.source, let url = URL(string: source.setup) {
                Link("Install \(agent.rawValue) and sign in ↗", destination: url)
            }
            SetupHint(
                "checkmark.shield",
                grant == nil
                    ? "\(agent.rawValue) may share mail with \(company) when you ask for a draft. Automatic access requires separate approval."
                    : "Automatic runs may share messages with \(company) and use your plan or incur charges.")
            Button("Installs the Rocket command and rocket-inbox skill", systemImage: "info.circle") { tools = true }
                .buttonStyle(.plain).foregroundStyle(.secondary)
        } actions: {
            Button("Skip for now") { m.skipSetupStep() }.buttonStyle(SetupLink())
            if installed {
                Button(checking != nil ? "Checking…" : "Set up \(agent.rawValue)") { submit() }
                    .buttonStyle(SetupPrimary()).keyboardShortcut(.defaultAction)
            } else {
                Button("Check again") {
                    detectTools()
                    if !installed {
                        issue =
                            "Rocket couldn’t find \(agent.rawValue). Install its CLI or choose the path in Settings → Agents."
                    }
                }.buttonStyle(SetupPrimary()).keyboardShortcut(.defaultAction)
            }
        }
        .disabled(checking != nil)
        .onAppear {
            detectTools()
            reports = m.showsAgentNotifications
            let initial =
                m.db.preferences.onboarding?.firstRun == true && m.db.preferences.showAgentNotifications == nil
            if m.db.preferences.agent == .claude
                && (!initial || !detected.contains(.codex))
            {
                agent = .claude
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            detectTools()
        }
        .onDisappear { checking?.cancel() }
        .sheet(isPresented: $reviewing) {
            SuggestionReview(agent: agent, company: company, options: options) { grant = $0 }
        }
        .alert("Set up \(agent.rawValue)", isPresented: $tools) {
            Button("Done") {}
        } message: {
            Text(
                "Rocket links its command-line tool at ~/.local/bin/rocket and installs the rocket-inbox skill in \(agent == .codex ? "~/.agents/skills" : "~/.claude/skills"). You can manage tools, mailbox permissions and advanced MCP options in Settings → Agents."
            )
        }
        .alert(
            "Couldn’t set up \(agent.rawValue)",
            isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })
        ) {
            Button("Back", role: .cancel) {}
        } message: {
            Text(issue ?? "")
        }
    }

    private func option(_ choice: MessageHook.Harness, source: Source, account: String) -> some View {
        SetupOption(
            title: choice.rawValue, detail: "Uses your \(account) account.",
            tag: detected.contains(choice) ? "Detected" : "Not found", selected: agent == choice,
            select: {
                if agent != choice { grant = nil }
                agent = choice
            }
        ) {
            Mark(source: source, size: 26).frame(width: 36, height: 36)
        }
    }

    private func detectTools() {
        detected = Set([MessageHook.Harness.codex, .claude].filter { $0.executable(in: m.db.preferences) != nil })
        if let grant, m.suggestionGrant(for: agent, account: grant.account) != grant { self.grant = nil }
    }

    private func submit() {
        guard checking == nil else { return }
        checking = Task {
            defer { checking = nil }
            do {
                try await m.setupAssistant(agent, grant: grant, reports: reports)
            } catch is CancellationError {
            } catch {
                detectTools()
                issue = error.localizedDescription
            }
        }
    }
}

private struct SuggestionReview: View {
    let agent: MessageHook.Harness
    let company: String
    let options: [SuggestionGrant]
    let allow: (SuggestionGrant) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: SuggestionGrant?

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text("Allow automatic suggestions?").font(.title2.bold())
            Text(
                "\(agent.rawValue) will run when new mail arrives while Rocket is open. Choose which mailbox it can use."
            )
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(options, id: \.account) { grant in
                        SetupOption(
                            title: grant.email, detail: "Read and update", selected: selected == grant,
                            select: { selected = grant }
                        ) {
                            Mark(source: .gmail, size: 24)
                        }
                    }
                }
            }.frame(height: min(194, CGFloat(options.count * 75)))
            SetupHint(
                "laptopcomputer",
                "Any process running as you on this Mac can use this access to read or update this mailbox, contacts and team membership."
            )
            SetupHint(
                "cloud",
                "Each run may share up to 10 conversations with \(company) and incur charges. Previous mail won’t trigger a run."
            )
            SetupHint("paperplane", "You review every draft. Only you can send email.")
            HStack {
                Spacer()
                Button("Keep off") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Allow suggestions") {
                    if let selected, options.contains(selected) { allow(selected) }
                    dismiss()
                }.buttonStyle(SetupPrimary()).disabled(!options.contains { $0 == selected })
            }
        }.padding(24).frame(width: 480)
            .onAppear { selected = options.count == 1 ? options.first : nil }
    }
}
