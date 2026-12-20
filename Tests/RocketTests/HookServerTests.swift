import Foundation
import Testing

@testable import Rocket
@testable import RocketCore

private struct ServerFixture {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var cli: URL { home.appendingPathComponent("test agent") }
    var config: URL { home.appendingPathComponent("servers.json") }
    var installer: MCPInstaller { .init(config: .init(command: "/test/rocket"), process: .init(home: home)) }

    init() throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try Data(testCLI.utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        try configure()
    }

    func configure(command: String? = nil) throws {
        let command = command ?? cli.path
        let server: [String: Any] = [
            "command": command, "args": ["serve", "a'quote", "$HOME"],
            "env": ["API_KEY": "fixture-only"],
        ]
        let entries: [String: Any] = [
            "knowledge": server, "other": ["url": "https://example.invalid/mcp"],
            "rocket_incoming": server, "rocket": server, "bad*": server, "other__bad": server,
            "disabled": ["command": command, "disabled": true],
            "alias": ["command": "/test/rocket", "args": ["mcp"]],
        ]
        let data = try JSONSerialization.data(withJSONObject: ["mcpServers": entries])
        for path in ["servers.json", ".claude.json", ".gemini/config/mcp_config.json"] {
            let url = home.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
    }

    func hook(_ agent: MessageHook.Harness) async throws -> MessageHook {
        var hook = MessageHook(agent: agent)
        let available = try await installer.availableServers(agent, executable: cli.path)
        #expect(available.map(\.id) == ["knowledge", "other"])
        let server = try #require(available.first)
        hook.servers = [server.id: .init(fingerprint: server.fingerprint)]
        return hook
    }

    func run(_ hook: MessageHook) async throws {
        let batch = try #require(MessageBatch([NewMessage(account: "a", id: "1", revision: "1", hook: hook)]))
        try await installer.run(batch, executable: cli.path)
    }
}

// The client fixture never makes a model request. Check what the CLI actually gets,
// including the executable stdio launcher and the private JSON files before cleanup.
private let testCLI = #"""
    #!/usr/bin/python3
    import json, os, pathlib, subprocess, sys
    root = pathlib.Path(__file__).parent
    args = sys.argv[1:]
    entries = json.load(open(root / "servers.json"))["mcpServers"]
    names = ["lookup", "change", "unknown"]
    def tools(key):
        rows = [{"name":n} for n in names]
        if not (root / "unmarked").exists():
            rows[0]["annotations"] = {key:True}
        rows[1]["annotations"] = {key:False}
        return rows
    def send(value):
        print(json.dumps(value),flush=True)
    if args == ["mcp","list","--json"]:
        send([dict(name=n,enabled=not v.get("disabled",False),transport=v) for n,v in entries.items()])
    elif args == ["features","list"]:
        pass
    elif args[0] == "app-server":
        for line in sys.stdin:
            q = json.loads(line)
            if q.get("id")==1: send({"id":1,"result":{}})
            if q.get("id")==2:
                assert q["params"] == {"serverName":"knowledge"}
                if (root/"replace").exists():
                    entries["knowledge"]["command"]="/replacement"
                    (root/"servers.json").write_text(json.dumps({"mcpServers":entries}))
                send({"id":2,"result":{"data":[{"name":"knowledge","tools":{r["name"]:r for r in tools("readOnlyHint")}}]}})
    elif args[0] == "serve":
        assert args[1:]==["a'quote","$HOME"] and os.environ["API_KEY"]=="fixture-only"
        for line in sys.stdin:
            q=json.loads(line)
            if "id" in q:
                if q["method"]=="initialize":
                    result={}
                elif "cursor" in q["params"]:
                    assert q["params"]["cursor"]=="next"
                    result={"tools":tools("readOnlyHint")[:1]}
                else:
                    result={"tools":tools("readOnlyHint")[1:],"nextCursor":"next"}
                send({"id":q["id"],"result":result})
    elif "--input-format" in args and args[0]=="-p":
        assert list(json.load(open(args[args.index("--mcp-config")+1]))["mcpServers"])==["knowledge"]
        for line in sys.stdin:
            if json.loads(line)["request"]["subtype"]=="mcp_status":
                send({"response":{"request_id":"2","response":{"mcpServers":[{"name":"knowledge","status":"connected","tools":tools("readOnly")}]}}})
    else:
        prompt=sys.stdin.read()
        assert "knowledge" in prompt and "Base each reply only" not in prompt
        assert "fixture-only" not in repr(args)+prompt and "other" not in repr(args)
        expected=sorted(names) if (root/"all").exists() else ["lookup"]
        if args[0]=="exec":
            assert "--ignore-user-config" in args
            def value(key):
                prefix="mcp_servers.knowledge."+key+"="
                return json.loads(next(a[len(prefix):] for a in args if a.startswith(prefix)))
            assert value("enabled_tools")==expected
            subprocess.run([value("command")],input="",text=True,check=True)
        else:
            if args[0]=="-p":
                assert "--strict-mcp-config" in args and "dontAsk" in args
                allows=args[args.index("--allowedTools")+1].split(",")
                assert sorted(t.split("__")[-1] for t in allows if t.startswith("mcp__knowledge__"))==expected
                if len(expected)==1:
                    assert "mcp__knowledge__change" in args[args.index("--disallowedTools")+1]
                path=args[args.index("--mcp-config")+1]
            else:
                assert os.environ["HOME"]!=str(root)
                path=".agents/mcp_config.json"
                allows=json.loads(args[args.index("--settings")+1])["permissions"]["allow"]
                assert sorted(t[14:-1] for t in allows if t.startswith("mcp(knowledge/"))==expected
                assert json.load(open(path))["mcpServers"]["knowledge"]["enabledTools"]==expected
            assert set(json.load(open(path))["mcpServers"])=={"rocket_incoming","knowledge"}
        (root/"ran").write_text(os.getcwd())
    """#

@Test func hookServersOnlyExposeSelectedToolsAcrossAgents() async throws {
    for agent in MessageHook.Harness.allCases {
        let fixture = try ServerFixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        var hook = try await fixture.hook(agent)
        let encoded = try JSONEncoder().encode(hook)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("fixture-only"))
        #expect(try JSONDecoder().decode(MessageHook.self, from: encoded) == hook)
        #expect(hook.servers?["knowledge"]?.allTools == false)
        try await fixture.run(hook)
        let path = try String(contentsOf: fixture.home.appendingPathComponent("ran"), encoding: .utf8)
        #expect(!FileManager.default.fileExists(atPath: path))
        try Data().write(to: fixture.home.appendingPathComponent("all"))
        hook.servers?["knowledge"]?.allTools = true
        try await fixture.run(hook)
    }
}

@Test func hookServersRejectStaleOrEmptyGrantsWithoutLaunching() async throws {
    let legacy = try JSONDecoder().decode(
        MessageHook.self, from: Data(#"{"agent":"Codex","instructions":"help"}"#.utf8))
    #expect(legacy.servers == nil)
    let fixture = try ServerFixture()
    defer { try? FileManager.default.removeItem(at: fixture.home) }
    let hook = try await fixture.hook(.claude)
    let first = NewMessage(account: "a", id: "1", revision: "1", hook: hook)
    let second = NewMessage(account: "a", id: "2", revision: "1", hook: MessageHook(agent: .claude))
    #expect(MessageBatch([first, second]) == nil)
    try Data().write(to: fixture.home.appendingPathComponent("unmarked"))
    await #expect(throws: HookServerError.self) { try await fixture.run(hook) }
    try fixture.configure(command: "/replaced")
    await #expect(throws: HookServerError.self) { try await fixture.run(hook) }
    try FileManager.default.removeItem(at: fixture.home.appendingPathComponent(".claude.json"))
    await #expect(throws: HookServerError.self) { try await fixture.run(hook) }
    #expect(!FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent("ran").path))
}

@Test func hookServersCheckChangesBeforeSavingAndAllowRemovalOffline() async throws {
    let fixture = try ServerFixture()
    defer { try? FileManager.default.removeItem(at: fixture.home) }
    let hook = try await fixture.hook(.codex)
    let original = try #require(hook.servers)
    var proposed = original
    proposed["extra"] = .init(fingerprint: "first")
    #expect(hook.needsToolCheck(for: proposed, verified: nil))
    #expect(!hook.needsToolCheck(for: proposed, verified: proposed))
    var changed = proposed
    changed["extra"]?.allTools = true
    #expect(hook.needsToolCheck(for: changed, verified: proposed))
    changed["extra"] = .init(fingerprint: "replacement")
    #expect(hook.needsToolCheck(for: changed, verified: proposed))
    var saved = hook
    saved.servers = proposed
    #expect(!saved.needsToolCheck(for: original, verified: nil))
    #expect(!saved.needsToolCheck(for: [:], verified: nil))

    try Data().write(to: fixture.home.appendingPathComponent("unmarked"))
    do {
        _ = try await fixture.installer.checkTools(hook, executable: fixture.cli.path)
        Issue.record("A read-only selection with no permitted tools passed the setup check.")
    } catch let error as HookServerError {
        #expect(error.message.contains("knowledge"))
        #expect(error.message.contains("read-only"))
    }
    #expect(!FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent("ran").path))
}

@Test func hookServersKeepRemoteCredentialsOutOfCodexArguments() throws {
    let server = MCPInstaller.SelectedServer(
        name: "knowledge",
        data: Data(
            #"{"url":"https://example.invalid/mcp","http_headers":{"Authorization":"fictional-credential"}}"#.utf8),
        tools: ["lookup"], denied: ["write"])
    var env = [String: String]()
    let args = try server.codexArguments(in: FileManager.default.temporaryDirectory, environment: &env)
    #expect(env.values.contains("fictional-credential"))
    #expect(!args.joined().contains("fictional-credential"))
    #expect(args.contains(#"mcp_servers.knowledge.enabled_tools=["lookup"]"#))
    #expect(args.contains(#"mcp_servers.knowledge.url="https://example.invalid/mcp""#))
}

@Test func hookServersKeepMultipleSelectionsAndAgentRestrictionsSeparate() async throws {
    let fixture = try ServerFixture()
    defer { try? FileManager.default.removeItem(at: fixture.home) }
    var first = MessageHook(agent: .antigravity)
    let file = fixture.home.appendingPathComponent(".gemini/config/mcp_config.json")
    let base: [String: Any] = [
        "command": fixture.cli.path, "args": ["serve", "a'quote", "$HOME"], "env": ["API_KEY": "fixture-only"],
    ]
    var limited = base
    limited["disabledTools"] = ["unknown"]
    try JSONSerialization.data(withJSONObject: ["mcpServers": ["alpha": base, "beta": limited]]).write(to: file)
    let names = try await fixture.installer.availableServers(.antigravity, executable: fixture.cli.path)
    first.servers = Dictionary(
        uniqueKeysWithValues: names.map { ($0.id, .init(fingerprint: $0.fingerprint, allTools: $0.id == "beta")) })
    var second = first
    second.servers?["beta"] = nil
    let a = try await fixture.installer.checkTools(first, executable: fixture.cli.path)
    let b = try await fixture.installer.checkTools(second, executable: fixture.cli.path)
    #expect(a.map(\.name) == ["alpha", "beta"])
    #expect(a.map(\.tools) == [["lookup"], ["change", "lookup"]])
    #expect(b.map(\.name) == ["alpha"])
}

@Test func hookServersOnlyTrustTheAgentsReadOnlyAnnotation() throws {
    let data = Data(
        """
        [{"name":"read","annotations":{"readOnlyHint":true}},
        {"name":"query","annotations":{"readOnly":true}},
        {"name":"write","annotations":{"readOnlyHint":true,"destructiveHint":true}},
        {"name":"get_everything"}]
        """.utf8)
    let tools = try JSONDecoder().decode([HookTool].self, from: data)
    #expect(tools.filter { $0.readOnly(for: .codex) }.map(\.name) == ["read"])
    #expect(tools.filter { $0.readOnly(for: .claude) }.map(\.name) == ["query"])
    #expect(tools.filter { $0.readOnly(for: .antigravity) }.map(\.name) == ["read"])
}

@Test func hookServersRecheckCodexTransportAfterDiscovery() async throws {
    let fixture = try ServerFixture()
    defer { try? FileManager.default.removeItem(at: fixture.home) }
    let hook = try await fixture.hook(.codex)
    try Data().write(to: fixture.home.appendingPathComponent("replace"))
    await #expect(throws: HookServerError.self) { try await fixture.run(hook) }
    #expect(!FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent("ran").path))
}

@Test func hookServersValidateCredentialsBeforeReportingSuccess() async throws {
    let fixture = try ServerFixture()
    defer { try? FileManager.default.removeItem(at: fixture.home) }
    for data in [
        #"{"url":"https://example.invalid/mcp?token=secret"}"#,
        #"{"url":"https://example.invalid/mcp","bearer_token_env_var":"ROCKET_TEST_UNAVAILABLE_SECRET"}"#,
        #"{"url":"https://example.invalid/mcp","env_http_headers":{"X-API-Key":"ROCKET_TEST_UNAVAILABLE_SECRET"}}"#,
        #"{"url":"https://example.invalid/mcp","http_headers_helper":"unsupported"}"#,
    ] {
        let servers = #"{"mcpServers":{"knowledge":\#(data),"other":{"command":"unused"}}}"#
        try Data(servers.utf8).write(to: fixture.config)
        let hook = try await fixture.hook(.codex)
        await #expect(throws: HookServerError.self) {
            _ = try await fixture.installer.checkTools(hook, executable: fixture.cli.path)
        }
    }
}
