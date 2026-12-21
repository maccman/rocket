import AppKit
import RocketCore
import SwiftUI

struct AgentSettings: View {
    @Bindable var m: Model
    private enum Panel: String, Identifiable {
        case skills = "Manage Skills"
        case advanced = "Advanced"
        var id: Self { self }
    }
    @State private var panel: Panel?

    var body: some View {
        Form {
            Section {
                InboxSetup(showingPanel: panel != nil)
                Toggle("Show agent notifications in the inbox", isOn: $m.showsAgentNotifications)
                HStack {
                    Button("Manage Skills…") { panel = .skills }
                    Spacer()
                    Button("Advanced…") { panel = .advanced }
                }
            } header: {
                Text("Inbox agents")
            } footer: {
                Text("To use MCP in ChatGPT Desktop, add Rocket under Advanced → Local MCP server.")
            }
            MailboxSettings(m: m)

            Section("Writing preferences") {
                Picker("Default assistant", selection: $m.db.preferences.agent) {
                    ForEach(Source.agents) { src in Text(src.rawValue).tag(src) }
                }
                .help("Used for writing tools. Choose an agent for new mail in Mailbox access.")
                TextField(
                    "Writing instructions", text: $m.db.preferences.voice,
                    prompt: Text("Keep replies brief and skip the sign-off"), axis: .vertical
                )
                .labelsHidden().lineLimit(2...5).textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.leading).padding(.vertical, 3)
                .help("These instructions apply to writing tools and automatic reply suggestions.")
                Toggle(isOn: $m.db.preferences.learnVoice) {
                    Text("Match my writing style")
                    Text("Share up to three recent replies to the same person with your provider.")
                }
            }

            Section("Clean Up") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Cleanup prompt").fontWeight(.medium)
                        Spacer()
                        Button("Restore Default") { m.db.preferences.cleanupPrompt = nil }
                            .buttonStyle(.link).controlSize(.small)
                            .disabled(m.db.preferences.cleanupPrompt == nil)
                    }
                    TextField(
                        "Cleanup prompt",
                        text: Binding(
                            get: { m.db.preferences.cleanupPrompt ?? DraftCleanup.defaultPrompt },
                            set: { m.db.preferences.cleanupPrompt = $0 == DraftCleanup.defaultPrompt ? nil : $0 }
                        ),
                        prompt: Text("Uses the default prompt when empty"), axis: .vertical
                    )
                    .labelsHidden().lineLimit(3...8).textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.leading)
                    Text(
                        "Clean Up uses Codex CLI on this Mac. Codex may send your draft text and this prompt to the cloud."
                    )
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.padding(.vertical, 3)
            }
        }
        .sheet(item: $panel) { panel in
            SettingsSheet(title: panel.rawValue) {
                switch panel {
                case .skills: SkillsView(m: m)
                case .advanced: advanced
                }
            }
        }
    }

    private var advanced: some View {
        Form {
            MCPSettings(m: m)
            ReportDiagnostics(m: m)
            Section {
                ForEach(MessageHook.Harness.allCases, id: \.self) { agent in
                    AgentExecutable(
                        agent: agent,
                        path: Binding(
                            get: { m.db.preferences.paths[agent.pathKey] ?? "" },
                            set: {
                                if let source = agent.source, m.db.preferences.triage.agent == source {
                                    m.decisions.reset()
                                }
                                m.db.preferences.setHookPath($0, for: agent)
                            }
                        ))
                }
            } header: {
                Text("Command-line tools")
            } footer: {
                Text(
                    "Install and sign in from Terminal. Changing a path turns off triage and new message runs that use that tool."
                )
            }
        }
    }
}

private struct AgentExecutable: View {
    let agent: MessageHook.Harness
    @Binding var path: String
    @State private var expanded = false

    var body: some View {
        let detected = agent.executable(path: path)
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    TextField("Executable path", text: $path, prompt: Text(agent.executable() ?? "Absolute path"))
                        .textFieldStyle(.roundedBorder).labelsHidden().font(.system(.callout, design: .monospaced))
                    Button("Choose…") { choose() }
                }
                HStack {
                    Link(
                        "Setup Guide",
                        destination: URL(
                            string: agent.source?.setup ?? "https://antigravity.google/docs/cli/getting-started/")!)
                    Spacer()
                    if !path.isEmpty {
                        Button("Use Automatic Detection") { path = "" }
                    }
                }
            }.padding(.vertical, 5)
        } label: {
            HStack(spacing: 10) {
                if let source = agent.source {
                    Mark(source: source, size: 18)
                } else {
                    Image(systemName: "terminal").frame(width: 18)
                }
                Text(agent.rawValue)
                Spacer()
                if detected != nil {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text("Detected").foregroundStyle(.secondary)
                } else {
                    Text(path.isEmpty ? "Not found" : "Check path").foregroundStyle(.secondary)
                }
            }.help(detected ?? "Check installation or specify an executable path")
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the \(agent.rawValue) executable."
        if panel.runModal() == .OK, let url = panel.url { path = url.path }
    }
}

private struct MailboxSettings: View {
    let m: Model
    @State private var failure: String?
    var body: some View {
        Section {
            ForEach(m.db.mailboxes) { box in
                AgentMailbox(m: m, box: box)
            }
            if m.db.preferences.showSample {
                AgentMailbox(m: m, box: nil)
            }
            if !m.db.mcpEnabled {
                HStack {
                    Text("Allow read-only access to fictional email.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Try with Samples") {
                        failure = nil
                        do { try m.enableMCPSamples() } catch { failure = error.localizedDescription }
                    }.disabled(!m.writable)
                }
                if let failure { Text(failure).foregroundStyle(.red) }
            } else if m.db.mcpAccounts.keys.allSatisfy({ $0 == Inbox.sampleAccount }) {
                Text("Try asking your agent in a new chat. \(Model.samplePrompt)")
                    .foregroundStyle(.secondary).textSelection(.enabled)
            }
            if m.db.mailboxes.isEmpty {
                Button("Connect Gmail…") { m.settingsSection = .connections }
            }
        } header: {
            Text("Mailbox access")
        } footer: {
            Text(
                "People and team membership use the highest access level among active mailboxes, excluding samples. While the inbox is open, any app running as you can use this access and share mail and contacts with its provider. Only you can send."
            )
        }
    }
}

private struct AgentMailbox: View {
    let m: Model
    let box: Mailbox?
    @State private var editing = false
    @State private var choosingServers = false

    private var name: String { box?.email ?? "Sample inbox" }
    private var account: String { box?.id.key ?? Inbox.sampleAccount }
    private var access: MCPAccess { m.db.preferences.mcpAccess?[account] ?? .off }
    private var hook: MessageHook? { m.db.preferences.messageHooks?[account] }
    private var paused: Bool { box.map { m.db.paused($0.id) } ?? false }
    private var avatar: some View {
        ContactAvatar(
            name: m.photos.google[name]?.profile?.name ?? name, email: box?.email, agent: box == nil, size: 30)
    }

    var body: some View {
        Button {
            editing = true
        } label: {
            HStack(spacing: 12) {
                avatar
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    if !paused, let hook {
                        if m.messageHooks.serverFailures[account] != nil {
                            Label("New mail review failed", systemImage: "exclamationmark.triangle")
                                .font(.callout).foregroundStyle(.orange)
                        } else {
                            Text("\(hook.agent.rawValue) on new mail").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer()
                Text(paused ? "Sync paused" : access.rawValue)
                    .foregroundStyle(.secondary).fixedSize()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 4).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Manage access for \(name)")
        .sheet(isPresented: $editing) { editor }
    }

    private var accessDetails: String {
        if box == nil { return "Sample access only applies to fictional mail." }
        if access == .update {
            return
                "Apps can tag and archive mail locally, add notes, suggest replies, edit People and change team membership. Only you can send."
        }
        return "Read access includes mail, People and team membership. Only you can send."
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                avatar
                Text(verbatim: name).font(.title3.weight(.semibold)).lineLimit(2).textSelection(.enabled)
            }
            Divider()
            if paused {
                HStack {
                    Text("Sync paused")
                    Spacer()
                    Button("Open Connections…") {
                        editing = false
                        m.settingsSection = .connections
                    }
                }
                Text("Resume sync to allow access.").font(.callout).foregroundStyle(.secondary)
            }
            if !paused || access != .off {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(paused ? "Saved mailbox access" : "Mailbox access")
                        Spacer()
                        MailboxAccess(m: m, label: "Mailbox access", account: account, available: !paused)
                            .labelsHidden().fixedSize()
                    }
                    Text(accessDetails).font(.callout).foregroundStyle(.secondary)
                }
            }
            if box != nil && (!paused || hook != nil) {
                Divider()
                newMail
            }
            HStack {
                Spacer()
                Button("Done") { editing = false }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 440).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var newMail: some View {
        let enabled = m.db.mcpAccounts[account] == .update && m.writable && m.messageHooks.installer != nil
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("On new mail")
                Spacer()
                if enabled || hook != nil {
                    Picker(
                        "On new mail",
                        selection: Binding(
                            get: { m.db.preferences.messageHooks?[account]?.agent },
                            set: { agent in
                                guard agent != hook?.agent else { return }
                                var hooks = m.db.preferences.messageHooks ?? [:]
                                hooks[account] = agent.map {
                                    MessageHook(agent: $0, instructions: hooks[account]?.instructions ?? "")
                                }
                                m.db.preferences.messageHooks = hooks.isEmpty ? nil : hooks
                                m.messageHooks.resetStatus(for: account)
                                m.save()
                            }
                        )
                    ) {
                        Text("Off").tag(nil as MessageHook.Harness?)
                        ForEach(MessageHook.Harness.allCases, id: \.self) { agent in
                            let installed = agent.executable(in: m.db.preferences) != nil
                            Text(installed ? agent.rawValue : "\(agent.rawValue) · Not found")
                                .tag(Optional(agent)).disabled(!enabled || !installed)
                        }
                    }.labelsHidden().fixedSize()
                }
            }
            Group {
                if access != .update {
                    Text("Choose **Read and update** to run an agent when mail arrives.")
                } else if m.messageHooks.installer == nil {
                    Text("Open the packaged Rocket app to run agents.")
                } else if !m.writable {
                    Text("Agents are unavailable while saving is paused.")
                } else {
                    Text("Each run may share up to 10 conversations with your provider and incur charges.")
                }
            }.font(.callout).foregroundStyle(.secondary)
        }
        if let hook {
            VStack(alignment: .leading, spacing: 6) {
                Text("Instructions for \(hook.agent.rawValue)")
                TextField(
                    "Instructions",
                    text: Binding(
                        get: { m.db.preferences.messageHooks?[account]?.instructions ?? "" },
                        set: { m.db.preferences.messageHooks?[account]?.instructions = $0 }
                    ), prompt: Text("Suggest replies to billing questions and skip receipts"), axis: .vertical
                )
                .labelsHidden().lineLimit(3...6).textFieldStyle(.roundedBorder).multilineTextAlignment(.leading)
                HStack {
                    Text("Additional MCP servers")
                    Spacer()
                    if let servers = hook.servers, !servers.isEmpty {
                        Text(servers.keys.sorted().joined(separator: ", ")).lineLimit(1)
                            .truncationMode(.tail).foregroundStyle(.secondary)
                    }
                    Button("Choose…") { choosingServers = true }
                        .accessibilityLabel("Choose MCP servers").disabled(!enabled)
                }.padding(.top, 6)
                    .sheet(isPresented: $choosingServers) {
                        HookServerPicker(
                            hook: hook, mailbox: name, installer: m.messageHooks.installer,
                            executable: hook.agent.executable(in: m.db.preferences)
                        ) { selection in
                            guard m.db.preferences.messageHooks?[account] == hook else { return }
                            m.db.preferences.messageHooks?[account]?.servers = selection.isEmpty ? nil : selection
                            if selection != (hook.servers ?? [:]) { m.messageHooks.resetStatus(for: account) }
                            m.save()
                        }
                    }
                if hook.agent.executable(in: m.db.preferences) == nil {
                    Text("Check the executable path in Advanced.").font(.callout).foregroundStyle(.secondary)
                } else if let failure = m.messageHooks.serverFailures[account] {
                    Text(verbatim: failure).font(.callout).foregroundStyle(.red)
                } else if let status = m.messageHooks.status[account] {
                    Text(status).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct ReportDiagnostics: View {
    let m: Model
    @State private var testing = false
    @State private var result: String?

    var body: some View {
        let delivery = ReportCommand(
            home: LocalPaths.home, command: SkillLibrary.resources.appendingPathComponent("rocket"))
        Section {
            HStack {
                Button(testing ? "Testing…" : "Test Delivery") {
                    testing = true
                    Task {
                        defer { testing = false }
                        do {
                            try await m.testDelivery(using: delivery)
                            result = "Test received in \(LocalPaths.folderName)"
                        } catch { result = error.localizedDescription }
                    }
                }.disabled(testing || !m.writable || delivery.status != .installed)
                if m.db.preferences.triageSources?.contains(.local) == true {
                    Button("Send Test Report to Inbox") {
                        do {
                            let report = try AgentNotice.parse([
                                "notify", "Backup completed", "Verification passed. No action needed.", "--agent",
                                "Rocket Test",
                            ]) { Data() }
                            try report.enqueue(in: LocalPaths.support)
                            if m.importReports() {
                                result = "Test report added to Inbox."
                            } else {
                                result = "Couldn’t import the test report."
                            }
                        } catch { result = error.localizedDescription }
                    }.disabled(testing || !m.writable)
                }
            }
            if let result { Text(result).foregroundStyle(.secondary) }
        } header: {
            Text("Reports")
        } footer: {
            if delivery.status != .installed { Text("Install or relink the CLI in Manage Skills to test delivery.") }
            if m.db.preferences.triageSources?.contains(.local) == true {
                Text("Test reports use the triage provider selected for agent notifications.")
            }
        }
    }
}
