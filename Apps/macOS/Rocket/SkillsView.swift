import AppKit
import RocketCore
import SwiftUI

enum SkillFolder: String, CaseIterable {
    case agents = "Codex"
    case claude = "Claude Code"
    case custom = "Other folder"

    var relativePath: String? {
        switch self {
        case .agents: ".agents/skills"
        case .claude: ".claude/skills"
        case .custom: nil
        }
    }
}

extension SkillLibrary {
    static var resources: URL {
        if Bundle.main.bundleURL.pathExtension == "app", let resources = Bundle.main.resourceURL {
            return resources
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources")
    }

    static var bundledSkills: URL { resources.appendingPathComponent("Skills") }

    static func bundled(at destination: URL) -> SkillLibrary {
        SkillLibrary(source: bundledSkills, destination: destination, support: LocalPaths.support)
    }
}

extension InboxSkill {
    fileprivate var symbol: String {
        switch self {
        case .notify: "bell"
        case .scheduled: "calendar.badge.clock"
        case .inbox: "tray.full"
        case .mail: "envelope"
        }
    }
    fileprivate var summary: String {
        switch self {
        case .notify: "Send an FYI, ask for input or flag a blocker."
        case .scheduled: "Group checks, recoveries and digests by job."
        case .inbox: "Review email and suggest replies with the CLI or MCP."
        case .mail: "Answer requests from an agent’s own mailbox."
        }
    }
}

struct SkillsView: View {
    var m: Model
    @AppStorage("skills.destination") private var folder: SkillFolder = .agents
    @AppStorage("skills.custom") private var custom = ""
    @State private var copies = [SkillCopy]()
    @State private var pending = [SkillCopy]()
    @State private var backupAvailable = false
    @State private var cli: ReportCommand.Status = .unavailable
    @State private var relinkTarget: String?
    @State private var feedback: String?
    @State private var failure: String?
    private var manager: FileManager { .default }
    private var destination: URL {
        if let path = folder.relativePath { return LocalPaths.home.appendingPathComponent(path) }
        return URL(fileURLWithPath: custom, isDirectory: true)
    }
    private var library: SkillLibrary { .bundled(at: destination) }
    private var delivery: ReportCommand {
        ReportCommand(home: LocalPaths.home, command: SkillLibrary.resources.appendingPathComponent("rocket"))
    }
    private var reportChanges: [SkillCopy] { copies.filter { $0.skill.isReport && $0.canSync } }
    private var displayPath: String { folder.relativePath.map { "~/\($0)" } ?? custom }

    var body: some View {
        Form {
            cliSection
            Section {
                destinationRow
            } header: {
                Text("Skill destination")
            }
            Section {
                ForEach(copies.filter { $0.skill == .inbox }) { copy in skillRow(copy) }
            } header: {
                Text("Rocket inbox")
            } footer: {
                Text(
                    "Choose Mailbox access in Settings → Agents. Installing a skill grants no access."
                )
            }
            Section {
                ForEach(copies.filter { $0.skill.isReport }) { copy in skillRow(copy) }
                HStack {
                    Button("Check Again", systemImage: "arrow.clockwise") { refresh() }
                        .help("Check local skills and the CLI link")
                    if backupAvailable {
                        Button("Show Backups") { NSWorkspace.shared.open(library.backups) }
                    }
                    Spacer()
                    Button(reportChanges.contains(where: \.overwrites) ? "Resync Reports…" : "Sync Reports") {
                        request(reportChanges)
                    }.disabled(reportChanges.isEmpty)
                }
            } header: {
                Text("Reports")
            }
            Section {
                ForEach(copies.filter { $0.skill == .mail }) { copy in skillRow(copy) }
            } header: {
                Text("Dedicated agent mailbox")
            }
        }
        .overlay(alignment: .bottom) {
            if let feedback {
                Label(feedback, systemImage: "checkmark.circle.fill")
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .glassEffect(.regular, in: .capsule).padding(.bottom, 12)
                    .allowsHitTesting(false)
            }
        }
        .task(id: feedback) {
            guard feedback != nil else { return }
            do {
                try await Task.sleep(for: .seconds(3))
                feedback = nil
            } catch {}
        }
        .alert("Rocket Skills", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") { failure = nil }
        } message: {
            Text(failure ?? "")
        }
        .onAppear {
            if folder == .custom && custom.isEmpty { folder = .agents }
            refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if pending.isEmpty { refresh() }
        }
        .confirmSkillReplacement($pending, in: displayPath) { sync($0, overwrite: true) }
        .alert(
            "Relink the Rocket command?",
            isPresented: Binding(get: { relinkTarget != nil }, set: { if !$0 { relinkTarget = nil } }),
            presenting: relinkTarget
        ) { target in
            Button("Relink") { installLink(replacing: target) }
            Button("Cancel", role: .cancel) {}
        } message: { target in
            Text(
                "All agents using ~/.local/bin/rocket for inbox access or reports will use \(LocalPaths.folderName) instead.\n\nFrom \(target)\n\nTo \(delivery.command.path)"
            )
        }
    }

    private var destinationRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "folder").foregroundStyle(.secondary).frame(width: 26).accessibilityHidden(true)
            Text(displayPath).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled).help(destination.path)
            if manager.fileExists(atPath: destination.path) {
                Button("Show in Finder", systemImage: "arrow.up.forward.square") {
                    NSWorkspace.shared.open(destination)
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help("Show in Finder")
            }
            if folder == .custom { Button("Choose…") { choose() } }
            Spacer()
            Text("Install in").foregroundStyle(.secondary).fixedSize()
            Picker(
                "Install in",
                selection: Binding(
                    get: { folder },
                    set: { value in
                        if value == .custom {
                            choose()
                        } else {
                            folder = value
                            refresh()
                        }
                    })
            ) {
                ForEach(SkillFolder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.menu).fixedSize()
        }
    }

    private func skillRow(_ copy: SkillCopy) -> some View {
        HStack(spacing: 10) {
            Image(systemName: copy.skill.symbol).font(.title3)
                .foregroundStyle(.tint).frame(width: 26).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(copy.id).fontWeight(.medium).textSelection(.enabled)
                Text(copy.issue ?? copy.skill.summary).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 5) {
                if copy.status == .current {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                } else if copy.overwrites || copy.issue != nil {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                }
                Text(copy.status.rawValue).foregroundStyle(.secondary)
            }.font(.callout).fixedSize()
            Group {
                if copy.canSync {
                    Button(copy.overwrites ? "Resync…" : "Install") { request([copy]) }
                        .accessibilityLabel("\(copy.overwrites ? "Resync" : "Install") \(copy.id)")
                } else if copy.status == .current {
                    Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([copy.target]) }
                        .accessibilityLabel("Reveal \(copy.id)")
                }
            }.frame(width: 82, alignment: .trailing)
        }.padding(.vertical, 2)
    }

    private var cliSection: some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: "terminal").font(.title3).foregroundStyle(.secondary).frame(width: 26)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(deliveryTitle).fontWeight(.medium)
                    Text("~/.local/bin/rocket").font(.callout.monospaced()).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }.help(delivery.command.path)
                Spacer()
                if cli != .unavailable {
                    Button("Copy Example") { copyExample() }
                        .help("Copy a command with the full path to this app’s CLI")
                }
                switch cli {
                case .installed: EmptyView()
                case .missing: Button("Install CLI") { installLink() }
                case .other(let target): Button("Relink CLI…") { relinkTarget = target }
                case .occupied, .unavailable: EmptyView()
                }
            }
        } header: {
            Text("Rocket command")
        } footer: {
            switch cli {
            case .missing:
                Text("Install the CLI to use this copy of Rocket for inbox access and reports.")
            case .other(let target):
                Text("Check the current destination before relinking.\n\(target)").textSelection(.enabled)
            case .occupied:
                Text("Another file uses this path. Move it before installing the CLI, or copy a direct command.")
            case .installed, .unavailable: EmptyView()
            }
        }
    }

    private var deliveryTitle: String {
        switch cli {
        case .installed: "CLI linked to \(LocalPaths.folderName)"
        case .missing: "Connect \(LocalPaths.folderName)"
        case .other: "CLI points to another copy"
        case .occupied: "Command path in use"
        case .unavailable: "CLI requires the packaged app"
        }
    }

    private func copyExample() {
        let path = (cli == .installed ? delivery.link : delivery.command).path.replacingOccurrences(
            of: "'", with: "'\\''")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(
            "'\(path)' notify --attention fyi 'Task complete' 'All checks passed.'", forType: .string)
        feedback = "Copied the command with its full path"
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Use Folder"
        panel.message = "Choose the parent folder for your Rocket skills."
        if panel.runModal() == .OK, let url = panel.url {
            custom = url.resolvingSymlinksInPath().path
            folder = .custom
            refresh()
        }
    }

    private func refresh() {
        copies = library.scan()
        backupAvailable = manager.fileExists(atPath: library.backups.path)
        cli = delivery.status
    }

    private func request(_ selection: [SkillCopy]) {
        if selection.contains(where: \.overwrites) { pending = selection } else { sync(selection) }
    }

    private func sync(_ selection: [SkillCopy], overwrite: Bool = false) {
        do {
            let backup = try library.sync(selection, overwrite: overwrite)
            feedback =
                backup != nil
                ? "Skills synced and originals backed up"
                : selection.count == 1 ? "Skill installed" : "Skills installed"
        } catch { failure = error.localizedDescription }
        refresh()
    }

    private func installLink(replacing previous: String? = nil) {
        do {
            try delivery.install(replacing: previous)
            feedback = "CLI linked to \(LocalPaths.folderName)"
        } catch { failure = error.localizedDescription }
        refresh()
    }
}

extension View {
    func confirmSkillReplacement(
        _ pending: Binding<[SkillCopy]>, in displayPath: String, replace: @escaping ([SkillCopy]) -> Void
    ) -> some View {
        self.alert(
            "Replace local skills?",
            isPresented: Binding(get: { !pending.wrappedValue.isEmpty }, set: { if !$0 { pending.wrappedValue = [] } }),
            presenting: pending.wrappedValue
        ) { selection in
            Button("Back Up and Overwrite", role: .destructive) { replace(selection) }
            Button("Cancel", role: .cancel) {}
        } message: { selection in
            let names = selection.filter(\.overwrites).map(\.id).joined(separator: "\n")
            Text(
                "Rocket will back up and replace SKILL.md for these skills in \(displayPath).\n\n\(names)\n\nOther files stay unchanged. You can find the originals in Settings → Agents → Manage Skills → Show Backups."
            )
        }
    }
}

/// Inbox setup never registers a server, changes mailbox grants or syncs the reporting skills.
struct InboxSetup: View {
    let showingPanel: Bool
    @State private var folder: SkillFolder = .agents
    @State private var cli: ReportCommand.Status = .unavailable
    @State private var copy: SkillCopy?
    @State private var pending = [SkillCopy]()
    @State private var failure: String?

    private var command: ReportCommand {
        ReportCommand(home: LocalPaths.home, command: SkillLibrary.resources.appendingPathComponent("rocket"))
    }
    private var path: String { folder.relativePath ?? "" }
    private var library: SkillLibrary { .bundled(at: LocalPaths.home.appendingPathComponent(path)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Install for")
                Picker("Install for", selection: $folder) {
                    ForEach([SkillFolder.agents, .claude], id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().fixedSize()
                Spacer()
                if let copy, copy.issue == nil, cli == .missing || cli == .installed {
                    if cli == .installed && copy.status == .current {
                        Label("CLI & Skill Installed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                            .fixedSize()
                    } else {
                        Button(copy.overwrites ? "Update CLI & Skill…" : "Install CLI & Skill") {
                            if copy.overwrites { pending = [copy] } else { install(copy) }
                        }.buttonStyle(.borderedProminent)
                    }
                }
            }
            Group {
                switch cli {
                case .other: Text("The CLI points to another copy. Review the link in Manage Skills.")
                case .occupied: Text("Another file uses ~/.local/bin/rocket. See Manage Skills for options.")
                case .unavailable: Text("Open the packaged Rocket app to install the CLI.")
                case .installed, .missing:
                    if let issue = copy?.issue {
                        Text(issue)
                    } else if cli == .installed && copy?.status == .current {
                        Text(
                            "Choose mailbox access below, then ask \(folder.rawValue) to check Rocket in a new session."
                        )
                    } else {
                        Text(
                            "Link ~/.local/bin/rocket and install rocket-inbox in ~/\(path). Mailbox access stays unchanged."
                        )
                    }
                }
            }.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let failure { Text(failure).foregroundStyle(.red) }
        }
        .onAppear { refresh() }
        .onChange(of: folder) { refresh() }
        .onChange(of: showingPanel) { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if pending.isEmpty { refresh() }
        }
        .confirmSkillReplacement($pending, in: "~/\(path)") { selection in
            if let first = selection.first { install(first, overwrite: true) }
        }
    }

    private func refresh() {
        cli = command.status
        copy = library.inspect(.inbox)
        failure = nil
    }

    private func install(_ item: SkillCopy, overwrite: Bool = false) {
        do {
            try command.installInbox(item, from: library, overwrite: overwrite)
            refresh()
        } catch {
            refresh()
            failure = error.localizedDescription
        }
    }
}
