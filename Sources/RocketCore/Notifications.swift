import Foundation

extension Item {
    /// The thread may be unread because of a much older message. Check the
    /// delivery itself before putting anything in macOS Notification Center.
    package var mailNotificationSubject: String? {
        guard source == .gmail, !sample, confirmedArrival == true, inInbox, unread,
            let post = posts.last, !post.mine, post.id == revision, let mail = post.mail,
            mail.hints?.inbox == true, mail.hints?.unread == true
        else { return nil }
        let subject = title.singleLine
        if mail.hasPasscodeHeader == true || MailRoute.accessCode.matches(subject) { return "New message" }
        return String(subject.prefix(180))
    }
}

package enum RunStatus: String, Codable, Sendable {
    case success, failure
}

package enum ReportAttention: String, Codable, Sendable {
    case fyi, action
}

/// A local, text-only envelope. The producer cannot set a reply destination, a link or a command.
package struct AgentNotice: Codable, Sendable {
    package static let wake = Notification.Name("app.rocket.reportsChanged")
    static let limit = 1_000_000
    let source: Source
    let agent: String
    let thread: String?
    let event: String
    let title: String
    let body: String
    let date: Date
    var status: RunStatus?
    var attention: ReportAttention?

    package static let help = """
        rocket mcp    Serve MCP over stdio. Enable access in Settings → Agents.
        rocket notify "Title" ["Message"] [options]
        rocket notify --title "Title" --body "Message" [options]

        --agent NAME     Sender shown in the inbox (e.g. "Build monitor")
        --source SOURCE  claude, codex, or local (default)
        --thread KEY     Group successive runs from this agent
        --attention TYPE fyi (All) or action (Needs you). Omit to allow automatic triage.
        --status STATUS  success or failure for checks with --thread, instead of --attention
        --id KEY         Ignore retries of this event in that thread

        Omit the message to read UTF-8 text on stdin. A successful exit means queued.
        Example: rocket notify "CI failed" "Two tests failed" --agent CI --thread main --status failure
        """

    package static func parse(_ args: [String], input: () throws -> Data) throws -> Self {
        var options = [String: String]()
        var positional = [String]()
        var rest = args.dropFirst()
        guard args.first == "notify" else { throw Problem(help) }
        while let key = rest.popFirst() {
            if key == "--" {
                positional.append(contentsOf: rest)
                break
            }
            if key.hasPrefix("-") {
                guard
                    ["--source", "--agent", "--thread", "--id", "--status", "--attention", "--title", "--body"]
                        .contains(key),
                    options[key] == nil, let value = rest.popFirst(), !value.hasPrefix("--")
                else { throw Problem("Unknown, repeated or incomplete option \(key).\n\(help)") }
                options[key] = value
            } else {
                positional.append(key)
            }
        }
        if options["--attention"] != nil && options["--status"] != nil {
            throw Problem("Choose either --attention for a report or --status for a recurring check.")
        }
        let attention = options["--attention"].flatMap(ReportAttention.init(rawValue:))
        if options["--attention"] != nil && attention == nil {
            throw Problem("Use --attention fyi or action.")
        }
        var fields = positional[...]
        guard let title = options["--title"] ?? fields.popFirst() else { throw Problem(help) }
        var body = options["--body"] ?? fields.popFirst()
        guard fields.isEmpty else { throw Problem(help) }
        if body == nil {
            let data = try input()
            guard data.count <= limit, let text = String(data: data, encoding: .utf8) else {
                throw Problem("Provide UTF-8 text under 1 MB.")
            }
            body = text
        }
        let known: [String: Source] = ["claude": .claude, "codex": .codex, "local": .local]
        let agent = options["--agent"]?.trimmed
        var source = agent.flatMap { known[$0.lowercased()] } ?? .local
        if let label = options["--source"] {
            guard let value = known[label.lowercased()] else { throw Problem("Use --source claude, codex or local.") }
            source = value
        }
        let sender = agent ?? (source == .local ? "Local agent" : source.rawValue)
        var notice = Self(
            source: source, agent: sender, thread: options["--thread"],
            event: options["--id"] ?? UUID().uuidString, title: title, body: body ?? "", date: Date(),
            attention: attention)
        if let status = options["--status"] {
            guard let result = RunStatus(rawValue: status), notice.thread != nil else {
                throw Problem("Use --status success or failure with a stable --thread key.")
            }
            notice.status = result
        }
        try notice.validate()
        return notice
    }

    func validate() throws {
        func line(_ text: String, _ max: Int) -> Bool {
            !text.trimmed.isEmpty && text.count <= max
                && text.rangeOfCharacter(from: .newlines.union(.controlCharacters)) == nil
        }
        guard source.agent, status == nil || (thread != nil && attention == nil), line(agent, 80), line(title, 180),
            line(event, 200),
            thread.map({ line($0, 200) }) ?? true, !body.trimmed.isEmpty, !body.contains("\0")
        else {
            throw Problem(
                "Use a one-line agent (80 characters), title (180), optional keys (200) and a nonempty message.")
        }
    }

    @discardableResult
    package func enqueue(in root: URL) throws -> URL {
        try validate()
        let data = try JSONEncoder().encode(self)
        guard data.count <= Self.limit else { throw Problem("The encoded notification must be under 1 MB.") }
        let folder = root.appendingPathComponent("Reports", isDirectory: true)
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw Problem("The reports folder must be a directory on this Mac.")
        }
        let file = folder.appendingPathComponent("notice-\(UUID().uuidString).json")
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return file
    }

    package func item() throws -> Item {
        try validate()
        func key(_ parts: [String]) -> String {
            // The fields cannot contain NUL, so a separator cannot change their boundaries.
            Data(parts.joined(separator: "\0").utf8).sha256Hex
        }
        let scope = [source.rawValue, agent.lowercased()]
        let topic = key(scope + (thread.map { ["thread", $0] } ?? ["single", event]))
        let revision = key([topic, event])
        var post = Post(agent, body.trimmed, at: date, id: revision)
        post.subject = title.trimmed
        var item = Item(
            id: "notification:\(topic)", source: source, sender: agent, title: title.trimmed,
            context: thread == nil ? "" : "Recurring", posts: [post], destination: .agent, revision: revision)
        item.reportStatus = status
        item.reportAttention = attention
        item.changesOnly = status == nil ? nil : true
        switch status {
        case .failure:
            item.priority = 4
            item.reason = "Check failed"
        case .success:
            item.priority = 1
            item.bucket = .inbox
            item.reason = "Check passed"
        case nil:
            if attention == .fyi {
                item.priority = 2
                item.bucket = .inbox
                item.reason = "For your information"
            } else {
                item.priority = 3
                item.reason = attention == .action ? "Action requested" : "Local notification"
            }
        }
        return item
    }
}

extension Inbox {
    package var unreadNotifications: Int {
        guard preferences.showAgentNotifications != false else { return 0 }
        return items.lazy.filter { $0.isNotification && $0.unread && $0.inInbox }.count
    }

    /// Accept each event once, even when the same files are retried after a failed save.
    @discardableResult
    package mutating func receive(_ incoming: [Item]) -> Int {
        var changed = Set<String>()
        return receive(incoming, changed: &changed)
    }

    package mutating func receive(_ incoming: [Item], changed: inout Set<String>) -> Int {
        guard !incoming.isEmpty else { return 0 }
        // A one-off notice only needs a single lookup. Index the inbox once for a batch.
        var positions = incoming.count > 1 ? itemPositions : [:]
        var count = 0
        for next in incoming.sorted(by: { $0.date < $1.date }) {
            guard next.isNotification, let post = next.posts.first else { continue }
            let existing = incoming.count == 1 ? items.firstIndex(where: { $0.id == next.id }) : positions[next.id]
            if let existing {
                guard !next.id.hasPrefix("report:"), !items[existing].posts.contains(where: { $0.id == post.id })
                else { continue }
            }
            count += 1
            let i = existing ?? items.count
            if existing == nil {
                positions[next.id] = i
                items.append(next)
            } else if !items[i].recordNotice(next, post: post) {
                continue
            }
            changed.insert(next.id)
            if !rules.isEmpty, items[i].inInbox, rules.contains(where: { $0.matches(items[i]) }) {
                Triage.sort(&items[i], rules: rules)
            }
        }
        return count
    }
}

extension Item {
    /// Store late and repeated checks in history, without treating them as new alerts.
    fileprivate mutating func recordNotice(_ next: Item, post: Post) -> Bool {
        let newestCheck = posts.last(where: { $0.subject != nil })?.date ?? .distantPast
        let outOfOrder = post.date < date
        posts.append(post)
        if outOfOrder { posts.sort { $0.date < $1.date } }
        guard post.date >= newestCheck else { return false }

        let previous = reportStatus
        reportStatus = next.reportStatus
        reportAttention = next.reportAttention
        revision = next.revision
        title = next.title
        if reportStatus != nil {
            if changesOnly == nil { changesOnly = true }
            if changesOnly == true && previous == reportStatus { return false }
        }
        decision = nil
        priority = next.priority
        if bucket != .later && bucket != .hidden {
            bucket = next.bucket
            reason = previous == .failure && reportStatus == .success ? "Check recovered" : next.reason
        }
        unread = true
        return true
    }
}
