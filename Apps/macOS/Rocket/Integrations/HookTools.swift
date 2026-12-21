import Foundation
import RocketCore

struct HookTool: Codable, Sendable {
    let name: String
    let annotations: Annotations?

    struct Annotations: Codable, Sendable {
        let readOnlyHint: Bool?
        let readOnly: Bool?
        let destructiveHint: Bool?
        let destructive: Bool?
    }

    func readOnly(for agent: MessageHook.Harness) -> Bool {
        // Only Claude's status API renames the standard MCP annotations.
        guard let annotations, annotations.destructiveHint != true, annotations.destructive != true else {
            return false
        }
        return agent == .claude ? annotations.readOnly == true : annotations.readOnlyHint == true
    }
}

extension MCPProcess {
    /// Ask only for metadata. Let the host handle its own authentication without
    /// reading its OAuth store or submitting a model turn.
    func tools(for name: String, agent: MessageHook.Harness, executable: String, data: Data, workspace: URL)
        async throws -> [HookTool]
    {
        let result: Data
        switch agent {
        case .codex:
            result = try await run(
                executable, ["app-server", "--disable", "apps", "--disable", "plugins", "--disable", "hooks"],
                probe: .codex(name))
        case .claude:
            let file = workspace.appendingPathComponent("probe.json")
            try JSONSerialization.data(withJSONObject: [
                "mcpServers": [name: try JSONSerialization.jsonObject(with: data)]
            ]).write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            result = try await run(
                executable,
                [
                    "-p", "--no-session-persistence", "--setting-sources", "", "--strict-mcp-config", "--mcp-config",
                    file.path,
                    "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--tools", "",
                ], probe: .claude(name))
        case .antigravity:
            return try await antigravityTools(data, workspace: workspace)
        }
        return try JSONDecoder().decode([HookTool].self, from: result)
    }
}

/// CLI status commands are interactive. Only accept a complete, matching response
/// and bound the wait and output even when a server stalls or never authenticates.
enum HookProbe: Sendable {
    case codex(String)
    case claude(String)
    case stdio

    func discover(process: Process, input: FileHandle, output: FileHandle, deadline: ContinuousClock.Instant)
        async throws -> Data
    {
        _ = fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1)
        defer { try? input.close() }
        func send(_ object: [String: Any]) throws {
            try input.write(contentsOf: JSONSerialization.data(withJSONObject: object) + [10])
        }
        let info = ["name": "rocket", "version": "1"]
        switch self {
        case .codex:
            try send(["id": 1, "method": "initialize", "params": ["clientInfo": info]])
        case .claude:
            try send(["type": "control_request", "request_id": "1", "request": ["subtype": "initialize"]])
        case .stdio:
            try send([
                "id": 1, "jsonrpc": "2.0", "method": "initialize",
                "params": [
                    "clientInfo": info, "protocolVersion": "2025-06-18", "capabilities": [:] as [String: String],
                ],
            ])
        }
        var pages = ToolPages()
        var buffer = Data()
        var nextPoll = ContinuousClock.now
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if case .claude = self, ContinuousClock.now >= nextPoll {
                try send(["type": "control_request", "request_id": "2", "request": ["subtype": "mcp_status"]])
                nextPoll = ContinuousClock.now.advanced(by: .milliseconds(300))
            }
            if let chunk = try output.read(upToCount: 64 * 1024), !chunk.isEmpty {
                buffer.append(chunk)
                guard try output.offset() < 8_000_000 else { throw HookServerError() }
            } else {
                guard process.isRunning else { throw HookServerError() }
                try await Task.sleep(for: .milliseconds(50))
                continue
            }
            while let end = buffer.firstIndex(of: 10) {
                let line = buffer[..<end]
                buffer.removeSubrange(...end)
                guard let row = try JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                let result = row["result"] as? [String: Any]
                switch self {
                case .codex(let name):
                    if row["id"] as? Int == 1, result != nil {
                        try send(["method": "initialized"])
                        try send(["id": 2, "method": "mcpServerStatus/list", "params": ["serverName": name]])
                    } else if row["id"] as? Int == 2 {
                        guard let servers = result?["data"] as? [[String: Any]], servers.count == 1,
                            servers[0]["name"] as? String == name, let tools = servers[0]["tools"] as? [String: Any]
                        else { throw HookServerError() }
                        return try JSONSerialization.data(withJSONObject: Array(tools.values))
                    }
                case .claude(let name):
                    guard let response = row["response"] as? [String: Any], response["request_id"] as? String == "2",
                        let status = response["response"] as? [String: Any],
                        let servers = status["mcpServers"] as? [[String: Any]],
                        let server = servers.first(where: { $0["name"] as? String == name }),
                        server["status"] as? String != "pending"
                    else { continue }
                    guard server["status"] as? String == "connected", let tools = server["tools"] as? [Any] else {
                        throw HookServerError()
                    }
                    return try JSONSerialization.data(withJSONObject: tools)
                case .stdio:
                    guard let id = row["id"] as? Int, let result else { continue }
                    if id == 1 {
                        try send(["jsonrpc": "2.0", "method": "notifications/initialized"])
                    } else if id == pages.requestID {
                        let page = try JSONDecoder().decode(
                            ToolPages.Page.self, from: JSONSerialization.data(withJSONObject: result))
                        if try pages.append(page) { return try JSONEncoder().encode(pages.tools) }
                    } else {
                        continue
                    }
                    try send(["jsonrpc": "2.0", "id": pages.requestID, "method": "tools/list", "params": pages.params])
                }
            }
        }
        throw HookServerError()
    }
}

extension MCPProcess {
    /// agy mcp list reports transports but omits tool annotations. Ask the selected
    /// server directly. Never open an OAuth store or guess based on a tool name.
    private func antigravityTools(_ data: Data, workspace: URL) async throws -> [HookTool] {
        struct Entry: Decodable {
            let command: String?, args: [String]?, env: [String: String]?, cwd: String?
            let serverUrl: URL?, url: URL?, headers: [String: String]?
            let enabledTools: [String]?, disabledTools: [String]?
        }
        let entry = try JSONDecoder().decode(Entry.self, from: data)
        let tools: [HookTool]
        if let command = entry.command {
            var child = self
            child.environment.merge(entry.env ?? [:]) { _, new in new }
            let result = try await child.run(
                "/usr/bin/env", ["--", command] + (entry.args ?? []),
                directory: entry.cwd.map { URL(fileURLWithPath: $0) } ?? workspace, probe: .stdio)
            tools = try JSONDecoder().decode([HookTool].self, from: result)
        } else if let url = entry.serverUrl ?? entry.url {
            tools = try await HTTPToolCatalog().list(url, headers: entry.headers ?? [:])
        } else {
            throw HookServerError()
        }
        return tools.filter { tool in
            (entry.enabledTools?.contains(tool.name) ?? true) && entry.disabledTools?.contains(tool.name) != true
        }
    }
}

private struct ToolPages {
    struct Page: Decodable {
        let tools: [HookTool]?
        let nextCursor: String?
        let protocolVersion: String?
    }

    private(set) var tools = [HookTool]()
    private var cursors = Set<String>()
    private(set) var params = [String: String]()
    var requestID: Int { cursors.count + 2 }

    mutating func append(_ page: Page) throws -> Bool {
        guard let batch = page.tools else { throw HookServerError() }
        tools += batch
        guard let cursor = page.nextCursor else { return true }
        guard cursors.count < 32, cursor.utf8.count < 2048, cursors.insert(cursor).inserted else {
            throw HookServerError()
        }
        params["cursor"] = cursor
        return false
    }
}

private final class HTTPToolCatalog: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func list(_ url: URL, headers: [String: String]) async throws -> [HookTool] {
        guard ["http", "https"].contains(url.scheme) else { throw HookServerError() }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.allHTTPHeaderFields = headers
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        struct Response: Decodable {
            let id: Int
            let result: ToolPages.Page
        }
        var remaining = 8_000_000
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        func send(_ method: String, id: Int?, params: [String: Any] = [:]) async throws -> ToolPages.Page? {
            guard ContinuousClock.now < deadline else { throw HookServerError() }
            var body: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
            body["id"] = id
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw HookServerError()
            }
            guard let id else { return nil }
            if let token = http.value(forHTTPHeaderField: "Mcp-Session-Id") {
                request.setValue(token, forHTTPHeaderField: "Mcp-Session-Id")
            }
            var data = Data()
            let events = response.mimeType == "text/event-stream"
            var line = Data()
            for try await byte in bytes {
                remaining -= 1
                guard remaining >= 0 else { throw HookServerError() }
                if !events {
                    data.append(byte)
                    continue
                }
                if byte != 10 {
                    line.append(byte)
                    continue
                }
                if line.last == 13 { line.removeLast() }
                if line.isEmpty {
                    if let row = try? JSONDecoder().decode(Response.self, from: data), row.id == id {
                        return row.result
                    }
                    data.removeAll()
                } else if line.starts(with: "data:".utf8) {
                    data.append(line.dropFirst(5))
                    data.append(10)
                }
                line.removeAll()
            }
            let row = try JSONDecoder().decode(Response.self, from: data)
            guard row.id == id else { throw HookServerError() }
            return row.result
        }
        guard
            let version = try await send(
                "initialize", id: 1,
                params: [
                    "protocolVersion": "2025-06-18", "clientInfo": ["name": "rocket", "version": "1"],
                    "capabilities": [:] as [String: String],
                ])?.protocolVersion
        else { throw HookServerError() }
        request.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version")
        _ = try await send("notifications/initialized", id: nil)
        var pages = ToolPages()
        while let page = try await send("tools/list", id: pages.requestID, params: pages.params) {
            if try pages.append(page) { return pages.tools }
        }
        throw HookServerError()
    }
}
