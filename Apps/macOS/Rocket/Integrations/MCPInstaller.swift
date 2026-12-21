import Foundation
import RocketCore

/// Runs outside the project, with no model credentials, no shell and no client output in diagnostics.
struct MCPProcess: Sendable {
    let home: URL
    var environment: [String: String] = [:]

    var claudeConfig: URL {
        let folder = environment["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: $0) } ?? home
        return folder.appendingPathComponent(".claude.json")
    }

    func run(
        _ executable: String, _ arguments: [String], input: String = "", directory: URL? = nil,
        timeout: Duration = .seconds(15), captureOutput: Bool = true, probe: HookProbe? = nil
    ) async throws
        -> Data
    {
        let manager = FileManager.default
        let temp = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(
            at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: temp) }
        let file = temp.appendingPathComponent("output")
        try Data().write(to: file)
        let output = try FileHandle(forUpdating: file)
        defer { try? output.close() }
        let monitor = try probe.map { _ in try FileHandle(forReadingFrom: file) }
        defer { try? monitor?.close() }
        // Unlink before launch. CLI output can include environment settings or mailbox names.
        try manager.removeItem(at: file)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = directory ?? temp
        var env = environment
        env["HOME"] = home.path
        env["PATH"] =
            process.executableURL!.deletingLastPathComponent().path + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        process.environment = env
        let request = temp.appendingPathComponent("input")
        try Data(input.utf8).write(to: request)
        let reader = try FileHandle(forReadingFrom: request)
        defer { try? reader.close() }
        try manager.removeItem(at: request)
        let pipe = probe.map { _ in Pipe() }
        if let pipe { process.standardInput = pipe } else { process.standardInput = reader }
        process.standardOutput = captureOutput ? output : FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        try process.run()
        do {
            let deadline = ContinuousClock.now.advanced(by: timeout)
            if let probe, let pipe, let monitor {
                defer { if process.isRunning { process.terminate() } }
                return try await probe.discover(
                    process: process, input: pipe.fileHandleForWriting,
                    output: monitor, deadline: deadline)
            }
            while process.isRunning {
                guard ContinuousClock.now < deadline else {
                    throw Problem("The command timed out. Check the app and try again.")
                }
                try await Task.sleep(for: .milliseconds(50))
            }
        } catch {
            if process.isRunning { process.terminate() }
            throw error
        }
        guard process.terminationStatus == 0, try output.offset() <= 2_000_000 else {
            throw Problem("The command failed. Check the app version and settings, or use manual setup.")
        }
        try output.seek(toOffset: 0)
        return try output.readToEnd() ?? Data()
    }
}

struct MCPInstaller: Sendable {
    typealias Registration = MCPConfiguration.Registration
    let config: MCPConfiguration
    let process: MCPProcess

    static var bundled: MCPInstaller? {
        guard let url = Bundle.main.url(forResource: "rocket", withExtension: nil),
            FileManager.default.isExecutableFile(atPath: url.path)
        else { return nil }
        var env = ProcessInfo.processInfo.environment.filter {
            ["CODEX_HOME", "CLAUDE_CONFIG_DIR", "TMPDIR", "LANG"].contains($0.key)
        }
        #if DEBUG
            if LocalPaths.home != FileManager.default.homeDirectoryForCurrentUser {
                env = ["ROCKET_TEST_HOME": LocalPaths.home.path]
            }
        #endif
        return MCPInstaller(config: .init(command: url.path), process: .init(home: LocalPaths.home, environment: env))
    }

    enum CLI: Sendable {
        case codex(String)
        case claude(String)
        var path: String {
            switch self {
            case .codex(let path), .claude(let path): path
            }
        }
    }

    func status(_ tool: CLI) async throws -> Registration {
        let invalid = Problem("Couldn’t check the existing MCP configuration. Review it in the other app.")
        switch tool {
        case .claude:
            // `claude mcp get` can start the configured command, including an unrelated server with this name.
            let url = process.claudeConfig
            let data: Data
            do { data = try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { return .missing }
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                let servers = (root["mcpServers"] ?? [:]) as? [String: Any]
            else { throw invalid }
            return servers["rocket"].map(config.registration) ?? .missing
        case .codex:
            let data = try await process.run(tool.path, ["mcp", "list", "--json"])
            guard let entries = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
                entries.allSatisfy({ $0["name"] is String })
            else { throw invalid }
            guard let entry = entries.first(where: { $0["name"] as? String == "rocket" }) else {
                // The pre-rename helper connects to a different inbox. Never repair or remove it as Rocket.
                guard let legacy = entries.first(where: { $0["name"] as? String == "daybreak" }),
                    legacy["enabled"] as? Bool == true, let transport = legacy["transport"] as? [String: Any],
                    let path = transport["command"] as? String, path.hasSuffix("/daybreak"),
                    transport["args"] as? [String] == ["mcp"]
                else { return .missing }
                return .daybreakOnly
            }
            guard entry["enabled"] as? Bool == true, let transport = entry["transport"] as? [String: Any],
                let path = transport["command"] as? String, try plainCodexEntry(path)
            else { return .conflict }
            return config.registration(transport)
        }
    }

    /// Codex omits per-tool approval rules from both list and get. Only manage a table
    /// matching the plain two-line entry Codex writes. Leave anything else to the user.
    private func plainCodexEntry(_ path: String) throws -> Bool {
        let folder =
            process.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? process.home.appendingPathComponent(".codex")
        let raw = try String(contentsOf: folder.appendingPathComponent("config.toml"), encoding: .utf8)
        let lines = raw.components(separatedBy: .newlines).map { $0.trimmed }.filter { !$0.isEmpty }
        let expected = try MCPConfiguration(command: path).toml().components(separatedBy: .newlines)
        guard let index = lines.firstIndex(of: expected[0]) else { return false }
        for line in lines where line.hasPrefix("[") && line != expected[0] {
            let header = line.filter { !$0.isWhitespace && $0 != "\"" && $0 != "'" }
            if header.hasPrefix("[mcp_servers.rocket.") { return false }
        }
        let fields = lines.dropFirst(index + 1).prefix { !$0.hasPrefix("[") }
        return fields.elementsEqual(expected.dropFirst())
    }

    @discardableResult
    func change(_ tool: CLI, from previous: Registration, remove: Bool) async throws -> Registration {
        let changed = Problem("The registration changed. Check it again before continuing.")
        guard previous != .conflict, try await status(tool) == previous else { throw changed }
        let scope: [String]
        switch tool {
        case .claude: scope = ["--scope", "user"]
        case .codex: scope = []
        }
        func add(_ path: String) async throws {
            _ = try await process.run(tool.path, ["mcp", "add"] + scope + ["rocket", "--", path, "mcp"])
        }
        if remove {
            guard !previous.missingRocket else { throw changed }
            _ = try await process.run(tool.path, ["mcp", "remove"] + scope + ["rocket"])
        } else if case .claude = tool, case .moved(let old) = previous {
            // Claude Code refuses duplicate names. Restore the original if the second command fails.
            _ = try await process.run(tool.path, ["mcp", "remove"] + scope + ["rocket"])
            do { try await add(config.command) } catch {
                if (try? await status(tool)) == .missing { try? await add(old) }
                throw error
            }
        } else {
            guard previous != .current else { return .current }
            try await add(config.command)
        }
        let updated = try await status(tool)
        guard remove ? updated.missingRocket : updated == .current else { throw changed }
        return updated
    }

    /// Resolve the path at install time so a nonstandard Applications folder or Preview works too.
    func claudeExtension(in folder: URL) async throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let staging = folder.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(
            at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: staging) }
        let manifest: [String: Any] = [
            "manifest_version": "0.3", "name": "rocket", "display_name": "Rocket",
            "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0",
            "author": ["name": "Rocket"],
            "description": "Review mail, suggest replies and manage local contacts in Rocket. Only you can send.",
            "compatibility": ["platforms": ["darwin"]],
            "server": [
                "type": "binary", "entry_point": "rocket.sh",
                "mcp_config": ["command": "/bin/sh", "args": ["${__dirname}/rocket.sh"]],
            ],
        ]
        try JSONSerialization.data(withJSONObject: manifest).write(to: staging.appendingPathComponent("manifest.json"))
        let quoted = config.command.replacingOccurrences(of: "'", with: "'\\''")
        try "#!/bin/sh\nexec '\(quoted)' mcp\n".write(
            to: staging.appendingPathComponent("rocket.sh"), atomically: true, encoding: .utf8)
        _ = try await process.run(
            "/usr/bin/zip", ["-q", "-X", "Rocket.mcpb", "manifest.json", "rocket.sh"], directory: staging)
        let target = folder.appendingPathComponent("Rocket.mcpb")
        try Data(contentsOf: staging.appendingPathComponent("Rocket.mcpb")).write(to: target, options: .atomic)
        return target
    }

    /// Discovery alone succeeds even when the inbox is closed. Exercise the actual socket as well.
    func test(accounts: [String: MCPAccess]) async throws {
        let input = """
            {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"Rocket","version":"1"}}}
            {"jsonrpc":"2.0","method":"notifications/initialized"}
            {"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"list_accounts","arguments":{}}}

            """
        let data = try await process.run(config.command, ["mcp"], input: input)
        struct Row: Decodable {
            let account: String
            let access: MCPAccess
        }
        struct Response: Decodable {
            struct Result: Decodable {
                struct Accounts: Decodable {
                    let accounts: [Row]
                    let contactsAccess: MCPAccess

                    enum CodingKeys: String, CodingKey {
                        case accounts
                        case contactsAccess = "contacts_access"
                    }
                }
                let structuredContent: Accounts
                let isError: Bool?
            }
            let id: Int
            let result: Result
        }
        guard !accounts.isEmpty, let last = data.split(separator: 10).last,
            let response = try? JSONDecoder().decode(Response.self, from: Data(last)), response.id == 2,
            response.result.isError != true,
            response.result.structuredContent.contactsAccess == .forContacts(in: accounts),
            Set(response.result.structuredContent.accounts.map(\.account)) == Set(accounts.keys),
            response.result.structuredContent.accounts.allSatisfy({ accounts[$0.account] == $0.access })
        else { throw Problem("Open the Rocket inbox window, check MCP access and try again.") }
    }
}
