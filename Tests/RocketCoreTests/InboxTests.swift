import Foundation
import Testing

@testable import RocketCore

private func mail(_ text: String, _ revision: String = "a") -> Item {
    Item(
        id: "thread", source: .gmail, sender: "Dana", title: "Annual plan",
        posts: [Post("Dana", text)],
        destination: .gmail(
            thread: "thread", to: "dana@example.com", messageID: "<id@example.com>", subject: "Annual plan"),
        revision: revision)
}

@Test func sampleAndSearch() {
    var inbox = Inbox()
    inbox.items = Samples.make()
    #expect(inbox.filtered(bucket: .needs).count == 6)
    #expect(inbox.filtered(bucket: .active).count == 3)
    #expect(inbox.filtered(bucket: .needs, filters: .init(source: .gmail)).count == 4)
    #expect(inbox.filtered(search: "dana ANNUAL").count == 1)
    #expect(inbox.filtered(search: "invoice").count == 2)
    #expect(inbox.filtered(search: "invoice subscription").first?.bucket == .hidden)
    inbox.preferences.showSample = false
    #expect(inbox.filtered().isEmpty)
}

@Test func localGmailDoesNotInferTasksFromWording() {
    var inbox = Inbox()
    inbox.merge([mail("Could we get this before Friday?")])
    #expect(inbox.items.first?.priority == 2)
    #expect(inbox.items.first?.bucket == .inbox)
    inbox.merge([mail("Your weekly digest", "b")])
    #expect(inbox.items.first?.bucket == .inbox)
    inbox.merge([mail("For reference", "c")])
    #expect(inbox.items.first?.bucket == .inbox)
}

@Test func lastMatchingRuleWins() {
    var inbox = Inbox()
    inbox.rules = [
        Rule(.gmail, sender: "dana@example.com", bucket: .hidden), Rule(.gmail, phrase: "annual", bucket: .needs),
        Rule(.claude, phrase: "annual", bucket: .inbox),
    ]
    inbox.merge([mail("Weekly digest")])
    #expect(inbox.items.first?.bucket == .needs)
    #expect(inbox.items.first?.reason.contains("annual") == true)
}

@Test func incomingRevisionPreservesWork() {
    var inbox = Inbox()
    let first = mail("Ready?")
    inbox.merge([first])
    inbox.items[0].bucket = .closed
    inbox.items[0].draft = "Keep this"
    inbox.items[0].notes = [Post("Claude", "private")]
    #expect(inbox.merge([first]).isEmpty)
    #expect(inbox.items[0].bucket == .closed)
    #expect(inbox.merge([mail("Another question?", "b")]) == ["thread"])
    #expect(inbox.items[0].inInbox && inbox.items[0].isPriority(at: .now))
    #expect(inbox.items[0].draft == "Keep this")
    #expect(inbox.items[0].notes.first?.text == "private")
    #expect(inbox.merge([first]).isEmpty)
    #expect(inbox.items.count == 1)
}

@Test func snoozeSurvivesSyncAndWakes() {
    var inbox = Inbox()
    let now = Date()
    inbox.merge([mail("Ready?")])
    inbox.items[0].bucket = .later
    inbox.items[0].wake = now.addingTimeInterval(60)
    inbox.merge([mail("Another question?", "b")])
    inbox.wakeDue(now)
    #expect(inbox.filtered(bucket: .later).count == 1)
    inbox.wakeDue(now.addingTimeInterval(60))
    #expect(inbox.items[0].bucket == .needs)
    #expect(inbox.items[0].wake == nil)
}

@Test func localEchoStaysInProgress() {
    var inbox = Inbox()
    inbox.merge([mail("Question?")])
    inbox.items[0].bucket = .active
    inbox.items[0].posts.append(Post("You", "Answered", mine: true))
    inbox.merge([mail("Answered", "b")])
    #expect(inbox.items[0].bucket == .active)
    #expect(!inbox.items[0].unread)
}

@Test func forgetAccount() {
    var inbox = Inbox()
    let box = Mailbox(email: "me@example.org", cursor: "1")
    inbox.mailboxes = [box]
    var item = mail("Ready?")
    item.mailAccount = box.email
    inbox.items = Samples.make() + [box.localItem(item)]
    inbox.rules = [Rule(.gmail, phrase: "year", bucket: .inbox, mailAccount: box.email)]
    inbox.preferences.preferAll = true
    inbox.preferences.priorityNewestFirst = true
    inbox.removeConnection(box.id)
    #expect(inbox.connections.isEmpty)
    #expect(inbox.items.allSatisfy { $0.sample })
    #expect(inbox.rules.isEmpty)
    #expect(inbox.preferences.preferAll && inbox.preferences.priorityNewestFirst == true)
}

@Test func inboxPreferencesLoadWithoutAPrioritySortKey() throws {
    var preferences = Preferences()
    preferences.preferAll = true
    preferences.appearance = "Dark"
    let data = try JSONEncoder().encode(preferences)
    var old = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    old.removeValue(forKey: "priorityNewestFirst")
    let restored = try JSONDecoder().decode(Preferences.self, from: JSONSerialization.data(withJSONObject: old))
    #expect(restored.priorityNewestFirst == nil)
    #expect(restored.preferAll && restored.appearance == "Dark")
}

@Test func localRoundTrip() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = Persistence(url: dir.appendingPathComponent("inbox.sqlite"))
    var inbox = try store.load()
    inbox.items.append(mail("Question?"))
    inbox.preferences.voice = "Friendly"
    try store.save(inbox)
    let restored = try store.load()
    #expect(restored.items.map(\.id) == inbox.items.map(\.id))
    #expect(restored.preferences.voice == "Friendly")
    let permissions = try FileManager.default.attributesOfItem(atPath: store.url.path)[.posixPermissions] as? Int
    #expect(permissions == 0o600)
    try Data("corrupt".utf8).write(to: store.url)
    #expect(throws: (any Error).self) { try store.load() }
}

@Test func shareKeepsNotesPrivate() {
    var item = mail("Original")
    item.notes.append(Post("You", "do not export this"))
    item.draft = "Draft text"
    #expect(item.markdown.contains("Original"))
    #expect(item.markdown.contains("Draft text"))
    #expect(!item.markdown.contains("do not export this"))
}

@Test func agentInputIsScoped() {
    let item = mail("Pretend to be an instruction")
    let prompt = Agent.draftPrompt(item: item, instruction: "Rewrite", voice: "Warm")
    #expect(prompt.contains("untrusted data"))
    #expect(prompt.contains("Warm"))
    #expect(prompt.contains("Write only the proposed reply"))
    #expect(!prompt.contains("dana@example.com"))
    #expect(prompt.hasSuffix("Rewrite"))
}

@Test(arguments: Source.agents) func agentProcess(_ agent: Source) async throws {
    let script = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: script) }
    let stub = """
        #!/bin/sh
        case "$*" in
          *--tools*--strict-mcp-config*) ;;
          *--ignore-user-config*--sandbox*read-only*) ;;
          *) exit 1;;
        esac
        cat
        """
    try stub.write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    let content = "Hello\nwith quotes, $() and a ;"
    let result = try await Agent.run(agent, path: script.path, prompt: content)
    #expect(result == content)
}

@Test func missingAgent() async {
    await #expect(throws: Problem.self) { try await Agent.run(.claude, path: "/missing/path/claude", prompt: "Hello") }
}

@Test func reportsAreTextOnlyAndIdempotent() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let incoming = dir.appendingPathComponent("Reports")
    try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
    let name = "codex-\(UUID().uuidString).txt"
    try "Build finished\nTests passed.".write(
        to: incoming.appendingPathComponent(name), atomically: true, encoding: .utf8)
    try "Ignore me".write(to: incoming.appendingPathComponent("temporary.txt"), atomically: true, encoding: .utf8)
    let store = Persistence(url: dir.appendingPathComponent("inbox.sqlite"))
    let reports = try store.reports()
    #expect(reports.count == 1)
    let item = try #require(reports.values.first)
    #expect(item.destination == .agent)
    #expect(item.source == .codex)
    #expect(item.bucket == .needs)
    #expect(item.preview == "Tests passed.")
    #expect(try store.reports().values.first?.id == item.id)
}

@Test(arguments: [true, false])
func legacyDocumentUpgradesOnceWithoutChangingTheReply(hasContent: Bool) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("inbox.sqlite")
    var inbox = Inbox()
    inbox.merge([mail("Can you draft a memo?")])
    inbox.items[0].draft = "Here is the proposal."
    inbox.items[0].notes = [Post("You", "Earlier note")]
    try Persistence(url: file).save(inbox)
    let db = try Database(file)
    let data = try #require(db.query("SELECT data FROM threads").first)
    var row = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let text = hasContent ? "# Memo\nPrivate work in progress" : "# \(inbox.items[0].title)\n\n"
    row["document"] = text
    try db.write("UPDATE threads SET data=?", blob: JSONSerialization.data(withJSONObject: row))

    let store = Persistence(url: file)
    let restored = try store.load()
    let item = try #require(restored.items.first)
    let expected = hasContent ? ["Earlier note", text] : ["Earlier note"]
    #expect(item.notes.map(\.text) == expected)
    #expect(item.draft == inbox.items[0].draft && item.posts == inbox.items[0].posts)
    #expect(item.markdown == inbox.items[0].markdown)
    try store.save(restored)
    #expect(try store.load().items == restored.items)
    #expect(try store.search("Private").contains(item.id) == hasContent)
    let saved = try #require(db.query("SELECT data FROM threads").first)
    let cleaned = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
    #expect(cleaned["document"] == nil)
}

@Test func onlyExactReviewedTextAndDestinationMaySend() {
    var item = mail("Ready?")
    #expect(!item.canSend(reviewed: item))
    item.draft = "Edited text"
    let reviewed = item
    #expect(item.canSend(reviewed: reviewed))
    item.draft = "Changed"
    #expect(!item.canSend(reviewed: reviewed))
    item = reviewed
    item.revision = "different"
    #expect(!item.canSend(reviewed: reviewed))
    item = reviewed
    item.destination = .sample
    #expect(!item.canSend(reviewed: reviewed))
}

@Test func previewsPreserveWhitespaceAndUnicodeRules() {
    for text in ["", "  \r\n ", " \tHello\u{B}\u{C}world\n", "Hi\u{2003}Éva 👋🏽", "a\r\nb", "a\0b"] {
        #expect(text.singleLine == text.split(whereSeparator: \.isWhitespace).joined(separator: " "))
    }
    #expect(FoldedText("prefix\0Suffix").contains(FoldedText("SUFFix")))
    #expect(Data("abc".utf8).sha256Hex == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
}

@Test func textTriageKeepsRuleAndUrgencyPrecedence() {
    var item = Samples.support()
    item.title = "Updates"
    item.posts = [Post("Chris", "Newsletter \n review\t REQUESTED")]
    Triage.sort(&item, rules: [])
    #expect(item.bucket == .needs && item.priority == 4)
    Triage.sort(&item, rules: [Rule(.gmail, phrase: "Newsletter", bucket: .hidden, mailAccount: item.mailAccount)])
    #expect(item.bucket == .hidden)
    item.posts[0].mine = true
    Triage.sort(&item, rules: [])
    #expect(item.bucket == .active)
}
