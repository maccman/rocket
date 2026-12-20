import Foundation

/// All client formats launch the bundled helper directly, including when the app path has spaces.
package struct MCPConfiguration: Sendable {
    package let command: String
    package init(command: String) { self.command = command }

    private struct Server: Codable {
        let command: String
        let args: [String]
        var name: String?
        var type: String?
    }

    private var server: Server { Server(command: command, args: ["mcp"]) }

    package func json() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(["mcpServers": ["rocket": server]]), as: UTF8.self)
    }

    package func toml() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let literal = String(decoding: try encoder.encode(command), as: UTF8.self)
        return """
            [mcp_servers.rocket]
            command = \(literal)
            args = ["mcp"]
            """
    }

    package enum Editor { case cursor, vsCode }

    package func installURL(for editor: Editor) throws -> URL {
        var entry = server
        let prefix: String
        let value: String
        switch editor {
        case .cursor:
            prefix = "cursor://anysphere.cursor-deeplink/mcp/install?name=rocket&config="
            value = try JSONEncoder().encode(entry).base64EncodedString()
        case .vsCode:
            entry.name = "rocket"
            entry.type = "stdio"
            prefix = "vscode:mcp/install?"
            value = String(decoding: try JSONEncoder().encode(entry), as: UTF8.self)
        }
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let encoded = value.addingPercentEncoding(withAllowedCharacters: safe),
            let url = URL(string: prefix + encoded)
        else { throw Problem("Couldn’t create the installation link. Try manual setup.") }
        return url
    }

    package enum Registration: Equatable, Sendable {
        case missing, daybreakOnly, current
        case moved(String)
        case conflict

        package var missingRocket: Bool { self == .missing || self == .daybreakOnly }
    }

    /// Anything more than a plain Rocket stdio entry belongs to the user. Never replace it.
    package func registration(_ value: Any) -> Registration {
        guard let entry = value as? [String: Any],
            Set(entry.keys).isSubset(of: ["command", "args", "type", "env", "env_vars", "cwd"]),
            (entry["type"] ?? "stdio") as? String == "stdio",
            entry["args"] as? [String] == server.args,
            let path = entry["command"] as? String, path.hasPrefix("/"),
            entry["cwd"] == nil || entry["cwd"] is NSNull,
            entry["env"] == nil || entry["env"] is NSNull || (entry["env"] as? [String: Any])?.isEmpty == true,
            entry["env_vars"] == nil || (entry["env_vars"] as? [String]) == []
        else { return .conflict }
        if path == command { return .current }
        return path.hasSuffix(".app/Contents/Resources/rocket") ? .moved(path) : .conflict
    }
}
