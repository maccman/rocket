import AppKit
import RocketCore
import SwiftUI

enum MCPClient: String, Identifiable, CaseIterable {
    case desktop = "Claude Desktop"
    case codex = "ChatGPT Desktop"
    case claude = "Claude Code"
    case cursor = "Cursor"
    case code = "Visual Studio Code"
    case manual = "Manual setup"

    var id: Self { self }

    // Registration and skill installation are separate choices. Never infer a folder
    // from the last destination used to sync reports.
    var skillFolder: SkillFolder? {
        switch self {
        case .codex: .agents
        case .claude: .claude
        case .desktop, .cursor, .code, .manual: nil
        }
    }

    static func inboxPrompt(in source: URL) throws -> String {
        let instructions = try SkillLibrary.inboxInstructions(in: source)
        return "Use the connected Rocket MCP server for this task. Skip the CLI.\n\n" + instructions
    }

    var app: URL? {
        let id: String
        switch self {
        case .desktop: id = "com.anthropic.claudefordesktop"
        case .codex: id = "com.openai.codex"
        case .cursor: id = "com.todesktop.230313mzl4w4u92"
        case .code: id = "com.microsoft.VSCode"
        case .claude, .manual: return nil
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
    }

    var title: String { self == .codex && app == nil ? "Codex" : rawValue }

    var detail: String {
        switch self {
        case .desktop: "Install the Rocket extension in Claude."
        case .codex: "Shared by ChatGPT Desktop and Codex on this Mac."
        case .claude: "Available in all your projects on this Mac."
        case .cursor, .code: "Review the server in \(title)."
        case .manual: "Copy the command, JSON or TOML."
        }
    }

    @MainActor func cli(_ m: Model) -> MCPInstaller.CLI? {
        let source: Source
        switch self {
        case .codex: source = .codex
        case .claude: source = .claude
        default: return nil
        }
        guard let path = Agent.executable(source, path: m.db.preferences.paths[source.rawValue] ?? "") else {
            return nil
        }
        return self == .codex ? .codex(path) : .claude(path)
    }

    @MainActor @ViewBuilder func icon(size: CGFloat) -> some View {
        if let app {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: size, height: size)
        } else if self == .manual {
            Image(systemName: "ellipsis.circle").font(.title2).frame(width: size, height: size)
        } else {
            Mark(source: self == .claude ? .claude : .codex, size: size * 0.74).frame(width: size, height: size)
        }
    }
}

struct MCPSettings: View {
    var m: Model
    @State private var selection: MCPClient?
    @State private var testing = false
    @State private var result: String?
    @State private var checked = [MCPClient: MCPConfiguration.Registration]()

    var body: some View {
        if let installer = MCPInstaller.bundled {
            Section {
                let clients = MCPClient.allCases.filter { client in
                    client == .manual || client.app != nil || client.cli(m) != nil
                }
                ForEach(clients) { client in
                    HStack(spacing: 10) {
                        client.icon(size: 33).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(client.title).fontWeight(.medium)
                            Text(client.detail).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if checked[client] == .current {
                            Label("Added", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                        Button(actionTitle(client)) { selection = client }
                            .accessibilityLabel(client == .manual ? "Show manual setup" : "Set up \(client.title)")
                    }
                }
            } header: {
                Text("Local MCP server")
            } footer: {
                Text("Optional for apps that use MCP. Agents on new mail connect automatically.")
            }
            .sheet(item: $selection) { client in
                MCPSetupSheet(m: m, installer: installer, client: client, tool: client.cli(m), status: $checked[client])
            }
            .onChange(of: m.db.preferences.paths) { checked.removeAll() }
            Section {
                HStack {
                    Text(result ?? (m.db.mcpEnabled ? "Check access on this Mac" : "MCP access is off"))
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(testing ? "Testing…" : "Test Server") {
                        let accounts = m.db.mcpAccounts
                        testing = true
                        result = nil
                        Task {
                            defer { testing = false }
                            do {
                                try await installer.test(accounts: accounts)
                                if accounts == m.db.mcpAccounts {
                                    result = "Local access works. Open an app’s setup above to check its registration."
                                }
                            } catch { result = error.localizedDescription }
                        }
                    }.disabled(testing || !m.db.mcpEnabled)
                }
            }
            .onChange(of: m.db.mcpAccounts) { result = nil }
        } else {
            Text("Open the packaged Rocket app to set up a local MCP server.")
        }
    }

    private func actionTitle(_ client: MCPClient) -> String {
        if client == .manual { return "Show…" }
        if client == .desktop || client == .code || client == .cursor { return "Set Up…" }
        switch checked[client] {
        case .current, .conflict: return "Manage…"
        case .moved: return "Repair…"
        default: return "Add…"
        }
    }

}

struct MailboxAccess: View {
    let m: Model
    let label: String
    let account: String
    var available = true

    var body: some View {
        Picker(
            label,
            selection: Binding(
                get: { m.db.preferences.mcpAccess?[account] ?? .off },
                set: { value in
                    var grants = m.db.preferences.mcpAccess ?? [:]
                    grants[account] = value == .off ? nil : value
                    m.db.preferences.mcpAccess = grants.isEmpty ? nil : grants
                    m.save()
                }
            )
        ) {
            ForEach(MCPAccess.allCases, id: \.self) { level in
                Text(level.rawValue).tag(level).disabled(!available && level != .off)
            }
        }
    }
}

private struct MCPSetupSheet: View {
    var m: Model
    let installer: MCPInstaller
    let client: MCPClient
    let tool: MCPInstaller.CLI?
    @Binding var status: MCPConfiguration.Registration?
    @Environment(\.dismiss) private var dismiss
    @State private var working = false
    @State private var handedOff = false
    @State private var feedback: String?
    @State private var failure: String?
    @State private var confirmingRemoval = false
    @State private var inboxCopy: SkillCopy?
    @State private var pending = [SkillCopy]()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                client.icon(size: 48).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(client.title).font(.title2.bold())
                    Text(client.detail).foregroundStyle(.secondary)
                }
                Spacer()
                if working { ProgressView().controlSize(.small) }
            }
            if client == .manual {
                manual
            } else if let tool {
                registration(tool)
            } else if client == .codex || client == .claude {
                Text("Check your executable path under Command-line tools or use manual setup.")
                manual
            } else {
                handoff
            }

            Divider()
            inboxSkill
            Divider()
            sample
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            } else if let feedback {
                Label(feedback, systemImage: "checkmark.circle").foregroundStyle(.secondary)
            }
            HStack {
                if let tool {
                    Button("Check Again") {
                        refreshSkill()
                        check(tool)
                    }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24).frame(width: 510)
        .disabled(working).interactiveDismissDisabled(working)
        .onAppear {
            refreshSkill()
            if let tool { check(tool) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if pending.isEmpty { refreshSkill() }
        }
        .alert("Remove Rocket from \(client.title)?", isPresented: $confirmingRemoval) {
            Button("Remove", role: .destructive) {
                if let tool, let status { change(tool, from: status, remove: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "This removes the user registration. Turn off mailbox and People access in Rocket to revoke local permissions."
            )
        }
    }

    private var skillLibrary: SkillLibrary? {
        guard let path = client.skillFolder?.relativePath else { return nil }
        return .bundled(at: installer.process.home.appendingPathComponent(path))
    }

    private var inboxSkill: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(InboxSkill.inbox.id).font(.headline)
                Text("Optional skill").foregroundStyle(.secondary)
                Spacer()
                if let item = inboxCopy, let path = client.skillFolder?.relativePath {
                    if item.canSync {
                        Button(item.overwrites ? "Resync Skill…" : "Install Skill") {
                            if item.overwrites { pending = [item] } else { installSkill([item]) }
                        }
                        .confirmSkillReplacement($pending, in: "~/\(path)") { installSkill($0, overwrite: true) }
                    } else if item.status == .current {
                        Label("Up to date", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
                    }
                } else {
                    Button("Copy Instructions") {
                        copy { try MCPClient.inboxPrompt(in: SkillLibrary.bundledSkills) }
                    }
                }
            }
            Text("Teach your agent to review email and suggest replies. The skill grants no mailbox access.")
            if let item = inboxCopy, let path = client.skillFolder?.relativePath {
                Text(item.issue ?? "\(item.status == .current ? "Installed" : item.status.rawValue) · ~/\(path)")
                    .help(item.target.path)
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Text("Paste into your chat or choose a folder in Settings → Agents → Manage Skills.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func refreshSkill() {
        inboxCopy = skillLibrary?.inspect(.inbox)
    }

    private func installSkill(_ selection: [SkillCopy], overwrite: Bool = false) {
        guard let skillLibrary else { return }
        defer { refreshSkill() }
        do {
            let backup = try skillLibrary.sync(selection, overwrite: overwrite)
            failure = nil
            feedback = backup == nil ? "Skill installed. Start a new session." : "Skill updated and original backed up."
        } catch {
            feedback = nil
            failure = error.localizedDescription
        }
    }

    @ViewBuilder private func registration(_ tool: MCPInstaller.CLI) -> some View {
        switch status {
        case .current:
            HStack {
                Label("Added · Start a new session to use Rocket.", systemImage: "checkmark.circle.fill")
                Spacer()
                Button("Remove…") { confirmingRemoval = true }
            }
        case .missing, .daybreakOnly:
            if status == .daybreakOnly {
                Text(
                    "\(client.title) has Daybreak installed. It uses a separate inbox. Add Rocket here, then start a new chat. Daybreak will stay installed."
                )
            } else {
                Text(
                    "Add the local Rocket server to your user settings. Restart the server in \(client.title) if prompted."
                )
            }
            Button("Add to \(client.title)") {
                if let status { change(tool, from: status) }
            }.buttonStyle(.borderedProminent)
        case .moved(let path):
            Text("The server points to another copy. Repair switches it to this app.")
            Text(verbatim: path).font(.callout.monospaced()).textSelection(.enabled)
            Button("Repair Registration") { change(tool, from: .moved(path)) }
        case .conflict:
            Text(
                "An existing or customized server uses the name rocket. Review it in \(client.title). Rocket will leave it unchanged."
            )
        case nil:
            Text(working ? "Checking your user settings…" : "Couldn’t verify this registration. Try manual setup.")
        }
    }

    @ViewBuilder private var handoff: some View {
        if client == .desktop {
            Text(
                "Approve the extension in Claude, then start a new chat. Manage or remove it in Claude’s extension settings."
            )
        } else {
            Text("Confirm installation in \(client.title). Use its MCP settings to check or remove Rocket.")
        }
        Button(handedOff ? "Open Again" : "Open \(client.title)") {
            perform {
                guard let app = client.app else { throw Problem("Check the installation or use manual setup.") }
                let url: URL
                if client == .desktop {
                    url = try await installer.claudeExtension(
                        in: LocalPaths.support.appendingPathComponent("Extensions"))
                } else {
                    url = try installer.config.installURL(for: client == .cursor ? .cursor : .vsCode)
                }
                _ = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init())
                handedOff = true
                feedback = "Finish installation in \(client.title)."
            }
        }.buttonStyle(.borderedProminent)
    }

    @ViewBuilder private var manual: some View {
        Text("Choose a local server (stdio) named rocket. Use the command below with the single argument mcp.")
        Text(verbatim: installer.config.command).font(.callout.monospaced()).textSelection(.enabled)
        HStack {
            Button("Copy Command") { copy { installer.config.command } }
            Button("Copy JSON") { copy { try installer.config.json() } }
            Button("Copy TOML") { copy { try installer.config.toml() } }
        }
        Text("Claude and ChatGPT on the web require a separate remote connection.").font(.callout).foregroundStyle(
            .secondary)
    }

    @ViewBuilder private var sample: some View {
        let accounts = m.db.mcpAccounts
        if !m.db.mcpEnabled {
            Text("Try it with fictional email").font(.headline)
            Text(
                "Show the sample inbox and allow read-only access to samples. Your other mailbox settings won’t change."
            )
            Button("Try with Samples") {
                perform { try m.enableMCPSamples() }
            }.disabled(!m.writable)
        } else if accounts.keys.allSatisfy({ $0 == Inbox.sampleAccount }) {
            let prompt = "Use the connected Rocket MCP server. " + Model.samplePrompt
            Text("Try in a new chat").font(.headline)
            Text(prompt).textSelection(.enabled)
            HStack {
                Text("Look for Pine Studio LLC and the original invoice number.").foregroundStyle(.secondary)
                Spacer()
                Button("Copy Prompt") { copy { prompt } }
            }
        } else {
            Text(
                "To try samples only, turn off mailbox access in Settings → Agents."
            ).fontWeight(.medium)
        }
        Text(
            "Any process running as you can use enabled permissions while your inbox window is open. Apps may share messages and contacts with their AI providers."
        )
        .font(.callout).foregroundStyle(.secondary)
    }

    private func copy(_ text: () throws -> String) {
        do {
            let value = try text()
            NSPasteboard.general.clearContents()
            guard NSPasteboard.general.setString(value, forType: .string) else {
                throw Problem("Couldn’t copy to the clipboard.")
            }
            failure = nil
            feedback = "Copied"
        } catch { failure = error.localizedDescription }
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        working = true
        feedback = nil
        failure = nil
        Task {
            defer { working = false }
            do { try await action() } catch { failure = error.localizedDescription }
        }
    }

    private func check(_ tool: MCPInstaller.CLI) {
        perform {
            status = nil
            status = try await installer.status(tool)
        }
    }

    private func change(_ tool: MCPInstaller.CLI, from previous: MCPConfiguration.Registration, remove: Bool = false) {
        perform {
            status = nil
            status = try await installer.change(tool, from: previous, remove: remove)
            if remove { feedback = "Removed. Restart the client to finish." }
        }
    }
}

extension Model {
    static let samplePrompt =
        "In Rocket’s sample inbox, what should change on Anna’s November invoice and what should stay the same?"

    func enableMCPSamples() throws {
        guard writable, !db.mcpEnabled else {
            throw Problem("Check mailbox access before enabling samples.")
        }
        guard lookup("sample-support")?.sample == true else {
            throw Problem("Use Reset Samples in Help → Sample Inbox to restore the November invoice first.")
        }
        try persistChanges { inbox in
            inbox.preferences.showSample = true
            var grants = inbox.preferences.mcpAccess ?? [:]
            grants[Inbox.sampleAccount] = .read
            inbox.preferences.mcpAccess = grants
        }
    }
}
