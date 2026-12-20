import Foundation
import Testing

@testable import Rocket
@testable import RocketCore

private final class HookFixture {
    let folder: URL
    let cli: URL
    let box = Mailbox(email: "support@example.org", cursor: "1")

    @MainActor init(_ model: Model, agent: MessageHook.Harness, script: String) throws {
        folder = model.store.url.deletingLastPathComponent()
        cli = folder.appendingPathComponent("test harness")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try script.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        let binary = Bundle(for: HookFixture.self).bundleURL.deletingLastPathComponent().appendingPathComponent(
            "Rocket")
        model.messageHooks.installer = MCPInstaller(config: .init(command: binary.path), process: .init(home: folder))
        model.db = Inbox()
        model.db.mailboxes = [box]
        model.db.preferences.mcpAccess = [box.id.key: .update]
        model.db.preferences.setHookPath(cli.path, for: agent)
        model.db.preferences.messageHooks = [
            box.id.key: MessageHook(agent: agent, instructions: "Use my billing skill.")
        ]
        model.configureMCP()
    }

    @MainActor func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !condition() {
            guard ContinuousClock.now < deadline else { throw Problem("Fixture timed out.") }
            try await Task.sleep(for: .milliseconds(25))
        }
    }
}

// Stand in for the model provider but use the real Rocket stdio helper, socket and writer.
private let harness = #"""
    #!/usr/bin/python3
    import json, os, pathlib, re, subprocess, sys
    home = pathlib.Path(__file__).parent
    args = sys.argv[1:]
    prompt = sys.stdin.read()
    if args == ["features", "list"]:
        print("host_skills_read   under development  false")
        sys.exit(0)
    if args[0] == "exec":
        assert "host_skills_read" in args
        assert "--ignore-user-config" in args and "read-only" in args and args[-1] == "-"
        def config(key):
            prefix = "mcp_servers.rocket_incoming." + key + "="
            return json.loads(next(a[len(prefix):] for a in args if a.startswith(prefix)))
        server = {"command": config("command"), "args": config("args")}
    elif args[0] == "-p":
        assert "--strict-mcp-config" in args and "dontAsk" in args
        assert "Skill" in args and args[args.index("--setting-sources")+1] == "user"
        server = json.loads(args[args.index("--mcp-config")+1])["mcpServers"]["rocket_incoming"]
    else:
        assert "--sandbox" in args and "--input-format" in args
        prompt = json.loads(prompt)["message"]["content"]
        server = json.load(open(".agents/mcp_config.json"))["mcpServers"]["rocket_incoming"]
    assert "Use my billing skill." in prompt and "read_conversation" in prompt
    assert "reply_as.email" in prompt and "reply_as.name" in prompt and "reply_to_message" in prompt
    assert "sign-off" in prompt and "unsigned" in prompt
    assert "writing_preferences" in prompt and "style_examples" in prompt
    private = ["Invoice", "Anna", "Jamie Lee", "example.org", "same-message", "check the invoice", "No sign-off."]
    assert not any(s in prompt + repr(args) for s in private)
    assert server["args"][:2] == ["mcp", "--new-message"]
    with (home / "invocations").open("a") as log:
        print(server["args"][2], file=log)
    proc = subprocess.Popen([server["command"], "--rocket-cli", *server["args"]],
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    def rpc(method, params):
        request = {"jsonrpc":"2.0", "id":1, "method":method, "params":params}
        if method.startswith("notifications/"):
            del request["id"]
        print(json.dumps(request), file=proc.stdin, flush=True)
        if "id" in request:
            return json.loads(proc.stdout.readline())["result"]
    rpc("initialize", {"protocolVersion":"2025-11-25"})
    rpc("notifications/initialized", {})
    tools = {t["name"]: t["inputSchema"] for t in rpc("tools/list", {})["tools"]}
    assert set(tools) == {"read_conversation", "update_conversation"}
    assert tools["read_conversation"]["required"] == ["conversation"]
    assert set(tools["update_conversation"]["properties"]) == {"conversation","version","note","suggested_reply"}
    def call(name, **arguments):
        return rpc("tools/call", {"name":name,"arguments":arguments})
    refs = re.findall(r"\bC\d+\b", prompt.splitlines()[0])
    assert 1 <= len(refs) <= 10 and refs == [f"C{i+1}" for i in range(len(refs))]
    assert call("read_conversation")["isError"]
    assert call("read_conversation", conversation="C1", id="same")["isError"]
    assert call("read_conversation", conversation=f"C{len(refs)+1}")["isError"]
    early = call("update_conversation", conversation="C1", version="unread", note="bad")
    assert early["isError"] and "Read this conversation" in early["content"][0]["text"]
    rows = []
    for ref in refs:
        row = call("read_conversation", conversation=ref)["structuredContent"]
        assert row["can_suggest"] and row["messages"][-1]["text"] == "Please check the invoice."
        if row["subject"] == "Next invoice":
            assert row["reply_as"] == {"email":"support@example.org"}
        elif row["subject"] == "Invoice":
            assert row["reply_as"] == {"email":"support@example.org"}
            assert row["writing_preferences"] == "No sign-off."
            assert row["style_examples"] == ["All sorted, Anna."]
        else:
            email = row["subject"].split()[1]
            expected = {"email":email}
            if email == "support@example.org":
                expected["name"] = "Jamie Lee"
            assert row["reply_as"] == expected
            assert "style_examples" not in row and "writing_preferences" not in row
        rows.append(row)
    for forbidden in [{"archive":True}, {"add_tag":"bad"}, {"account":"samples"}, {"operation_id":"evil"}]:
        assert call("update_conversation", conversation="C1", version=rows[0]["version"], note="bad", **forbidden)["isError"]
    assert call("update_conversation", conversation="C1", version="stale", note="bad")["isError"]
    if len(refs) > 1:
        assert call("update_conversation", conversation="C2", version=rows[0]["version"], note="bad")["isError"]
    for ref, row in reversed(list(zip(refs, rows))):
        for expected in ["applied", "already_applied"]:
            result = call("update_conversation", conversation=ref, version=row["version"],
                          note="Check " + row["subject"], suggested_reply="Thanks for " + row["subject"])
            assert result["structuredContent"]["status"] == expected
    proc.stdin.close()
    assert proc.wait(timeout=5) == 0
    with (home / "batches").open("a") as log:
        print(json.dumps([row["id"] for row in rows]), file=log)
    (home / "done").touch()
    """#

@Test @MainActor func newMessageHookRunsOnceViaScopedMCP() async throws {
    for agent in MessageHook.Harness.allCases {
        try await withInbox { m in
            let fixture = try HookFixture(m, agent: agent, script: harness)
            let box = fixture.box
            let other = Mailbox(email: "private@example.org", cursor: "1")
            m.db.mailboxes.append(other)
            m.db.preferences.mcpAccess?[other.id.key] = .update
            m.db.preferences.voice = "No sign-off."
            m.db.preferences.learnVoice = true
            var earlier = customer(box, thread: "earlier")
            var draft = try MailDraft(reply: earlier, from: box.email, all: false)
            draft.text = "All sorted, Anna."
            earlier.posts.append(try draft.outgoingPost())
            m.db.items = [earlier]
            let mail = customer(box)
            m.merge([mail], arrivals: [], initial: true)
            m.merge([mail], arrivals: [])
            #expect(m.messageHooks.status.isEmpty)
            m.edit(mail.id) {
                $0.decision = InboxDecision(
                    attention: .information, category: .other, confidence: 1, categoryConfidence: 1)
            }
            m.merge([mail, customer(other)], arrivals: [mail.id, customer(other).id])
            m.merge([mail], arrivals: [mail.id])
            try await fixture.waitFor {
                guard let status = m.messageHooks.status[box.id.key] else { return false }
                return !status.contains("reviewing")
            }
            try #require(m.messageHooks.status[box.id.key] == "Last message reviewed.", "\(agent)")
            #expect(FileManager.default.fileExists(atPath: fixture.folder.appendingPathComponent("done").path))
            let stored = try Persistence(url: m.store.url).load()
            let thread = try #require(stored.items.first { $0.id == mail.id })
            #expect(thread.notes.map(\.text) == ["Check Invoice"])
            let conversation = stored.conversation(for: thread)
            let audience = try #require(conversation.latestReply)
            let reply = InlineReply(model: m, conversation: conversation, mode: audience)
            #expect(reply.proposal?.text == "Thanks for Invoice")
            #expect(reply.initialText == "Thanks for Invoice")
            #expect(thread.text(for: audience).isEmpty && thread.draft.isEmpty && stored.drafts.isEmpty)
            #expect(m.jobs.isEmpty && m.pendingSend == nil)
            #expect(m.lookup(customer(other).id)?.notes.isEmpty == true)
            m.db = stored
            m.merge([mail], arrivals: [mail.id])
            let runs = try String(contentsOf: fixture.folder.appendingPathComponent("invocations"), encoding: .utf8)
                .split(separator: "\n")
            #expect(runs.count == 1)
            let token = try #require(runs.first.flatMap { UUID(uuidString: String($0)) })
            #expect(throws: Problem.self) {
                try MCPBridge.request(Data("{}".utf8), folder: MCPBridge.endpoint(for: token))
            }
        }
    }
}

@Test @MainActor func newMessageHookRejectsUnconfirmedSentPrivateOrSensitiveMail() async throws {
    try await withInbox { m in
        let fixture = try HookFixture(m, agent: .codex, script: "#!/bin/sh\nexit 1")
        let box = fixture.box
        var sent = customer(box, thread: "sent")
        sent.posts[0].mine = true
        var otp = customer(box, thread: "otp")
        otp.posts[0].mail?.hasPasscodeHeader = true
        var unclear = customer(box, thread: "unclear")
        unclear.posts[0].mail?.uncertainAudience = true
        var team = customer(box, thread: "team")
        team.posts[0].mail?.teamReference = "internal"
        var code = customer(box, thread: "code")
        code.posts[0].text = "Your verification code is 123456."
        let incoming = [sent, otp, unclear, team, code]
        m.merge(incoming, arrivals: Set(incoming.map(\.id)))
        let listed = customer(box, thread: "history")
        m.merge([listed], arrivals: [], initial: true)
        m.merge([listed])
        for item in m.db.items {
            #expect(m.db.newMessage(for: item, index: m.conversations) == nil, "\(item.id)")
        }
        m.db.preferences.messageHooks = nil
        let mail = customer(box)
        m.merge([mail], arrivals: [mail.id])
        let current = try #require(m.lookup(mail.id))
        #expect(m.db.newMessage(for: current, index: m.conversations) == nil)
        let config = [box.id.key: MessageHook(agent: .codex)]
        m.db.preferences.messageHooks = config
        #expect(m.db.newMessage(for: current, index: m.conversations) != nil)
        m.db.setPaused(true, for: box.id)
        #expect(m.db.newMessage(for: current, index: m.conversations) == nil)
        m.db.setPaused(false, for: box.id)
        m.db.preferences.mcpAccess?[box.id.key] = .read
        #expect(m.db.preferences.messageHooks?[box.id.key] == nil)
        m.db.preferences.mcpAccess?[box.id.key] = .update
        m.db.preferences.messageHooks = config
        m.db.preferences.setPath("/changed", for: .codex)
        #expect(m.db.preferences.messageHooks?[box.id.key] == nil)
        m.db.preferences.messageHooks = config
        m.db.removeConnection(box.id)
        #expect(m.db.preferences.messageHooks?[box.id.key] == nil)
    }
}

@Test @MainActor func newMessageHookCancelsSupersededAndRevokedRuns() async throws {
    try await withInbox { m in
        let script = """
            #!/bin/sh
            printf '%s\\n' "$@" >> "$HOME/args"
            exec /bin/sleep 60
            """
        let fixture = try HookFixture(m, agent: .claude, script: script)
        let box = fixture.box
        m.db.rules = [Rule(.gmail, sender: "anna@pine.example", bucket: .needs, mailAccount: box.email)]
        let first = customer(box)
        let peer = customer(box, thread: "peer", title: "Second invoice")
        m.merge([first, peer], arrivals: [first.id, peer.id])
        #expect(m.jobs.isEmpty)
        func tokens() -> [UUID] {
            let args = try? String(contentsOf: fixture.folder.appendingPathComponent("args"), encoding: .utf8)
            return (args ?? "").split(separator: "\n").compactMap { line in
                guard let servers = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                    let configs = servers["mcpServers"] as? [String: [String: Any]],
                    let argv = configs["rocket_incoming"]?["args"] as? [String], let last = argv.last
                else { return nil }
                return UUID(uuidString: last)
            }
        }
        @concurrent func read(_ token: UUID, _ ref: String = "C1") async throws -> String {
            let data = try MCPBridge.request(
                Data(#"{"name":"read_conversation","arguments":{"conversation":"\#(ref)"}}"#.utf8),
                folder: MCPBridge.endpoint(for: token))
            return String(decoding: data, as: UTF8.self)
        }
        try await fixture.waitFor { tokens().count == 1 }
        let token = try #require(tokens().first)
        #expect(try await read(token).contains("same-message"))
        var reply = first
        reply.posts[0].id = "another-message"
        reply.revision = "another-message"
        m.merge([reply], arrivals: [reply.id])
        await #expect(throws: Problem.self) { try await read(token) }
        #expect(try await read(token, "C2").contains("Second invoice"))
        #expect(tokens().count == 1)
        // A subsequent sync replaces the queued revision before the agent ever sees it.
        reply.posts[0].id = "latest-message"
        reply.revision = "latest-message"
        m.merge([reply], arrivals: [reply.id])
        // The run only ends once the last remaining conversation is superseded.
        var sent = peer
        sent.posts[0].mine = true
        sent.posts[0].id = "sent"
        sent.revision = "sent"
        m.merge([sent], arrivals: [sent.id])
        await #expect(throws: Problem.self) { try await read(token, "C2") }
        try await fixture.waitFor { tokens().count == 2 }
        let second = try #require(tokens().last)
        #expect(try await read(second).contains("latest-message"))
        let queued = customer(box, thread: "waiting")
        m.merge([queued], arrivals: [queued.id])
        m.db.preferences.mcpAccess = nil
        await #expect(throws: Problem.self) { try await read(second) }
        #expect(m.messageHooks.status.isEmpty)
        #expect(m.pendingSend == nil && m.jobs.isEmpty && tokens().count == 2)
    }
}

@Test @MainActor func newMessageHookReportsBlockedServerAndRecoversOnNextDelivery() async throws {
    try await withInbox { m in
        let fixture = try HookFixture(m, agent: .claude, script: harness)
        let account = fixture.box.id.key
        m.db.preferences.messageHooks?[account]?.servers = ["missing": .init(fingerprint: "removed")]
        let first = customer(fixture.box)
        m.merge([first], arrivals: [first.id])
        try await fixture.waitFor { m.messageHooks.serverFailures[account] != nil }
        #expect(m.messageHooks.status[account] == nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.folder.appendingPathComponent("invocations").path))

        m.db.preferences.messageHooks?[account]?.servers = nil
        m.messageHooks.resetStatus(for: account)
        #expect(m.messageHooks.serverFailures[account] == nil)
        let second = customer(fixture.box, thread: "next", title: "Next invoice")
        m.merge([second], arrivals: [second.id])
        try await fixture.waitFor { m.messageHooks.status[account] == "Last message reviewed." }
        #expect(m.lookup(first.id)?.replyProposal == nil)
        #expect(m.lookup(second.id)?.replyProposal != nil)
        #expect(m.pendingSend == nil)
    }
}

@Test @MainActor func newMessageHookDiscardsFailedOutputAndContinuesQueue() async throws {
    try await withInbox { m in
        let script = """
            #!/bin/sh
            echo 'private diagnostic' >&2
            echo 'private response'
            if test ! -f "$HOME/first"; then touch "$HOME/first"; exit 1; fi
            touch "$HOME/second"
            """
        let fixture = try HookFixture(m, agent: .claude, script: script)
        let first = customer(fixture.box)
        let second = customer(fixture.box, thread: "second")
        m.merge([first], arrivals: [first.id])
        m.merge([second], arrivals: [second.id])
        try await fixture.waitFor { m.messageHooks.status[fixture.box.id.key]?.hasPrefix("No message read") == true }
        #expect(FileManager.default.fileExists(atPath: fixture.folder.appendingPathComponent("second").path))
        #expect(!m.messageHooks.status.values.contains(where: { $0.contains("private") }))
        #expect(m.db.items.allSatisfy { $0.notes.isEmpty && $0.replyProposal == nil })
        #expect(m.pendingSend == nil)
    }
}

@Test @MainActor func newMessageHookBatchesByMailboxAndSyncWithTenConversationLimit() async throws {
    try await withInbox { m in
        let fixture = try HookFixture(m, agent: .claude, script: harness)
        let box = fixture.box
        let other = Mailbox(email: "other@example.org", cursor: "1")
        m.db.mailboxes.append(other)
        m.db.preferences.mcpAccess?[other.id.key] = .update
        let hook = try #require(m.db.preferences.messageHooks?[box.id.key])
        m.db.preferences.messageHooks?[other.id.key] = hook
        // The other mailbox appears in this account's contacts but has no profile of its own.
        m.photos.refresh(
            account: box.email,
            credential: Credential(token: "test", scopes: [GoogleAccess.profile, GoogleAccess.contacts]),
            transport: Transport { request in
                if request.url?.lastPathComponent == "connections" {
                    return Data(
                        #"{"connections":[{"emailAddresses":[{"value":"other@example.org"}],"names":[{"displayName":"Taylor"}]}]}"#
                            .utf8)
                }
                return Data(#"{"names":[{"displayName":"Jamie Lee"}]}"#.utf8)
            })
        while m.photos.loading { await Task.yield() }
        #expect(m.photos.name(other.email) == "Taylor")

        func conversations(_ box: Mailbox, _ numbers: Range<Int>) -> [Item] {
            numbers.map { customer(box, thread: "thread-\($0)", title: "Invoice \(box.email) \($0)") }
        }
        let first = conversations(box, 0..<23)
        let parallel = conversations(other, 0..<4)
        let next = conversations(box, 23..<25)
        // Same Gmail IDs in both accounts, multiple revisions of one thread, and a second sync
        // queued before the first CLI starts. Nothing from the second sync can fill the partial batch.
        var earlier = first[0]
        earlier.revision = "earlier"
        earlier.posts[0].id = earlier.revision
        let incoming = [earlier] + parallel + first
        m.merge(incoming, arrivals: Set(incoming.map(\.id)))
        m.merge(next, arrivals: Set(next.map(\.id)))
        m.merge(next, arrivals: Set(next.map(\.id)))
        let log = fixture.folder.appendingPathComponent("batches")
        func batches() -> [[String]] {
            let contents = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            return contents.split(separator: "\n").compactMap {
                try? JSONDecoder().decode([String].self, from: Data($0.utf8))
            }
        }
        try await fixture.waitFor {
            batches().count >= 5 && m.messageHooks.status[box.id.key] == "Reviewed 2 of 2 conversations."
        }
        let runs = batches()
        #expect(runs.map(\.count).sorted() == [2, 3, 4, 10, 10])
        #expect(runs.last == next.map(\.id))
        #expect(runs.contains(parallel.map(\.id)))
        let primary = runs.dropLast().filter { $0.first?.hasPrefix(box.threadID("")) == true }
        #expect(primary.map(\.count) == [10, 10, 3])
        #expect(primary.flatMap { $0 } == first.map(\.id))
        for item in first + parallel + next {
            let saved = try #require(m.lookup(item.id))
            #expect(saved.notes.map(\.text) == ["Check " + item.title])
            #expect(saved.replyProposal?.text == "Thanks for " + item.title)
        }
        #expect(m.pendingSend == nil && m.db.drafts.isEmpty)
    }
}
