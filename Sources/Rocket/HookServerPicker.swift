import RocketCore
import SwiftUI

extension MessageHook {
    /// Removing a grant must still work when another server is offline.
    func needsToolCheck(for selection: [String: Server], verified: [String: Server]?) -> Bool {
        selection != verified && selection.contains { servers?[$0.key] != $0.value }
    }
}

struct HookServerPicker: View {
    private enum Check { case preview, save }

    let hook: MessageHook
    let mailbox: String
    let installer: MCPInstaller?
    let executable: String?
    let save: ([String: MessageHook.Server]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var servers = [HookServer]()
    @State private var selection = [String: MessageHook.Server]()
    @State private var loading = true
    @State private var failed = false
    @State private var check: Check?
    @State private var verified: [String: MessageHook.Server]?
    @State private var report: String?
    @State private var confirm = false
    @State private var refresh = 0

    private var checking: Bool { check != nil }
    private var needsCheck: Bool { hook.needsToolCheck(for: selection, verified: verified) }

    private var missing: [String] {
        selection.keys.filter { name in
            !servers.contains { $0.id == name && $0.fingerprint == selection[name]?.fingerprint }
        }.sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("MCP servers for \(hook.agent.rawValue)").font(.title2.weight(.semibold))
            Text(verbatim: mailbox).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Text(
                "When new mail arrives, the agent can share details from this mailbox with the servers you choose. Only select servers you trust."
            )
            .fixedSize(horizontal: false, vertical: true)
            List {
                ForEach(missing, id: \.self) { name in
                    HStack {
                        Text(verbatim: name).lineLimit(1)
                        Text("Changed or unavailable").foregroundStyle(.secondary)
                        Spacer()
                        Button("Remove") { selection[name] = nil }
                    }
                }
                ForEach(servers) { server in
                    if !missing.contains(server.id) {
                        row(server)
                    }
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .frame(height: 180)
            .overlay {
                if loading {
                    ProgressView().controlSize(.small)
                } else if servers.isEmpty && selection.isEmpty {
                    Text(
                        failed
                            ? "Couldn’t load servers. Check the CLI and its settings."
                            : "No additional servers configured for this agent."
                    )
                    .foregroundStyle(.secondary)
                }
            }
            .disabled(loading || checking)
            Text(
                "Rocket relies on each server to identify read-only tools. Choosing **All tools** can let the agent change data or send messages without asking you."
            )
            .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            if let report {
                ScrollView {
                    Text(verbatim: report).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 72)
            }
            HStack {
                Button {
                    refresh += 1
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Reload server list").accessibilityLabel("Reload servers")
                .disabled(loading || checking)
                Button(check == .preview ? "Checking…" : "Check Tools") { check = .preview }
                    .help("Connect to selected servers and list tools without sharing email.")
                    .disabled(loading || checking || selection.isEmpty || !missing.isEmpty)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(check == .save ? "Checking…" : needsCheck ? "Check & Save" : "Save") {
                    if needsCheck {
                        check = .save
                    } else {
                        confirmOrSave()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(loading || checking || !missing.isEmpty)
            }
        }
        .padding(22).frame(width: 480)
        .task(id: refresh) {
            loading = true
            failed = false
            verified = nil
            report = nil
            if refresh == 0 { selection = hook.servers ?? [:] }
            do {
                guard let installer, let executable else { throw HookServerError() }
                servers = try await installer.availableServers(hook.agent, executable: executable)
            } catch {
                servers = []
                failed = true
            }
            loading = false
        }
        .onChange(of: selection) {
            verified = nil
            report = nil
        }
        .task(id: check) {
            guard let action = check else { return }
            defer { check = nil }
            verified = nil
            report = nil
            guard let installer, let executable else {
                report = "Check the CLI path in Advanced."
                return
            }
            var draft = hook
            draft.servers = selection
            do {
                let results = try await installer.checkTools(draft, executable: executable)
                guard !Task.isCancelled, draft.servers == selection else { return }
                verified = selection
                report = results.map { $0.name + " — " + $0.tools.joined(separator: ", ") }.joined(separator: "\n")
                if action == .save { confirmOrSave() }
            } catch {
                report = (error as? HookServerError)?.message ?? "Couldn’t check tools. Check your agent settings."
            }
        }
        .alert("Allow all tools on new mail?", isPresented: $confirm) {
            Button("Cancel", role: .cancel) {}
            Button("Allow All Tools", role: .destructive) { commit() }
        } message: {
            Text(
                "Incoming mail could trigger actions in \(selection.filter { $0.value.allTools }.keys.sorted().joined(separator: ", ")), including changes or messages outside Rocket."
            )
        }
    }

    private func row(_ server: HookServer) -> some View {
        let name = server.id
        return HStack {
            Toggle(
                isOn: Binding(
                    get: { selection[name] != nil },
                    set: { selection[name] = $0 ? MessageHook.Server(fingerprint: server.fingerprint) : nil }
                )
            ) { Text(verbatim: name).lineLimit(1).truncationMode(.middle) }
            .toggleStyle(.checkbox).help(name)
            Spacer()
            if selection[name] != nil {
                Picker(
                    "Access for \(name)",
                    selection: Binding(
                        get: { selection[name]?.allTools ?? false },
                        set: { selection[name]?.allTools = $0 }
                    )
                ) {
                    Text("Read only").tag(false)
                    Text("All tools").tag(true)
                }.labelsHidden().fixedSize()
            }
        }.frame(minHeight: 28)
    }

    private func confirmOrSave() {
        if selection.contains(where: { $0.value.allTools && hook.servers?[$0.key] != $0.value }) {
            confirm = true
        } else {
            commit()
        }
    }

    private func commit() {
        save(selection)
        dismiss()
    }
}
