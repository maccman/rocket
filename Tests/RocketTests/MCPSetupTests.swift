import Foundation
import Testing

@testable import Rocket
@testable import RocketCore

private struct SetupFixture {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var command: URL { home.appendingPathComponent("O'Brien 📨 & # + $HOME.app/Contents/Resources/rocket") }
    var installer: MCPInstaller {
        MCPInstaller(config: .init(command: command.path), process: .init(home: home))
    }
    func script(_ body: String) throws {
        try FileManager.default.createDirectory(
            at: command.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ("#!/bin/sh\nset -eu\n" + body).write(to: command, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: command.path)
    }
    func cleanup() { try? FileManager.default.removeItem(at: home) }
}

@Test func mcpManualAndEditorConfigurationsRoundTrip() throws {
    let config = SetupFixture().installer.config
    let manual = try #require(
        JSONSerialization.jsonObject(with: Data(config.json().utf8)) as? [String: [String: [String: Any]]])
    let entry = try #require(manual["mcpServers"]?["rocket"])
    #expect(config.registration(entry) == .current)
    let toml = try config.toml()
    #expect(toml == "[mcp_servers.rocket]\ncommand = \"\(config.command)\"\nargs = [\"mcp\"]")
    let link = try config.installURL(for: .cursor)
    #expect(link.absoluteString.hasPrefix("cursor://anysphere.cursor-deeplink/mcp/install?name=rocket&config="))
    let components = try #require(URLComponents(url: link, resolvingAgainstBaseURL: false))
    let encoded = try #require(components.queryItems?.last?.value)
    let data = try #require(Data(base64Encoded: encoded))
    #expect(try config.registration(JSONSerialization.jsonObject(with: data)) == .current)
    let code = try config.installURL(for: .vsCode)
    #expect(code.absoluteString.hasPrefix("vscode:mcp/install?"))
    let query = try #require(code.query(percentEncoded: false))
    var server = try #require(JSONSerialization.jsonObject(with: Data(query.utf8)) as? [String: Any])
    #expect(server.removeValue(forKey: "name") as? String == "rocket")
    #expect(server["type"] as? String == "stdio")
    #expect(config.registration(server) == .current)
}

@Test func mcpClaudeDesktopBundleLaunchesExactlyTheQuotedHelper() async throws {
    let fixture = SetupFixture()
    defer { fixture.cleanup() }
    try fixture.script(#"test "$#" = 1 && test "$1" = mcp && printf '%s' "$0""#)
    let setup = fixture.installer
    let bundle = try await setup.claudeExtension(in: fixture.home)
    let _ = try await setup.process.run("/usr/bin/unzip", ["-q", bundle.path], directory: fixture.home)
    let data = try Data(contentsOf: fixture.home.appendingPathComponent("manifest.json"))
    let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let server = try #require(manifest["server"] as? [String: Any])
    let config = try #require(server["mcp_config"] as? [String: Any])
    #expect(config["command"] as? String == "/bin/sh")
    #expect(config["args"] as? [String] == ["${__dirname}/rocket.sh"])
    let result = try await setup.process.run("/bin/sh", [fixture.home.appendingPathComponent("rocket.sh").path])
    #expect(String(decoding: result, as: UTF8.self) == setup.config.command)
}

@Test func mcpClaudeCodeUsesUserScopeAndRestoresOnFailedRepair() async throws {
    let fixture = SetupFixture()
    defer { fixture.cleanup() }
    let setup = fixture.installer
    let cli = MCPInstaller.CLI.claude(fixture.command.path)
    let old = "/Applications/Old.app/Contents/Resources/rocket"
    let file = fixture.home.appendingPathComponent(".claude.json")
    try fixture.script(
        """
        test "$1" = mcp && test "$3" = --scope && test "$4" = user && test "$5" = rocket || exit 2
        case "$2" in
        remove) echo '{}' > "$HOME/.claude.json" ;;
        add) test "$7" = "\(old)" || exit 1
            echo '{"mcpServers":{"rocket":{"command":"\(old)","args":["mcp"]}}}' > "$HOME/.claude.json" ;;
        *) exit 3 ;;
        esac
        """)
    #expect(try await setup.status(cli) == .missing)
    try Data(
        """
        {"mcpServers":{"rocket":{"command":"\(old)","args":["mcp"]}}}
        """.utf8
    ).write(to: file)
    #expect(try await setup.status(cli) == .moved(old))
    await #expect(throws: Problem.self) { try await setup.change(cli, from: .moved(old), remove: false) }
    #expect(try await setup.status(cli) == .moved(old))
    try Data(
        """
        {"mcpServers":{"rocket":{"command":"\(old)","args":["mcp"],"env":{"custom":"yes"}}}}
        """.utf8
    ).write(to: file)
    #expect(try await setup.status(cli) == .conflict)
    await #expect(throws: Problem.self) { try await setup.change(cli, from: .moved(old), remove: true) }
    #expect(try await setup.status(cli) == .conflict)
    try Data("bad config".utf8).write(to: file)
    await #expect(throws: (any Error).self) { _ = try await setup.status(cli) }
}

@Test func mcpCodexAddsChecksAndRemovesWithoutOverwritingOtherServers() async throws {
    let fixture = SetupFixture()
    defer { fixture.cleanup() }
    let setup = fixture.installer
    let cli = MCPInstaller.CLI.codex(fixture.command.path)
    try fixture.script(
        """
        file="$HOME/registration"
        test "$1" = mcp || exit 2
        case "$2" in
        list) if test -e "$file"; then printf '[%s]' "$(cat "$file")"; else echo '[{"name":"another"}]'; fi ;;
        add) test "$3" = rocket && test "$4" = -- && test "$6" = mcp || exit 3
            mkdir -p "$HOME/.codex"
            printf '[mcp_servers.rocket]\\ncommand = "%s"\\nargs = ["mcp"]\\n' "$5" > "$HOME/.codex/config.toml"
            printf '{"name":"rocket","enabled":true,"enabled_tools":null,"transport":{"type":"stdio","command":"%s","args":["mcp"],"env_vars":[],"cwd":null}}' "$5" > "$file" ;;
        remove) test "$3" = rocket && rm "$file" ;;
        *) exit 4 ;;
        esac
        """)
    try await setup.change(cli, from: .missing, remove: false)
    #expect(try await setup.status(cli) == .current)
    let toml = fixture.home.appendingPathComponent(".codex/config.toml")
    let plain = try String(contentsOf: toml, encoding: .utf8)
    for extra in ["required = true", "[mcp_servers.rocket.tools.update_conversation]\napproval_mode = \"prompt\""] {
        try (plain + extra).write(to: toml, atomically: true, encoding: .utf8)
        #expect(try await setup.status(cli) == .conflict)
        await #expect(throws: Problem.self) { try await setup.change(cli, from: .current, remove: true) }
    }
    try plain.write(to: toml, atomically: true, encoding: .utf8)
    try await setup.change(cli, from: .current, remove: true)
    #expect(try await setup.status(cli) == .missing)
    let file = fixture.home.appendingPathComponent("registration")
    let custom = Data(
        """
        {"name":"rocket","enabled":true,"transport":{"type":"streamable_http","url":"https://example.org"}}
        """.utf8)
    try custom.write(to: file)
    await #expect(throws: Problem.self) { try await setup.change(cli, from: .missing, remove: false) }
    #expect(try await setup.status(cli) == .conflict)
    #expect(try Data(contentsOf: file) == custom)
}

@Test func mcpCodexKeepsDaybreakSeparateWhenAddingAndRemovingRocket() async throws {
    let fixture = SetupFixture()
    defer { fixture.cleanup() }
    let setup = fixture.installer
    let cli = MCPInstaller.CLI.codex(fixture.command.path)
    try fixture.script(
        """
        test "$1" = mcp
        legacy='{"name":"daybreak","enabled":true,"transport":{"command":"/Applications/Daybreak.app/Contents/Resources/daybreak","args":["mcp"]}}'
        case "$2" in
        list)
            if test -e "$HOME/rocket"; then
                printf '[%s,%s]' "$legacy" "$(cat "$HOME/rocket")"
            else
                printf '[%s]' "$legacy"
            fi ;;
        add) test "$3" = rocket && test "$4" = -- && test "$6" = mcp || exit 3
            mkdir -p "$HOME/.codex"
            printf '[mcp_servers.rocket]\\ncommand = "%s"\\nargs = ["mcp"]\\n' "$5" > "$HOME/.codex/config.toml"
            printf '{"name":"rocket","enabled":true,"transport":{"command":"%s","args":["mcp"]}}' "$5" > "$HOME/rocket" ;;
        remove) test "$3" = rocket && rm "$HOME/rocket" ;;
        *) exit 4 ;;
        esac
        """)
    #expect(try await setup.status(cli) == .daybreakOnly)
    await #expect(throws: Problem.self) { try await setup.change(cli, from: .daybreakOnly, remove: true) }
    #expect(try await setup.change(cli, from: .daybreakOnly, remove: false) == .current)
    #expect(try await setup.change(cli, from: .current, remove: true) == .daybreakOnly)
}

@Test func mcpServerTestRequiresSuccessfulAccountCallAndExactAccess() async throws {
    let fixture = SetupFixture()
    defer { fixture.cleanup() }
    let setup = fixture.installer
    try fixture.script(
        """
        test "$1" = mcp
        read -r init
        read -r ready
        read -r list
        echo "$list" | grep -q list_accounts
        echo '{"id":2,"result":{"structuredContent":{"accounts":[{"account":"samples","access":"Read only"}],"contacts_access":"Off"}}}'
        """)
    try await setup.test(accounts: ["samples": .read])
    await #expect(throws: Problem.self) { try await setup.test(accounts: ["samples": .update]) }
    try fixture.script(
        """
        cat >/dev/null
        echo '{"id":2,"result":{"structuredContent":{"accounts":[{"account":"box","access":"Read and update"}],"contacts_access":"Read and update"}}}'
        """)
    try await setup.test(accounts: ["box": .update])
    try fixture.script(
        """
        cat >/dev/null
        echo '{"id":2,"result":{"structuredContent":{"accounts":[{"account":"box","access":"Read and update"}],"contacts_access":"Read only"}}}'
        """)
    await #expect(throws: Problem.self) { try await setup.test(accounts: ["box": .update]) }
    try fixture.script(
        """
        cat >/dev/null
        echo '{"id":1,"result":{"serverInfo":{"name":"rocket"}}}'
        echo '{"id":2,"result":{"isError":true}}'
        """)
    await #expect(throws: Problem.self) { try await setup.test(accounts: ["samples": .read]) }
}

@Test @MainActor func mcpSampleWalkthroughIsReadOnlyAndPreservesOtherGrants() async throws {
    try await withInbox { m in
        let box = Mailbox(email: "test@example.org", cursor: "0")
        m.db.mailboxes = [box]
        m.db.preferences.showSample = false
        m.db.preferences.mcpAccess = [box.id.key: .read, Inbox.sampleAccount: .update]
        #expect(throws: Problem.self) { try m.enableMCPSamples() }
        #expect(!m.db.preferences.showSample)
        m.db.setPaused(true, for: box.id)
        try m.enableMCPSamples()
        #expect(m.db.preferences.showSample)
        #expect(m.db.mcpAccounts == [Inbox.sampleAccount: .read])
        let saved = try m.writer.load()
        #expect(saved.mcpAccounts == [Inbox.sampleAccount: .read])
        #expect(saved.preferences.mcpAccess?[box.id.key] == .read)
        m.db.preferences.mcpAccess = nil
        m.db.items.removeAll()
        #expect(throws: Problem.self) { try m.enableMCPSamples() }
        #expect(m.db.mcpAccounts.isEmpty)
    }
}

@Test func mcpSkillDestinationsMatchSettingsAndKeepOtherClientsManual() throws {
    #expect(MCPClient.codex.skillFolder?.relativePath == ".agents/skills")
    #expect(MCPClient.claude.skillFolder?.relativePath == ".claude/skills")
    for client in [MCPClient.desktop, .cursor, .code, .manual] {
        #expect(client.skillFolder == nil)
    }
    let fixture = SetupFixture()
    defer { fixture.cleanup() }
    let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Resources/Skills")
    let instructions = try MCPClient.inboxPrompt(in: source)
    #expect(instructions.hasPrefix("Use the connected Rocket MCP server for this task. Skip the CLI."))
    let skill = try SkillLibrary.inboxInstructions(in: source)
    #expect(instructions.hasSuffix(skill))
    #expect(skill.contains("rocket_incoming") && skill.contains("$HOME/.local/bin/rocket"))
    for tool in MCPTool.allCases {
        #expect(instructions.contains(tool.rawValue))
    }
    for client in [MCPClient.codex, .claude] {
        let path = try #require(client.skillFolder?.relativePath)
        let library = SkillLibrary(
            source: source, destination: fixture.home.appendingPathComponent(path),
            support: fixture.home.appendingPathComponent("Support"))
        let copy = library.inspect(.inbox)
        #expect(copy.status == .missing)
        try library.sync([copy])
        #expect(library.inspect(.inbox).status == .current)
        #expect(library.scan().filter { $0.skill != .inbox }.allSatisfy { $0.status == .missing })
    }
}
