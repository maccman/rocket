import Foundation

/// A one-shot client of the same app endpoint as interactive MCP. No session or registration needed.
package enum InboxCLI {
    package static let help = """
        rocket accounts
        rocket inbox --account ACCOUNT [--cursor CURSOR]
        rocket read ID --account ACCOUNT [--before MESSAGE_ID]
        rocket update ID --account ACCOUNT --version VERSION --operation-id KEY [changes]
        rocket note ID TEXT --account ACCOUNT --version VERSION --operation-id KEY
        rocket suggest ID TEXT --account ACCOUNT --version VERSION --operation-id KEY
        rocket archive ID --account ACCOUNT --version VERSION --operation-id KEY
        rocket contacts list [--cursor HANDLE]
        rocket contacts search QUERY [--cursor HANDLE]
        rocket contacts upsert HANDLE --name NAME --email ADDRESS [--kind KIND] [--on-team true|false]
        rocket contacts upsert HANDLE --version VERSION [--name NAME] [--email ADDRESS] [--kind KIND] [--new-handle HANDLE] [--on-team true|false]
        rocket contacts delete HANDLE --version VERSION

        Inbox commands print JSON (--json is optional). Errors print plain text to stderr
        and exit nonzero. Keep the Rocket inbox window open.
        Use the exact account and conversation IDs. Inbox lists changes across folders,
        including Archive. Follow has_more with --cursor. Read returns the latest version.
        Combine changes with --add-tag TAG, --remove-tag TAG, --note TEXT,
        --suggested-reply TEXT or --archive. Archive and suggested replies are incompatible.
        Use - for one TEXT to read UTF-8 on stdin. Reuse the same key and changes on retry.
        Use a unique key of up to 128 letters, digits, dots, underscores, colons or hyphens,
        starting with a letter or digit. Notes accept 4000 UTF-8 bytes and replies 16000.
        Updates are local. Only a human can send.

        People uses the highest active mailbox access in Settings → Agents, excluding samples.
        Use the latest contact version from list or search to edit or delete.
        Kinds are Human (default), Agent, Role and Group. Groups cannot join the team.
        Use --on-team true or false to change membership for the email address.
        Changing the email does not transfer membership to the new address.
        """

    package static func request(_ args: [String], input: () throws -> Data) throws -> Data {
        let usage = Problem("Check the command and options with rocket --help.")
        guard let command = args.first else { throw usage }
        var rest = args.dropFirst()
        let tool: MCPTool
        switch command {
        case "accounts": tool = .listAccounts
        case "inbox": tool = .list
        case "read": tool = .read
        case "update", "note", "suggest", "archive": tool = .update
        case "contacts":
            switch rest.popFirst() {
            case "list": tool = .listContacts
            case "search": tool = .searchContacts
            case "upsert": tool = .upsertContact
            case "delete": tool = .deleteContact
            default: throw usage
            }
        default: throw usage
        }

        var fields = [String: Any]()
        var positional = [String]()
        var json = false
        let options =
            tool.required.filter { $0 != "id" } + (tool == .update && command != "update" ? [] : tool.optional)
        while let arg = rest.popFirst() {
            if arg == "--json" && !json {
                json = true
            } else if arg.hasPrefix("--") {
                guard let field = options.first(where: { "--" + $0.replacingOccurrences(of: "_", with: "-") == arg }),
                    fields[field] == nil
                else { throw usage }
                if field == "archive" {
                    fields[field] = true
                } else if field == "on_team" {
                    guard let value = rest.popFirst(), let flag = Bool(value) else { throw usage }
                    fields[field] = flag
                } else {
                    guard let value = rest.popFirst(), !value.hasPrefix("--") else { throw usage }
                    fields[field] = field == "kind" ? value.capitalized : value
                }
            } else {
                positional.append(arg)
            }
        }
        if tool.required.contains("id") {
            guard !positional.isEmpty else { throw Problem("Supply the conversation ID from rocket inbox.") }
            fields["id"] = positional.removeFirst()
        } else if command == "contacts", let key = tool.required.first, !positional.isEmpty {
            guard fields[key] == nil else { throw usage }
            fields[key] = positional.removeFirst()
        }
        switch command {
        case "archive": fields["archive"] = true
        case "note", "suggest":
            guard positional.count == 1 else { throw Problem("Supply text or use - to read it from stdin.") }
            fields[command == "note" ? "note" : "suggested_reply"] = positional.removeFirst()
        default: break
        }
        guard positional.isEmpty else { throw usage }
        for key in tool.required where fields[key] == nil {
            throw Problem("Missing --\(key.replacingOccurrences(of: "_", with: "-")). See rocket --help.")
        }
        let stdin = ["note", "suggested_reply"].filter { fields[$0] as? String == "-" }
        if let key = stdin.first {
            guard stdin.count == 1 else { throw Problem("Only one text field can use stdin.") }
            guard let text = try String(data: input(), encoding: .utf8) else { throw Problem("Expected UTF-8 text.") }
            fields[key] = text
        }
        let data = try JSONSerialization.data(withJSONObject: ["name": tool.rawValue, "arguments": fields])
        // Catch invalid combinations before connecting. The app independently validates every request.
        do {
            _ = try MCPCall(data)
        } catch {
            if command == "contacts" {
                throw Problem(
                    "Check contact fields. Create with --name and --email or edit with --version. See rocket contacts --help."
                )
            }
            throw Problem("Invalid values or combination of changes. See rocket --help.")
        }
        return data
    }
}
