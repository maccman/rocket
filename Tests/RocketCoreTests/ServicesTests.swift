import Foundation
import Testing

@testable import RocketCore

private func mock(_ reply: @escaping @Sendable (URLRequest) throws -> String) -> Service {
    Service(
        token: "test-only",
        transport: Transport { request in
            #expect(request.url?.scheme == "https")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-only")
            return try Data(reply(request).utf8)
        })
}
private func payload(_ request: URLRequest) throws -> JSON {
    #expect(request.httpMethod == "POST")
    return try JSON(data: #require(request.httpBody))
}

@Test func sampleHasNoDestination() {
    for item in Samples.make() {
        #expect(throws: Problem.self) { try MailDraft(reply: item, from: "me@example.org", all: true) }
    }
}

@Test func gmailThreadAndReply() async throws {
    let service = mock { request in
        switch request.url?.lastPathComponent {
        case "profile": return #"{"emailAddress":"me@example.org","historyId":"1"}"#
        case "labels": return "{}"
        case "threads": return #"{"threads":[{"id":"thread1"}]}"#
        case "thread1":
            return #"""
                {"messages":[{"id":"m1","internalDate":"1780000000000","payload":{
                  "headers":[{"name":"From","value":"Priya Shah <priya@example.org>"},{"name":"Subject","value":"Re: Help"},
                             {"name":"Message-ID","value":"<test@example.org>"}],
                  "parts":[{"mimeType":"text/plain","body":{"data":"SGVsbG8_"}}]}},
                  {"id":"m2","labelIds":["DRAFT"],"snippet":"Ignore me"}]}
                """#
        case "sendAs":
            #expect(request.httpMethod == "GET")
            return #"""
                {"sendAs":[
                  {"sendAsEmail":"other@example.org","displayName":"Other","isDefault":true},
                  {"sendAsEmail":"ME@example.org","displayName":"Sam Taylor","isPrimary":true}]}
                """#
        case "send":
            let body = try payload(request)
            #expect(body["threadId"].text == "thread1")
            let content = String(decoding: try #require(Data(urlEncoded: body["raw"].text)), as: UTF8.self)
            #expect(content.hasPrefix("From: Sam Taylor <me@example.org>\r\n"))
            #expect(content.contains("To: priya@example.org\r\n"))
            #expect(content.contains("In-Reply-To: <test@example.org>"))
            #expect(content.contains(Data("Looks good".utf8).base64EncodedString()))
            return #"{"id":"sent1","threadId":"thread1"}"#
        default: throw Problem("Unexpected path")
        }
    }
    let list = try await service.syncMail(previous: nil, known: []).items
    let item = try #require(list.first)
    #expect(item.sender == "Priya Shah")
    #expect(item.preview == "Hello?")
    #expect(item.posts.count == 1)
    let sender = try await service.mailSender(account: item.mailAccount)
    var reply = try MailDraft(reply: item, from: sender.email, all: false)
    reply.text = "Looks good"
    let draft = try reply.prepared(people: [], account: sender.email)
    let sent = try await service.deliver(draft, senderName: sender.name)
    #expect(sent.id == "sent1" && sent.thread == "thread1")
}

@Test func gmailSenderUsesOnlyTheMatchingOwnerProfileWhenThePrimaryNameIsEmpty() async throws {
    let account = "me@example.org"
    let api = mock { request in
        #expect(request.httpMethod == "GET")
        if request.url?.path == "/v1/people/me" { throw SyncFailure.signIn }
        #expect(request.url?.path == "/gmail/v1/users/me/settings/sendAs")
        return #"{"sendAs":[{"sendAsEmail":"me@example.org","isPrimary":true,"displayName":" "}]}"#
    }
    let owner = PhotoContact(email: account, name: "Sam Taylor")
    let cached = try await api.mailSender(account: account, profile: owner)
    #expect(cached.email == account && cached.name == "Sam Taylor")
    let other = PhotoContact(email: "other@example.org", name: "Another Owner")
    let missing = try await api.mailSender(account: account, profile: other)
    #expect(missing.email == account && missing.name == nil)
}

@Test func missingGmailSettingsCanOnlyFallBackToTheKnownMailbox() async throws {
    let api = mock { request in
        #expect(request.url?.lastPathComponent == "sendAs")
        throw URLError(.timedOut)
    }
    let owner = PhotoContact(email: "me@example.org", name: "Sam Taylor")
    let cached = try await api.mailSender(account: owner.email, profile: owner)
    #expect(cached.email == owner.email && cached.name == owner.name)
    let bare = try await api.mailSender(account: owner.email)
    #expect(bare.email == owner.email && bare.name == nil)
    await #expect(throws: Problem.self) { try await api.mailSender(account: nil, profile: owner) }
}

@Test func invalidReplyHeadersAndBlankMessagesAreRejected() {
    func reply(to: String = "a@example.org", id: String = "<x>", text: String = "ok") throws -> MailDraft {
        var item = Item(
            id: "1", source: .gmail, sender: "Sam", title: "Update", posts: [Post("Sam", "Ready?")],
            destination: .gmail(thread: "1", to: to, messageID: id, subject: "Update"))
        item.draft = text
        return try MailDraft(reply: item, from: "me@example.org", all: false)
            .prepared(people: [], account: "me@example.org")
    }
    #expect(throws: Problem.self) { try reply(to: "a@example.org\r\nCc: b@example.org") }
    #expect(throws: Problem.self) { try reply(id: "<x>\r\nBcc: another") }
    #expect(throws: Problem.self) { try reply(text: "  ") }
}
