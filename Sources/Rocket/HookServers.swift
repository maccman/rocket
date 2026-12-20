import Foundation
import RocketCore

/// The picker gets identities only. Resolve the transport again before every launch,
/// so a removed, disabled or replaced entry never inherits an unattended grant.
struct HookServer: Identifiable, Sendable {
    let id: String
    let fingerprint: String

    // Names are also used in CLI permission rules and TOML keys. Never interpolate
    // wildcards, delimiters, or ambiguous Claude tool namespaces.
    static func valid(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 128 && !name.contains("__")
            && name.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
            }
    }
}

struct HookServerError: Error {
    let message: String
    init(_ message: String = "Check the MCP servers in your agent settings.") { self.message = message }
}

extension MCPInstaller {
    private struct RegistrationData: Sendable {
        let server: HookServer
        let data: Data
    }

    func availableServers(_ agent: MessageHook.Harness, executable: String) async throws -> [HookServer] {
        try await registrations(agent, executable: executable).map(\.server).sorted {
            $0.id.localizedStandardCompare($1.id) == .orderedAscending
        }
    }

    private func registrations(_ agent: MessageHook.Harness, executable: String) async throws -> [RegistrationData] {
        var entries = [String: [String: Any]]()
        if agent == .codex {
            let result = try await process.run(executable, ["mcp", "list", "--json"])
            guard let rows = try JSONSerialization.jsonObject(with: result) as? [[String: Any]] else {
                throw HookServerError()
            }
            for row in rows {
                guard let name = row["name"] as? String, row["enabled"] as? Bool == true,
                    let transport = row["transport"] as? [String: Any]
                else { continue }
                entries[name] = transport
            }
        } else {
            let file =
                agent == .claude
                ? process.claudeConfig : process.home.appendingPathComponent(".gemini/config/mcp_config.json")
            let data: Data
            do { data = try Data(contentsOf: file) } catch CocoaError.fileReadNoSuchFile { return [] }
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                let servers = (root["mcpServers"] ?? [:]) as? [String: Any]
            else { throw HookServerError() }
            let disabled = root["disabledMcpServers"] as? [String] ?? []
            for (name, value) in servers where !disabled.contains(name) {
                if let entry = value as? [String: Any], entry["disabled"] as? Bool != true,
                    entry["enabled"] as? Bool != false
                {
                    entries[name] = entry
                }
            }
        }
        return try entries.compactMap { name, entry in
            guard HookServer.valid(name), !(agent == .claude && name.hasSuffix("_")),
                !["rocket", "rocket_incoming", "codex_apps"].contains(name.lowercased())
            else { return nil }
            if let command = entry["command"] as? String {
                // Also exclude the regular, mailbox-wide helper registered under an alias.
                guard !command.isEmpty, command != config.command,
                    !(URL(fileURLWithPath: command).lastPathComponent.lowercased() == "rocket"
                        && (entry["args"] as? [String] ?? []).contains("mcp"))
                else { return nil }
            } else if (entry["url"] ?? entry["serverUrl"]) as? String == nil {
                return nil
            }
            let data = try JSONSerialization.data(withJSONObject: entry, options: .sortedKeys)
            return RegistrationData(server: .init(id: name, fingerprint: data.sha256Hex), data: data)
        }
    }

    struct SelectedServer: Sendable {
        let name: String
        let data: Data
        let tools: [String]
        let denied: [String]
    }

    func checkTools(_ hook: MessageHook, executable: String) async throws -> [SelectedServer] {
        guard let grants = hook.servers, !grants.isEmpty else { return [] }
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(
            at: workspace, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: workspace) }
        let entries = try await registrations(hook.agent, executable: executable)
        var result = [SelectedServer]()
        for name in grants.keys.sorted() {
            guard let grant = grants[name], let entry = entries.first(where: { $0.server.id == name }),
                entry.server.fingerprint == grant.fingerprint
            else { throw HookServerError("An MCP server changed or is unavailable. Review your selection.") }
            var probe = process
            if hook.agent == .codex {
                let transport = try CodexTransport.load(entry.data, name: name)
                try transport.addEnvironment(to: &probe.environment)
            }
            let catalog: [HookTool]
            do {
                catalog = try await probe.tools(
                    for: name, agent: hook.agent, executable: executable, data: entry.data, workspace: workspace)
            } catch {
                throw HookServerError("Couldn’t check tools on \(name). Check the server and sign-in.")
            }
            guard Set(catalog.map(\.name)).count == catalog.count else { throw HookServerError() }
            let allowed = catalog.filter {
                (grant.allTools || $0.readOnly(for: hook.agent)) && HookServer.valid($0.name)
            }.map(\.name).sorted()
            guard !allowed.isEmpty else {
                throw HookServerError(
                    grant.allTools
                        ? "No available tools on \(name)."
                        : "\(name) has no tools marked read-only. Deselect it to review new mail without it.")
            }
            let denied = catalog.map(\.name).filter { !allowed.contains($0) }
            let server = SelectedServer(name: name, data: entry.data, tools: allowed, denied: denied)
            result.append(server)
        }
        if hook.agent == .codex {
            // Codex looks up a live registration by name. Discard its annotations
            // if that registration changed while the CLI was connecting.
            let current = try await registrations(hook.agent, executable: executable)
            guard
                grants.allSatisfy({ name, grant in
                    current.contains { $0.server.id == name && $0.server.fingerprint == grant.fingerprint }
                })
            else { throw HookServerError("MCP configuration changed. Review your selection.") }
        }
        return result
    }
}

private struct CodexTransport: Decodable {
    let command: String?, args: [String]?, env: [String: String]?, envVars: [String]?, cwd: String?
    let url: String?, bearerTokenEnvVar: String?
    let httpHeaders: [String: String]?, envHTTPHeaders: [String: String]?, httpHeadersHelper: String?

    enum CodingKeys: String, CodingKey {
        case command, args, env, cwd, url
        case envVars = "env_vars"
        case bearerTokenEnvVar = "bearer_token_env_var"
        case httpHeaders = "http_headers"
        case envHTTPHeaders = "env_http_headers"
        case httpHeadersHelper = "http_headers_helper"
    }

    static func load(_ data: Data, name: String) throws -> Self {
        let invalid = HookServerError("Check the command, URL and authentication settings for \(name).")
        guard let entry = try? JSONDecoder().decode(Self.self, from: data) else { throw invalid }
        if let command = entry.command {
            guard !command.hasPrefix("-"),
                entry.env?.keys.allSatisfy({
                    $0.wholeMatch(of: /[a-zA-Z_][a-zA-Z_0-9]*/) != nil
                }) != false
            else { throw invalid }
        } else {
            guard let url = entry.url, let parts = URLComponents(string: url), parts.host != nil,
                ["http", "https"].contains(parts.scheme), parts.user == nil, parts.password == nil,
                parts.query == nil, parts.fragment == nil, entry.httpHeadersHelper == nil
            else { throw invalid }
        }
        return entry
    }

    // Only forward variables specifically named by a selected registration.
    func addEnvironment(
        to environment: inout [String: String]
    ) throws {
        let available = ProcessInfo.processInfo.environment
        let required = (bearerTokenEnvVar.map { [$0] } ?? []) + Array((envHTTPHeaders ?? [:]).values)
        for key in required + (envVars ?? []) where environment[key] == nil {
            guard let value = available[key] else {
                if required.contains(key) {
                    throw HookServerError("A required MCP credential is unavailable to Rocket.")
                }
                continue
            }
            environment[key] = value
        }
    }
}

extension MCPInstaller.SelectedServer {
    /// Keep --ignore-user-config. Forward only this transport and the nonempty
    /// allowlist, never the user's global grants, hooks or plugin configuration.
    func codexArguments(in directory: URL, environment: inout [String: String]) throws -> [String] {
        let entry = try CodexTransport.load(data, name: name)
        try entry.addEnvironment(to: &environment)
        var result = [String]()
        func literal<T: Encodable>(_ value: T) throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            return String(decoding: try encoder.encode(value), as: UTF8.self)
        }
        func set(_ key: String, _ value: String) {
            result += ["-c", "mcp_servers.\(name).\(key)=\(value)"]
        }
        if let command = entry.command {
            // Keep literal arguments and environment values out of Codex's argv.
            // This private launcher has no dynamic inputs from the model.
            func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
            var script = "#!/bin/sh\n"
            for (key, value) in entry.env ?? [:] {
                script += "export \(key)=\(quote(value))\n"
            }
            script += "exec " + ([command] + (entry.args ?? [])).map(quote).joined(separator: " ") + "\n"
            let launcher = directory.appendingPathComponent(UUID().uuidString)
            try Data(script.utf8).write(to: launcher)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: launcher.path)
            set("command", try literal(launcher.path))
            if let cwd = entry.cwd { set("cwd", try literal(cwd)) }
            if let keys = entry.envVars { set("env_vars", try literal(keys)) }
        } else if let url = entry.url {
            set("url", try literal(url))
            if let key = entry.bearerTokenEnvVar { set("bearer_token_env_var", try literal(key)) }
            var headers = entry.envHTTPHeaders ?? [:]
            for (key, value) in entry.httpHeaders ?? [:] {
                let variable = "ROCKET_HEADER_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
                environment[variable] = value
                headers[key] = variable
            }
            if !headers.isEmpty {
                let fields = try headers.map { try literal($0.key) + "=" + literal($0.value) }
                set("env_http_headers", "{" + fields.joined(separator: ",") + "}")
            }
        }
        set("enabled_tools", try literal(tools))
        set("default_tools_approval_mode", "\"approve\"")
        set("required", "true")
        return result
    }
}
