import Foundation
import Testing

@testable import RocketCore

private func fixture() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
}

@Test func googleDesktopRequestsReadOnlyContactsByDefault() throws {
    let json = #"{"installed":{"client_id":"example.apps.googleusercontent.com","client_secret":"sample"}}"#
    #expect(try DesktopClient.read(Data(json.utf8)).secret == "sample")
    #expect(throws: Problem.self) {
        try DesktopClient.read(Data(json.replacingOccurrences(of: "installed", with: "web").utf8))
    }
    #expect(
        GoogleAccess.requestedScopes
            == [GoogleAccess.mail, GoogleAccess.profile, GoogleAccess.contacts, GoogleAccess.otherContacts].joined(
                separator: " "))
    #expect(GoogleAccess.contacts.hasSuffix("/contacts.readonly"))
    #expect(GoogleAccess.otherContacts.hasSuffix("/contacts.other.readonly"))
    for value in [
        "https://lh3.googleusercontent.com.other.org/a", "http://lh3.googleusercontent.com/a",
        "https://a@lh3.googleusercontent.com/a", "file:///tmp/portrait",
    ] {
        #expect(!PhotoContact.trustedPhoto(try #require(URL(string: value))))
    }
}

@Test func photosUseTheConnectedAccountAndUniqueAddresses() async throws {
    let api = Service(
        token: "sample",
        transport: Transport { req in
            let url = try #require(req.url)
            #expect(url.host == "people.googleapis.com")
            #expect(req.httpMethod == "GET")
            if url.path == "/v1/people/me" {
                return Data(
                    #"{"names":[{"displayName":"Owner"}],"photos":[{"url":"https://lh3.googleusercontent.com/me"}],"emailAddresses":[{"value":"ignored@example.com"}]}"#
                        .utf8)
            }
            #expect(url.path == "/v1/people/me/connections")
            if url.query?.contains("pageToken=next") == true {
                return Data(
                    #"{"connections":[{"names":[{"displayName":"Other"}],"emailAddresses":[{"value":"shared@example.com"}]},{"emailAddresses":[{"value":"first@example.com"}],"photos":[{"default":true,"url":"https://lh3.googleusercontent.com/p"}]}]}"#
                        .utf8)
            }
            return Data(
                #"{"connections":[{"names":[{"displayName":"Friend"}],"emailAddresses":[{"value":"SHARED@example.com"},{"value":"friend@example.com"}],"photos":[{"url":"https://tracker.example.com/p"},{"url":"https://lh3.googleusercontent.com/ok","metadata":{"primary":true}}]}],"nextPageToken":"next"}"#
                    .utf8)
        })
    let own = try await api.ownProfile(account: "Owner@example.com")
    #expect(own.email == "owner@example.com" && own.name == "Owner")
    #expect(own.photo?.lastPathComponent == "me")
    let contacts = try await api.googleContacts()
    #expect(contacts.map(\.email).sorted() == ["first@example.com", "friend@example.com"])
    #expect(contacts.compactMap(\.photo).map(\.lastPathComponent) == ["ok"])
}

@Test func gmailReadActionsOnlyChangeUnread() async throws {
    for read in [true, false] {
        let api = Service(
            token: "sample",
            transport: Transport { request in
                #expect(
                    request.url?.absoluteString
                        == "https://gmail.googleapis.com/gmail/v1/users/me/messages/abc123/modify?fields=id")
                #expect(request.httpMethod == "POST")
                let data = try #require(request.httpBody)
                let json = try JSONDecoder().decode([String: [String]].self, from: data)
                #expect(json == [read ? "removeLabelIds" : "addLabelIds": ["UNREAD"]])
                return Data("{}".utf8)
            })
        try await api.modifyLabels(messages: ["abc123"], add: read ? [] : ["UNREAD"], remove: read ? ["UNREAD"] : [])
        await #expect(throws: Problem.self) {
            try await api.modifyLabels(messages: ["../other"], add: ["UNREAD"], remove: [])
        }
    }
}

@Test func gmailArchiveOnlyChangesInboxOnTheSelectedMessages() async throws {
    for archived in [true, false] {
        let service = Service(
            token: "sample",
            transport: Transport { request in
                #expect(
                    request.url?.absoluteString == "https://gmail.googleapis.com/gmail/v1/users/me/messages/batchModify"
                )
                #expect(request.httpMethod == "POST")
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sample")
                let body = try JSONDecoder().decode([String: [String]].self, from: #require(request.httpBody))
                #expect(body == ["ids": ["abc", "123"], archived ? "removeLabelIds" : "addLabelIds": ["INBOX"]])
                return Data()
            })
        try await service.modifyLabels(
            messages: ["abc", "123"], add: archived ? [] : ["INBOX"], remove: archived ? ["INBOX"] : [])
        for invalid in [[], ["../other"], ["abc", ""], ["abc\n"], Array(repeating: "a", count: 1001)] {
            await #expect(throws: Problem.self) {
                try await service.modifyLabels(messages: invalid, add: [], remove: ["INBOX"])
            }
        }
    }
}

private func rejectedRequest(_ body: String, host: String = "gmail.googleapis.com", status: Int = 403) throws
    -> SyncFailure
{
    let url = try #require(URL(string: "https://\(host)/gmail/v1/users/me/profile"))
    let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
    do {
        _ = try Transport.checked(Data(body.utf8), response: response)
        throw Problem("Expected a service error.")
    } catch let failure as SyncFailure {
        return failure
    }
}

@Test func disabledGmailAPIIdentifiesTheProjectWithoutEchoingGoogleErrors() throws {
    let body = #"""
        {"error":{"message":"private detail","errors":[{"reason":"accessNotConfigured"}],
          "details":[{"reason":"SERVICE_DISABLED","domain":"googleapis.com","metadata":{
            "service":"gmail.googleapis.com","consumer":"projects/123456789",
            "activationUrl":"https://untrusted.example.com/"}}]}}
        """#
    let failure = try rejectedRequest(body)
    #expect(failure.localizedDescription.contains("Gmail API"))
    #expect(failure.localizedDescription.contains("123456789"))
    #expect(!failure.localizedDescription.contains("private detail"))
    let library = "https://console.cloud.google.com/apis/library/gmail.googleapis.com"
    #expect(failure.gmailSetupURL?.absoluteString == library + "?project=123456789")
    var retry = SyncRetry()
    retry.failed(failure, now: .now)
    #expect(retry.retryAt == nil)

    let invalid = body.replacingOccurrences(of: "123456789", with: "123&redirect=elsewhere")
    #expect(try rejectedRequest(invalid).gmailSetupURL?.absoluteString == library)
    let legacy = #"{"error":{"errors":[{"reason":"accessNotConfigured"}]}}"#
    #expect(try rejectedRequest(legacy).gmailSetupURL?.absoluteString == library)
    #expect(try rejectedRequest(body, host: "people.googleapis.com").gmailSetupURL == nil)
    #expect(try rejectedRequest(body, status: 401).gmailSetupURL == nil)
}

@Test func gmailSetupRequiresAnExplicitDisabledServiceReason() throws {
    for body in [
        "SERVICE_DISABLED",
        #"{"error":{"message":"accessNotConfigured","errors":[{"reason":"insufficientPermissions"}]}}"#,
        #"{"error":{"details":[{"reason":"SERVICE_DISABLED","metadata":{"service":"people.googleapis.com"}}]}}"#,
    ] {
        guard case .signIn = try rejectedRequest(body) else {
            Issue.record("Expected the standard sign-in error")
            continue
        }
    }
    let limited = #"{"error":{"errors":[{"reason":"userRateLimitExceeded"}]}}"#
    guard case .throttle(60) = try rejectedRequest(limited) else {
        Issue.record("Expected rate limiting")
        return
    }
}

@Test func temporaryErrorsBackOffUntilSignInNeeded() {
    var retry = SyncRetry()
    let now = Date()
    retry.failed(URLError(.notConnectedToInternet), now: now, jitter: 0)
    #expect(retry.retryAt == now.addingTimeInterval(30) && retry.offline)
    retry.failed(URLError(.timedOut), now: now, jitter: 0)
    #expect(retry.retryAt == now.addingTimeInterval(60) && !retry.offline)
    retry.failed(SyncFailure.throttle(1800), now: now, jitter: 0)
    #expect(retry.retryAt == now.addingTimeInterval(1800))
    retry.failed(SyncFailure.signIn, now: now)
    #expect(retry.retryAt == nil)
}

@Test func negativeSentLookupSurvivesRestartAndRequiresSeparateReview() throws {
    var draft = MailDraft()
    draft.to = "test@example.com"
    draft.text = "Review this text"
    draft.attempted = .now
    #expect(throws: Problem.self) { try draft.retryCopy() }
    draft.missingFromSentAt = .now
    let saved = try JSONDecoder().decode(MailDraft.self, from: JSONEncoder().encode(draft))
    #expect(saved.attempted != nil)
    let again = try saved.retryCopy()
    #expect(again.messageID == draft.messageID && again.attempted == nil && again.missingFromSentAt == nil)
    draft.accepted = "gmail-id"
    #expect(throws: Problem.self) { try draft.retryCopy() }
}

@Test func queuedWritesPreserveDraftsWithoutCreatingExtraInboxFiles() throws {
    let folder = fixture()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("inbox.sqlite")
    let writer = InboxWriter(url: file)
    var db = Inbox()
    db.items = Samples.make()
    db.items[0].draft = "Keep this draft"
    writer.enqueue(db) { message in Issue.record("Write failed: \(message)") }
    let saved = try writer.load()
    #expect(saved.items == db.items)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["inbox.sqlite"])
    let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
    #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
}

@Test func invalidReportQuarantinedAndRecoverable() throws {
    let folder = fixture()
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = Persistence(url: folder.appendingPathComponent("inbox.sqlite"))
    let notice = try AgentNotice.parse(["notify", "Test", "Recovered"]) { Data() }
    let queued = try notice.enqueue(in: folder)
    try Data("{malformed".utf8).write(to: queued)
    var rejected = 0
    let found = try store.reports { rejected += 1 }
    #expect(found.isEmpty && rejected == 1)
    #expect(!FileManager.default.fileExists(atPath: queued.path))
    let moved = store.rejectedReports.appendingPathComponent(queued.lastPathComponent)
    try JSONEncoder().encode(notice).write(to: moved)
    try store.retryRejected()
    #expect(try store.reports().values.first?.title == "Test")
}

@Test func explicitRunOutcomesOnlyAlertOnTransitions() throws {
    var inbox = Inbox()
    func run(_ status: String, _ id: Int) throws -> Item {
        try AgentNotice.parse(["notify", "Backup", "Run \(id)", "--thread", "daily", "--status", status]) { Data() }
            .item()
    }
    #expect(throws: Problem.self) {
        try AgentNotice.parse(["notify", "Title", "Body", "--status", "success"]) { Data() }
    }
    inbox.receive([try run("success", 1)])
    #expect(inbox.items.first?.bucket == .inbox)
    inbox.items[0].unread = false
    inbox.receive([try run("success", 2)])
    #expect(inbox.unreadNotifications == 0)
    inbox.receive([try run("failure", 3)])
    #expect(inbox.unreadNotifications == 1 && inbox.items.first?.bucket == .needs)
    inbox.items[0].bucket = .closed
    inbox.items[0].unread = false
    inbox.receive([try run("failure", 4)])
    #expect(inbox.items[0].bucket == .closed && !inbox.items[0].unread)
    inbox.receive([try run("success", 5)])
    #expect(inbox.items[0].reason == "Check recovered" && inbox.unreadNotifications == 1)
    #expect(inbox.items[0].posts.count == 5)
}

@Test func searchIncludesUnsavedSubstringsAndDiscardsStaleHits() async throws {
    let folder = fixture()
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = Persistence(url: folder.appendingPathComponent("inbox.sqlite"))
    let search = InboxSearch()
    var db = Inbox()
    db.items = Samples.make()
    db.items[0].draft = "obsoleteword"
    try store.save(db)
    let index = ConversationIndex(items: db.items, team: [])
    db.items[0].draft = "VisibleText"
    db.items[1].draft = "VisibleText"
    let obsolete = try await search.find("obsoleteword", in: db, generation: 0, index: index)
    #expect(obsolete.isEmpty)
    let newest = try await search.find("IBLEtex", in: db, generation: 0, index: index, limit: 1)
    #expect(newest.count == 1)
    db.items[0].draft = ""
    let changed = try await search.find("IBLEtex", in: db, generation: 1, index: index)
    #expect(changed.map(\.id) == [db.items[1].id])
}

@Test func oldInformationalReportsKeepUnreadAndManualOverrides() throws {
    let decision = InboxDecision(attention: .routine, category: .update, confidence: 0.96, categoryConfidence: 0.9)
    var db = Inbox()
    for reason in ["Codex · " + decision.label, Triage.moved] {
        var report = try AgentNotice.parse(["notify", "News", "Update"]) { Data() }.item()
        report.decision = decision
        report.priority = 1
        report.reason = reason
        db.items.append(report)
    }
    db.normalizeReportRouting()
    #expect(db.items.map(\.bucket) == [.inbox, .needs])
    #expect(db.unreadNotifications == 2)
}

@Test func oauthUsesLoopbackAndRejectsAmbiguousCallbacks() throws {
    let address = try GoogleAccess.authorization(
        clientID: "example", port: 5789, state: "nonce", challenge: "test")
    let fields = try #require(URLComponents(url: address, resolvingAgainstBaseURL: false)?.queryItems)
    let params = Dictionary(uniqueKeysWithValues: fields.map { ($0.name, $0.value ?? "") })
    #expect(address.host == "accounts.google.com")
    #expect(params["redirect_uri"] == "http://127.0.0.1:5789/")
    #expect(params["scope"] == GoogleAccess.requestedScopes)
    #expect(params["access_type"] == "offline" && params["code_challenge_method"] == "S256")
    #expect(params["client_secret"] == nil && params["code_verifier"] == nil)
    func parse(_ query: String) -> GoogleAccess.Callback? {
        GoogleAccess.callback("GET /?\(query) HTTP/1.1", state: "nonce")
    }
    #expect(parse("code=hello%2Bworld&state=nonce") == .granted("hello+world"))
    #expect(parse("state=nonce&error=access_denied") == .denied)
    #expect(parse("code=1&state=other") == nil)
    #expect(parse("code=1&state=nonce&state=other") == nil)
    #expect(parse("code=1&code=2&state=nonce") == nil)
}
@Test func initialGmailReadStateComesFromLabels() throws {
    let msg = ["id": "msg", "payload": ["headers": [["name": "From", "value": "alex@example.org"]]]] as [String: Any]
    for unread in [true, false] {
        var entry = msg
        entry["labelIds"] = unread ? ["INBOX", "UNREAD"] : ["INBOX"]
        let thread = JSON(["messages": [entry]])
        let item = try #require(Service.parseThread(thread, id: "abc"))
        #expect(item.unread == unread)
    }
}

@Test func searchPagesAreDeterministicWhenTimestampsMatch() async throws {
    let search = InboxSearch()
    var inbox = Inbox()
    inbox.items = ["c", "a", "b"].map { id in
        let post = Post("Example", "Common term", at: .distantPast)
        return Item(id: id, source: .local, sender: "Example", title: "Tie", posts: [post], destination: .agent)
    }
    let index = ConversationIndex(items: inbox.items, team: [])
    let page = try await search.find("common", in: inbox, generation: 0, index: index, limit: 2)
    #expect(page.map(\.id) == ["a", "b"])
    let all = try await search.find("common", in: inbox, generation: 0, index: index, limit: 3)
    #expect(all.map(\.id) == ["a", "b", "c"])
    let empty = try await search.find("common", in: inbox, generation: 0, index: index, limit: 0)
    #expect(empty.isEmpty)
}

@Test func otherContactsIncludeProfilesAndOnlyUniqueGooglePhotos() async throws {
    let service = Service(
        token: "sample",
        transport: Transport { request in
            let url = try #require(request.url)
            #expect(url.host == "people.googleapis.com")
            #expect(url.path == "/v1/otherContacts")
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(query.contains(URLQueryItem(name: "readMask", value: "emailAddresses,photos")))
            #expect(
                query.filter { $0.name == "sources" }.compactMap(\.value) == [
                    "READ_SOURCE_TYPE_CONTACT", "READ_SOURCE_TYPE_PROFILE",
                ])
            if query.contains(URLQueryItem(name: "pageToken", value: "second")) {
                return Data(
                    #"""
                    {"otherContacts":[
                      {"emailAddresses":[{"value":"ambiguous@example.com"}],"photos":[{"url":"https://lh3.googleusercontent.com/two"}]},
                      {"emailAddresses":[{"value":"default@example.com"}],"photos":[{"default":true,"url":"https://lh3.googleusercontent.com/none"}]},
                      {"emailAddresses":[{"value":"tracker@example.com"}],"photos":[{"url":"https://tracker.example.org/pixel"}]}
                    ]}
                    """#.utf8)
            }
            return Data(
                #"""
                {"otherContacts":[
                  {"emailAddresses":[{"value":"AMBIGUOUS@example.com"}],"photos":[{"url":"https://lh3.googleusercontent.com/one"}]},
                  {"emailAddresses":[{"value":"Friend@Example.com"}],"photos":[
                    {"metadata":{"primary":true},"default":true,"url":"https://lh3.googleusercontent.com/default"},
                    {"url":"https://lh3.googleusercontent.com/profile"}]}
                ],"nextPageToken":"second"}
                """#.utf8)
        })
    let result = try await service.googleContacts(other: true)
    #expect(result.map(\.email) == ["friend@example.com"])
    #expect(result.first?.photo?.lastPathComponent == "profile")
}
