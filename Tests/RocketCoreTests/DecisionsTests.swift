import Foundation
import Testing

@testable import RocketCore

private let success = """
    {"answers":[
      {"name":"category","type":"choice","choice":"Blocker","confidence":0.98,
       "probabilities":[{"value":"Blocker","probability":0.98}]},
      {"name":"attention","type":"choice","choice":"urgent","confidence":0.91}
    ]}
    """

private let mailSuccess = success.replacingOccurrences(
    of: #""answers":["#,
    with: """
        "answers":[
          {"type":"choice","name":"kind","choice":"other","confidence":0.96},
          {"type":"predicate","name":"request","probability":0.92},
          {"type":"predicate","name":"response","probability":0.03},
          {"type":"predicate","name":"automated","probability":0.12},
          {"type":"predicate","name":"important","probability":0.98},
        """)

private func mail(_ id: String = "thread") -> Item {
    Item(
        id: id, source: .gmail, sender: "excluded-sender", title: "Status report",
        posts: [Post("author", "excluded-history"), Post("sender", "The website is down")],
        destination: .gmail(thread: "excluded-metadata", to: "excluded-recipient", messageID: "123", subject: ""),
        revision: "r1")
}

private func testInbox() -> Inbox {
    var db = Inbox()
    db.preferences.selectTriage(.api)
    db.preferences.triageSources = [.gmail, .local]
    db.merge([mail()])
    return db
}

private let routine = InboxDecision(attention: .routine, category: .update, confidence: 0.98, categoryConfidence: 0.94)

@Test func decisionsRequestAndPrivacy() async throws {
    var db = testInbox()
    db.items[0].draft = "excluded-draft"
    db.items[0].notes = [Post("agent", "excluded-notes")]
    db.items[0].posts[1].text += String(repeating: "!", count: 2000)
    #expect(db.candidate(db.items[0]) == nil)
    let input = try #require(DecisionInput(db.items[0], rules: [], preferences: db.preferences))
    db.items[0].draft = ""
    db.items[0].notes = []
    #expect(db.candidate(db.items[0]) == input)
    let api = Decisions(
        transport: Transport { request in
            #expect(request.url?.absoluteString == "https://api.openai.com/v1/decisions")
            #expect(request.httpMethod == "POST")
            #expect(request.timeoutInterval == 5)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic-key")
            let data = try #require(request.httpBody)
            let body = try JSON(data: data)
            let text = String(decoding: data, as: UTF8.self)
            #expect(!text.contains("synthetic-key"))
            #expect(!text.contains("excluded-"))
            #expect(body["model"].text == "gpt-6-luna")
            let parts = body["input"].items[0]["content"].items
            #expect(parts.count == 1)
            #expect(parts[0]["type"].text == "input_json")
            #expect(parts[0]["data"]["message"].text.utf8.count == 1600)
            #expect(parts[0]["data"]["subject"].text == "Status report")
            #expect(parts[0]["data"]["source"].text == "Gmail")
            #expect(
                body["questions"].items.map { $0["name"].text } == [
                    "attention", "category", "kind", "automated", "important", "request", "response",
                ])
            #expect(body["questions"].items.prefix(3).allSatisfy { $0["type"].text == "choice" })
            #expect(
                body["questions"].items.suffix(4).allSatisfy {
                    $0["type"].text == "predicate" && $0["choices"].items.isEmpty
                })
            let choices = body["questions"].items[1]["choices"].items.map { $0["value"].text }
            #expect(choices == InboxCategory.allCases.map(\.rawValue))
            #expect(
                body["questions"].items[2]["choices"].items.map { $0["value"].text } == [
                    "newsletter", "update", "other", "outreach", "promotion",
                ])
            return Data(mailSuccess.utf8)
        })
    let result = try await api.classify(input, credential: .key("synthetic-key"))
    #expect(result.category == .blocker)
    #expect(result.attention == .urgent)
    #expect(db.apply(result, for: input) == true)
    #expect(db.items[0].priority == 4 && db.items[0].bucket == .needs)
    #expect(db.filtered(search: "Blocker").count == 1)
    let saved = try JSONEncoder().encode(db)
    #expect(try JSONDecoder().decode(Inbox.self, from: saved).items[0].decision == result)
}

@Test func unnamedAttachmentsNeverEnterCloudRequests() async throws {
    for text in ["Please review the proposal.", ""] {
        let secret = "private-attachment"
        let message: [String: Any] = [
            "id": "m1", "labelIds": ["INBOX"], "snippet": secret,
            "payload": [
                "headers": [["name": "Subject", "value": "Proposal"]],
                "parts": [
                    ["mimeType": "text/plain", "body": ["data": Data(text.utf8).base64URL]],
                    [
                        "mimeType": "text/plain", "body": ["data": Data(secret.utf8).base64URL],
                        "headers": [["name": "Content-Disposition", "value": " Attachment ; size=18"]],
                    ],
                ],
            ],
        ]
        let json = try JSON(data: JSONSerialization.data(withJSONObject: ["messages": [message]]))
        let item = try #require(Service.parseThread(json, id: "proposal", account: "me@example.org"))
        #expect(item.posts.last?.mail?.attachments.first?.bytes == Data(secret.utf8))
        var db = testInbox()
        db.merge([item])
        let input = try #require(db.candidate(db.items[1]))
        let client = Decisions(
            transport: Transport { request in
                let bytes = try #require(request.httpBody)
                #expect(!String(decoding: bytes, as: UTF8.self).contains(secret))
                let body = try JSON(data: bytes)
                let evidence = body["input"].items[0]["content"].items[0]["data"]
                #expect(evidence["subject"].text == "Proposal" && evidence["message"].text == text)
                return Data(mailSuccess.utf8)
            })
        _ = try await client.classify(input, credential: .key("fixture"))
    }
}

@Test func failClosedOnInvalidAnswers() throws {
    for (original, replacement) in [
        ("urgent", "delete"), ("Blocker", "invalid"), ("0.91", "1.1"), ("0.98", "-1"),
        ("category", "attention"), ("choice", "predicate"), ("answers", "other"),
    ] {
        let data = Data(success.replacingOccurrences(of: original, with: replacement).utf8)
        #expect(throws: DecisionError.invalid) { try Decisions.decode(data) }
    }
}

@Test func oldInboxesAndSourceOptIn() throws {
    var old = Inbox()
    old.merge([mail()])
    let data = try JSONEncoder().encode(old)
    #expect(!String(decoding: data, as: UTF8.self).contains("decisionSources"))
    var db = try JSONDecoder().decode(Inbox.self, from: data)
    #expect(db.candidate(db.items[0]) == nil)
    db.preferences.decisionSources = [.local]
    #expect(db.candidate(db.items[0]) == nil)
    db.preferences.triageSources = Set(Source.allCases)
    var chat = mail()
    chat.source = .codex
    chat.destination = .agent
    #expect(db.candidate(chat) == nil)
    #expect(Samples.make().allSatisfy { db.candidate($0) == nil })
    var own = mail()
    own.posts[1].mine = true
    #expect(db.candidate(own) == nil)
    db.rules.append(Rule(.gmail, phrase: "Status", bucket: .needs))
    #expect(db.candidate(db.items[0]) == nil)
}

@Test func decisionsRespectInboxChanges() throws {
    var db = testInbox()
    let box = try db.addMailbox(Mailbox(email: "me@example.org", cursor: "1"))
    db.items[0].mailAccount = box.email
    let input = try #require(db.candidate(db.items[0]))
    for change: (inout Inbox) -> Void in [
        { $0.items[0].bucket = .later }, { $0.items[0].bucket = .closed },
        { $0.items[0].reason = Triage.moved }, { $0.items[0].revision = "r2" },
        { $0.items[0].posts.append(Post("You", "Done", mine: true)) },
        { $0.rules.append(Rule(.gmail, phrase: "Status", bucket: .hidden, mailAccount: box.email)) },
        { $0.preferences.decisionSources = nil }, { $0.removeConnection(box.id) },
    ] {
        var changed = db
        change(&changed)
        let before = changed.items
        #expect(!changed.isCurrent(input))
        #expect(changed.apply(routine, for: input) == false)
        #expect(before == changed.items)
    }
}

@Test func confidenceThresholdsAreIndependent() throws {
    var db = testInbox()
    db.items[0].bucket = .needs
    let input = try #require(db.candidate(db.items[0]))
    let uncertain = InboxDecision(attention: .routine, category: .review, confidence: 0.61, categoryConfidence: 0.85)
    #expect(db.apply(uncertain, for: input) == true)
    #expect(db.items[0].bucket == .needs && db.items[0].decision?.category == .review)
    var other = testInbox()
    other.items[0].bucket = .needs
    let original = try #require(other.candidate(other.items[0]))
    let result = InboxDecision(attention: .information, category: .other, confidence: 0.93, categoryConfidence: 0.52)
    #expect(other.apply(result, for: original) == true)
    #expect(other.items[0].bucket == .inbox && other.items[0].priority == 2)
    #expect(other.items[0].decision == nil)
}

@Test func latestAlertKeepsBadgeAndDoesNotClassifyRetries() throws {
    func report(_ id: String, _ date: TimeInterval) throws -> Item {
        try AgentNotice(
            source: .claude, agent: "CI", thread: "checks", event: id, title: "Tests", body: "Results are ready",
            date: Date(timeIntervalSince1970: date)
        ).item()
    }
    var db = Inbox()
    db.preferences.decisionSources = [.local]
    var ids = Set<String>()
    let early = try report("1", 1)
    let latest = try report("2", 2)
    #expect(db.receive([latest, early], changed: &ids) == 2)
    #expect(ids == [latest.id])
    let first = try #require(db.candidate(db.items[0]))
    #expect(db.apply(routine, for: first) == true)
    #expect(db.items[0].priority == 1 && db.items[0].bucket == .inbox && db.unreadNotifications == 1)
    ids.removeAll()
    #expect(db.receive([early, latest], changed: &ids) == 0 && ids.isEmpty)
    db.receive([try report("3", 3)])
    #expect(db.items[0].priority == 3 && db.items[0].decision == nil)
    #expect(db.apply(routine, for: first) == false)
    db.items[0].bucket = .hidden
    db.receive([try report("4", 4)])
    #expect(db.candidate(db.items[0]) == nil)
}

private actor Traffic {
    var calls = 0
    var running = 0
    var peak = 0
    func complete() async throws -> Data {
        calls += 1
        running += 1
        peak = max(peak, running)
        defer { running -= 1 }
        try await Task.sleep(for: .milliseconds(25))
        return Data(mailSuccess.utf8)
    }
}

@MainActor private func drain(_ queue: DecisionQueue) async throws {
    for _ in 0..<300 {
        if queue.count == 0 { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("Triage queue failed to drain")
}

@Test @MainActor func burstLimitsConcurrencyAndCoalesces() async throws {
    let traffic = Traffic()
    let client = Decisions(transport: Transport { _ in try await traffic.complete() })
    let queue = DecisionQueue(client: client) { _ in .key("test-key") }
    let db = testInbox()
    var delivered = 0
    for i in 0..<12 {
        let input = try #require(db.candidate(mail("\(i)")))
        for _ in 0..<2 {
            queue.submit(input, current: { true }, deliver: { _ in delivered += 1 })
        }
    }
    queue.cancel(id: "11")
    try await drain(queue)
    #expect(delivered == 11)
    #expect(await traffic.peak == 4)
    #expect(await traffic.calls == 11)
    #expect(queue.lastMilliseconds != nil && queue.issue == nil)
}

@Test @MainActor func cancelAndBackOffOnAPIError() async throws {
    let client = Decisions(transport: Transport { _ in throw DecisionError.http(429) })
    let queue = DecisionQueue(client: client) { _ in .key("test-key") }
    let db = testInbox()
    let input = try #require(db.candidate(mail()))
    for i in 0..<12 {
        let request = try #require(db.candidate(mail("\(i)")))
        queue.submit(request, current: { true }, deliver: { _ in Issue.record("Unexpected decision") })
    }
    try await drain(queue)
    #expect(queue.issue == DecisionError.http(429).localizedDescription)
    queue.submit(input, current: { true }, deliver: { _ in Issue.record("Retried before cooldown") })
    #expect(queue.count == 0)
    #expect(queue.skippedCount > 0)
    #expect(queue.takeSkipped().contains(input))
    #expect(queue.skippedCount == 0)
    queue.reset()
    queue.submit(input, current: { true }, deliver: { _ in Issue.record("Disabled source was classified") })
    queue.cancel(source: .gmail)
    #expect(queue.count == 0 && queue.issue == nil)
}

@Test func cliExampleMatchesSettingsProbe() async throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    let reference = try Data(contentsOf: root.appendingPathComponent("docs/decisions-example.json"))
    let client = Decisions(
        transport: Transport { request in
            let actual = try #require(request.httpBody)
            let json = try #require(JSONSerialization.jsonObject(with: actual) as? NSDictionary)
            #expect(try json.isEqual(JSONSerialization.jsonObject(with: reference)))
            return Data(success.utf8)
        })
    let probe = try await client.test(api: .openAI, credential: .key("synthetic"))
    #expect(probe.category == .blocker)
}

@Test func noLeakedNetworkDetailsOrBlankKeys() async throws {
    let client = Decisions(transport: Transport { _ in throw Problem("sensitive input") })
    await #expect(throws: DecisionError.noKey) { try await client.test(api: .openAI, credential: .key("")) }
    await #expect(throws: DecisionError.offline) { try await client.test(api: .openAI, credential: .key("synthetic")) }
}

@Test @MainActor func localAlertGoesAheadOfPendingServiceMessages() async throws {
    let db = testInbox()
    let local = try AgentNotice(
        source: .claude, agent: "Alerts", thread: nil, event: "one", title: "Alert", body: "Review", date: .now
    ).item()
    let api = Decisions(
        transport: Transport { request in
            try await Task.sleep(for: .milliseconds(10))
            let body = try JSON(data: #require(request.httpBody))
            return Data((body["questions"].items.count == Decisions.mailQuestionCount ? mailSuccess : success).utf8)
        })
    let queue = DecisionQueue(client: api) { _ in .key("test") }
    var started = [String]()
    func schedule(_ item: Item) throws {
        let input = try #require(db.candidate(item))
        var recorded = false
        queue.submit(
            input,
            current: {
                if !recorded {
                    started.append(input.id)
                    recorded = true
                }
                return true
            }, deliver: { _ in }
        )
    }
    for i in 0..<10 { try schedule(mail("service-\(i)")) }
    try schedule(local)
    #expect(started.count == 4)
    try await drain(queue)
    #expect(started.count == 11)
    #expect(started.dropFirst(4).first == local.id)
}

@Test func gmailPredicatesAreIndependentHints() throws {
    let answers = """
        {"answers":[
            {"type":"predicate","name":"response","probability":0.32},
            {"type":"predicate","name":"important","probability":0.75},
            {"type":"predicate","name":"automated","probability":0.01},
            {"name":"category","type":"choice","choice":"Update","confidence":0.25},
            {"name":"kind","type":"choice","choice":"other","confidence":0.92},
            {"type":"predicate","name":"request","probability":0.85},
            {"name":"attention","type":"choice","choice":"action","confidence":0.5}
        ]}
        """
    let result = try Decisions.decode(Data(answers.utf8), mail: true)
    var db = testInbox()
    let input = try #require(db.candidate(db.items[0]))
    #expect(db.apply(result, for: input) == true)
    let item = db.items[0]
    #expect(item.mailSignals?.possibleRequest == true && item.mailSignals?.possibleAnswer == false)
    #expect(item.decision == nil && item.requests.isEmpty)
    #expect(db.drafts.isEmpty)
    var updated = mail()
    updated.revision = "later"
    db.merge([updated])
    #expect(db.items[0].mailSignals == nil)
    #expect(db.apply(result, for: input) == false)
    for (old, new) in [
        ("0.32", "1.3"), ("response", "request"), ("predicate", "unknown"), ("probability", "confidence"),
    ] {
        let modified = Data(answers.replacingOccurrences(of: old, with: new).utf8)
        #expect(throws: DecisionError.invalid) { try Decisions.decode(modified, mail: true) }
    }
}

private func groupInputs(_ count: Int) throws -> [DecisionInput] {
    let db = testInbox()
    return try (0..<count).map { i in
        var item = mail("private-thread-\(i)")
        item.title = "Case \(i)"
        item.posts[1].text = "Isolated evidence \(i)"
        return try #require(db.candidate(item))
    }
}

private func groupedAnswers(_ indexes: [Int], extra: String = "") -> Data {
    let parts = indexes.map { index in
        String(mailSuccess.split(separator: "[", maxSplits: 1)[1].dropLast(2))
            .replacingOccurrences(of: #""name":""#, with: "\"name\":\"m\(index)_")
            .replacingOccurrences(of: "urgent", with: index == 0 ? "action" : "urgent")
    }
    return Data(("{\"answers\":[" + parts.joined(separator: ",") + extra + "]}").utf8)
}

@Test func groupScopesEvidenceAndMatchesAnswersByName() async throws {
    let inputs = try groupInputs(3)
    let api = Decisions(
        transport: Transport { request in
            let body = try #require(request.httpBody)
            let json = try JSON(data: body)
            #expect(!String(decoding: body, as: UTF8.self).contains("private-thread"))
            #expect(!json["input"].text.contains("Isolated"))
            let questions = json["questions"].items
            #expect(questions.count == 3 * Decisions.mailQuestionCount)
            for (i, q) in questions.enumerated() {
                #expect(q["name"].text.hasPrefix("m\(i / Decisions.mailQuestionCount)_"))
                let parts = q["instructions"].items
                #expect(parts.count == 2 && parts.allSatisfy { $0["type"].text == "input_text" })
                let evidence = try JSON(data: Data(parts[1]["text"].text.utf8))
                #expect(evidence["message"].text == "Isolated evidence \(i / Decisions.mailQuestionCount)")
            }
            return groupedAnswers([2, 0], extra: #",{"name":"m1_important","type":"refusal"}"#)
        })
    let results = try await api.classifyMail(inputs, credential: .key("fixture"))
    guard case .decision(let first) = results[0], case .refused = results[1], case .decision(let third) = results[2]
    else {
        Issue.record("Misrouted a refusal or answer")
        return
    }
    #expect(first.attention == .action && third.attention == .urgent)
}

@MainActor private final class GroupTraffic {
    var sizes = [Int]()
    var singles = [String]()
    var groupResponse: ([String]) throws -> Data = { groupedAnswers(Array($0.indices)) }

    func makeQueue() -> DecisionQueue {
        DecisionQueue(client: Decisions(transport: Transport { try await self.respond($0) })) { api in
            #expect(api == .openAI)
            return .key("fixture")
        }
    }

    private func respond(_ request: URLRequest) throws -> Data {
        let body = try JSON(data: #require(request.httpBody))
        let questions = body["questions"].items
        let size = questions.count / Decisions.mailQuestionCount
        sizes.append(size)
        if size == 1 {
            singles.append(body["input"].items[0]["content"].items[0]["data"]["subject"].text)
            return Data(mailSuccess.utf8)
        }
        let subjects = try stride(from: 0, to: questions.count, by: Decisions.mailQuestionCount).map { i in
            let evidence = try #require(questions[i]["instructions"].items.last)
            return try JSON(data: Data(evidence["text"].text.utf8))["subject"].text
        }
        return try groupResponse(subjects)
    }
}

@Test @MainActor func groupRetriesOnlyMissingResultsAndCancelsOneSibling() async throws {
    let traffic = GroupTraffic()
    let queue = traffic.makeQueue()
    let inputs = try groupInputs(4)
    var delivered = [String]()
    traffic.groupResponse = { [weak queue] _ in
        queue?.cancel(id: inputs[1].id)
        return groupedAnswers([0, 1, 3])
    }
    queue.submit(inputs, current: { _ in true }, deliver: { input, _ in delivered.append(input.id) })
    try await drain(queue)
    #expect(traffic.sizes == [4, 1] && traffic.singles == ["Case 2"])
    #expect(delivered == [inputs[0].id, inputs[3].id, inputs[2].id])
    #expect(queue.issue == nil && queue.count == 0)
}

@Test @MainActor func groupRechecksRevisionsAndSourceConsentAfterAwaitingKey() async throws {
    let inputs = try groupInputs(4)
    @MainActor final class Revisions { var stale: Set<String> = [] }
    let revisions = Revisions()
    var delivered = [String]()
    let api = Decisions(
        transport: Transport { request in
            let json = try JSON(data: #require(request.httpBody))
            #expect(json["questions"].items.count == 2 * Decisions.mailQuestionCount)
            return groupedAnswers([0, 1])
        })
    let queue = DecisionQueue(client: api) { _ in .key("fixture") }
    queue.submit(
        inputs, current: { !revisions.stale.contains($0.id) }, deliver: { input, _ in delivered.append(input.id) })
    revisions.stale = [inputs[0].id, inputs[1].id]
    try await drain(queue)
    #expect(delivered == [inputs[2].id, inputs[3].id])
    queue.submit(inputs, current: { _ in true }, deliver: { _, _ in Issue.record("Delivered after disconnect") })
    queue.cancel(source: .gmail)
    #expect(queue.count == 0)
}

@Test @MainActor func groupedMailAndSingleRetryRecheckPasscodesAfterCredentialLookup() async throws {
    @MainActor final class Fixture {
        var db = testInbox()
        var credentials = 0
        var sent = 0

        func authorize() -> DecisionCredential {
            credentials += 1
            // The first refetch excludes one member of the group. The second
            // excludes the message about to be retried individually.
            var refreshed = db.items[credentials == 1 ? 0 : 2]
            refreshed.posts[1].mail?.hasPasscodeHeader = true
            #expect(db.merge([refreshed]).isEmpty)
            return .key("fixture")
        }

        func respond(_ request: URLRequest) throws -> Data {
            sent += 1
            let data = try #require(request.httpBody)
            let text = String(decoding: data, as: UTF8.self)
            #expect(!text.contains("withheld") && text.contains("approved") && text.contains("incomplete"))
            #expect(try JSON(data: data)["questions"].items.count == Decisions.mailQuestionCount * 2)
            return groupedAnswers([0])
        }
    }
    let fixture = Fixture()
    fixture.db.items = []
    for title in ["withheld", "approved", "incomplete"] {
        var item = mail(title)
        item.title = title
        item.posts[1].mail = Envelope(
            from: "person@example.org", to: [], cc: [], replyTo: [], messageID: "", references: [], attachments: [])
        fixture.db.merge([item], contacts: ["person@example.org"])
    }
    let queue = DecisionQueue(client: Decisions(transport: Transport { try await fixture.respond($0) })) { _ in
        await fixture.authorize()
    }
    let inputs = fixture.db.items.compactMap(fixture.db.candidate)
    try #require(inputs.count == 3)
    var delivered = [String]()
    queue.submit(inputs, current: { fixture.db.isCurrent($0) }, deliver: { input, _ in delivered.append(input.id) })
    try await drain(queue)
    #expect(fixture.credentials == 2 && fixture.sent == 1)
    #expect(delivered == ["approved"] && queue.issue == nil && queue.skippedCount == 0)
}

@Test @MainActor func groupedQuotaErrorsDoNotCauseSingleRequestRetries() async throws {
    let inputs = try groupInputs(24)
    let queue = DecisionQueue(
        client: Decisions(
            transport: Transport { request in
                let body = try JSON(data: #require(request.httpBody))
                #expect(body["questions"].items.count == 56)
                throw DecisionError.http(429)
            })
    ) { _ in .key("fixture") }
    queue.submit(inputs, current: { _ in true }, deliver: { _, _ in Issue.record("Unexpected decision") })
    try await drain(queue)
    #expect(queue.skippedCount == 24 && queue.issue == DecisionError.http(429).localizedDescription)
}

@Test func oneWrongAnswerTypeLeavesOtherCompleteDecisionsIntact() async throws {
    let inputs = try groupInputs(2)
    let client = Decisions(
        transport: Transport { _ in
            let response = String(decoding: groupedAnswers([0, 1]), as: UTF8.self)
            let broken = response.replacingOccurrences(
                of: #""name":"m0_request","probability":0.92"#,
                with: #""name":"m0_request","probability":"bad""#)
            return Data(broken.utf8)
        })
    let outcomes = try await client.classifyMail(inputs, credential: .key("fixture"))
    guard case .retry = outcomes[0], case .decision = outcomes[1] else {
        Issue.record("Only the invalid result should be retried")
        return
    }
}

@Test @MainActor func existingGmailBatchesDeduplicatesAndLetsLiveMailGoFirst() async throws {
    let inputs = try groupInputs(62)
    let queue = DecisionQueue(
        client: Decisions(
            transport: Transport { request in
                let body = try JSON(data: #require(request.httpBody))
                let size = body["questions"].items.count / Decisions.mailQuestionCount
                return size == 1 ? Data(mailSuccess.utf8) : groupedAnswers(Array(0..<size))
            })
    ) { _ in .key("fixture") }
    var delivered: [String] = []
    var liveStarted = false
    var confirmedStarted = false
    try queue.submitExistingMail(
        Array(inputs.prefix(60)) + [inputs[0]],
        current: { input in
            if input == inputs[59] { confirmedStarted = true }
            if input == inputs[40] { #expect(liveStarted && confirmedStarted) }
            return input != inputs[2]
        },
        deliver: { input, _ in delivered.append(input.id) })
    #expect(queue.existingMail?.total == 60)
    queue.submit(
        inputs[60],
        current: {
            liveStarted = true
            return true
        }, deliver: { _ in delivered.append("live") })
    // Gmail confirmed a listing at the back of the queue. Its original
    // review should run alongside live mail and count once toward the import.
    queue.submit(
        inputs[59], current: { true },
        deliver: { _ in Issue.record("Duplicate review for an existing listing") })
    #expect(queue.liveGmailIDs == [inputs[60].id, inputs[59].id])
    queue.cancel(id: inputs[4].id)
    try await drain(queue)
    #expect(queue.existingMail?.remaining == 0)
    #expect(queue.existingMail?.sorted == 58)
    #expect(delivered.count == 59)
    #expect(!delivered.contains(inputs[2].id) && !delivered.contains(inputs[4].id))
    #expect(delivered.contains("live"))
}

@Test @MainActor func stoppingExistingTriageKeepsAutomaticTriageRunning() async throws {
    let inputs = try groupInputs(52)
    let queue = DecisionQueue(client: Decisions(transport: Transport { _ in Data(mailSuccess.utf8) })) { _ in
        .key("fixture")
    }
    var live = 0
    queue.submit(inputs[0], current: { true }, deliver: { _ in live += 1 })
    try queue.submitExistingMail(
        inputs, current: { _ in true }, deliver: { _, _ in Issue.record("Stopped pass delivered a result") })
    #expect(queue.existingMail?.total == 51)
    queue.stopExistingMail()
    #expect(queue.count == 1)
    #expect(queue.existingMail?.running == false)
    try await drain(queue)
    #expect(live == 1)
    #expect(queue.existingMail?.sorted == 0)
    queue.cancel(source: .gmail)
    #expect(queue.existingMail == nil)
}

@Test @MainActor func failedExistingTriageDoesNotAddUnboundedRetries() async throws {
    let inputs = try groupInputs(80)
    let queue = DecisionQueue(client: Decisions(transport: Transport { _ in throw DecisionError.http(429) })) { _ in
        .key("fixture")
    }
    try queue.submitExistingMail(inputs, current: { _ in true }, deliver: { _, _ in Issue.record("Unexpected result") })
    try await drain(queue)
    #expect(queue.existingMail?.running == false && queue.existingMail?.sorted == 0)
    #expect(queue.issue != nil && queue.skippedCount == 0)
    #expect(throws: Problem.self) { try queue.submitExistingMail(inputs, current: { _ in true }, deliver: { _, _ in }) }
}

@Test(arguments: [DecisionError.invalid, .http(400), .http(413), .http(422)]) @MainActor
func rejectedGroupsRetryEachMessageOnce(_ error: DecisionError) async throws {
    let inputs = try groupInputs(3)
    let traffic = GroupTraffic()
    traffic.groupResponse = { _ in
        if error == .invalid { return Data("{}".utf8) }
        throw error
    }
    let queue = traffic.makeQueue()
    var delivered = [String]()
    queue.submit(inputs, current: { _ in true }, deliver: { input, _ in delivered.append(input.id) })
    try await drain(queue)
    #expect(traffic.sizes == [3, 1, 1, 1])
    #expect(traffic.singles.sorted() == inputs.map(\.evidence.subject).sorted())
    #expect(delivered.sorted() == inputs.map(\.id).sorted())
    #expect(queue.issue == nil && queue.skippedCount == 0)
}

@Test(arguments: [DecisionError.http(401), .http(403), .http(500), .offline, .noKey]) @MainActor
func providerFailuresPauseWithoutSplittingTheGroup(_ error: DecisionError) async throws {
    let inputs = try groupInputs(3)
    let client = Decisions(
        transport: Transport { request in
            let body = try JSON(data: #require(request.httpBody))
            #expect(body["questions"].items.count == inputs.count * Decisions.mailQuestionCount)
            throw error
        })
    let queue = DecisionQueue(client: client) { _ in
        if error == .noKey { throw error }
        return .key("fixture")
    }
    queue.submit(inputs, current: { _ in true }, deliver: { _, _ in Issue.record("Unexpected decision") })
    try await drain(queue)
    #expect(queue.issue == error.message(for: .openAI))
    #expect(queue.retryAfter > Date.now)
    #expect(queue.takeSkipped().map(\.id).sorted() == inputs.map(\.id).sorted())
    #expect(queue.retryAfter == .distantPast)
}

@Test @MainActor func historyKeepsValidAnswersAndNeverResubmitsARefusalOrStaleRevision() async throws {
    var db = testInbox()
    db.items = (0..<4).map { index in
        var item = mail("item-\(index)")
        item.title = "Case \(index)"
        return item
    }
    let inputs = db.items.compactMap(db.candidate)
    try #require(inputs.count == 4)
    let traffic = GroupTraffic()
    traffic.groupResponse = { _ in
        db.items[3].revision = "changed-during-request"
        // One complete answer, one refusal, a duplicate answer and a missing (stale) result.
        return groupedAnswers(
            [0, 2],
            extra: #",{"name":"m1_kind","type":"refusal"},{"name":"m2_request","type":"predicate","probability":0.4}"#)
    }
    let queue = traffic.makeQueue()
    var delivered = [String]()
    try queue.submitExistingMail(
        inputs, current: { db.isCurrent($0) }, deliver: { input, _ in delivered.append(input.id) })
    try await drain(queue)
    #expect(traffic.sizes == [4, 1] && traffic.singles == ["Case 2"])
    #expect(delivered == ["item-0", "item-2"])
    #expect(queue.existingMail?.sorted == 2 && queue.existingMail?.refused == 1)
    #expect(queue.existingMail?.remaining == 0 && queue.skippedCount == 0 && queue.issue == nil)
}

@Test @MainActor func replacingOneActiveRevisionPreservesItsSiblingAndDropsTheOldCallback() async throws {
    let inputs = try groupInputs(2)
    var updated = mail(inputs[0].id)
    updated.title = "Updated"
    updated.revision = "r2"
    let replacement = try #require(testInbox().candidate(updated))
    let traffic = GroupTraffic()
    let queue = traffic.makeQueue()
    var delivered = [DecisionInput]()
    traffic.groupResponse = { [weak queue] _ in
        queue?.submit(replacement, current: { true }, deliver: { _ in delivered.append(replacement) })
        #expect(!Task.isCancelled)
        return groupedAnswers([0, 1])
    }
    queue.submit(inputs, current: { _ in true }, deliver: { input, _ in delivered.append(input) })
    try await drain(queue)
    #expect(traffic.sizes == [2, 1] && traffic.singles == ["Updated"])
    #expect(delivered.count == 2 && delivered.contains(inputs[1]) && delivered.contains(replacement))
    #expect(queue.issue == nil && queue.skippedCount == 0)
}

@Test @MainActor func cancelingAMailboxCancelsOnlyItsOwnBatchAndIgnoresTheLateError() async throws {
    let db = testInbox()
    let inputs = try (0..<4).map { index in
        var item = mail("item-\(index)")
        item.title = "Case \(index)"
        item.mailAccount = index < 2 ? "one@example.org" : "two@example.org"
        return try #require(db.candidate(item))
    }
    let traffic = GroupTraffic()
    let queue = traffic.makeQueue()
    traffic.groupResponse = { [weak queue] subjects in
        if subjects == ["Case 0", "Case 1"] {
            queue?.cancel(source: .gmail, account: "one@example.org")
            #expect(Task.isCancelled)
            throw DecisionError.http(429)
        }
        #expect(subjects == ["Case 2", "Case 3"])
        return groupedAnswers([0, 1])
    }
    var delivered = [String]()
    queue.submit(inputs, current: { _ in true }, deliver: { input, _ in delivered.append(input.id) })
    try await drain(queue)
    #expect(traffic.sizes == [2, 2])
    #expect(delivered == ["item-2", "item-3"])
    #expect(queue.issue == nil && queue.skippedCount == 0 && queue.retryAfter == .distantPast)
}

@Test @MainActor func invalidSingleRetryPausesAndBoundsSkippedArrivals() async throws {
    let inputs = try groupInputs(55)
    let client = Decisions(
        transport: Transport { request in
            let body = try JSON(data: #require(request.httpBody))
            if body["questions"].items.count == Decisions.mailQuestionCount * 2 { return groupedAnswers([0]) }
            return Data("{}".utf8)
        })
    let queue = DecisionQueue(client: client) { _ in .key("fixture") }
    var delivered = [DecisionInput]()
    queue.submit(Array(inputs.prefix(2)), current: { _ in true }, deliver: { input, _ in delivered.append(input) })
    try await drain(queue)
    #expect(delivered == [inputs[0]] && queue.skippedCount == 1)
    #expect(queue.issue == DecisionError.invalid.message(for: .openAI))
    queue.submit(
        Array(inputs.dropFirst(2)), current: { _ in true }, deliver: { _, _ in Issue.record("Retried during cooldown") }
    )
    #expect(queue.count == 0 && queue.skippedCount == 50)
    queue.cancel(id: inputs[2].id)
    let retry = queue.takeSkipped()
    #expect(retry.count == 49 && retry.contains(inputs[1]) && !retry.contains(inputs[2]))
}
