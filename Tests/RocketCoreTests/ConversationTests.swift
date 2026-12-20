import Foundation
import Testing

@testable import RocketCore

private let support = "support@studio.example"
private let anna = "anna@pine.example"
private let maya = "maya@studio.example"
private let finance = "finance@studio.example"

private func mailbox(linked: Bool = false) -> Inbox {
    var inbox = Inbox()
    inbox.mailboxes = [Mailbox(email: support, cursor: "7")]
    inbox.directory = Array(Samples.members.prefix(2))
    inbox.teammates = [maya, finance]
    var root = Samples.support()
    let posts = root.posts
    root.id = inbox.mailboxes[0].threadID("customer")
    root.posts = [posts[0], posts[3]]
    root.revision = posts[3].id
    root.destination = .gmail(thread: "customer", to: anna, messageID: posts[3].mail!.messageID, subject: root.title)
    inbox.items = [root]
    if linked {
        var team = root
        team.id = inbox.mailboxes[0].threadID("team")
        team.title = "Team · November invoice"
        team.posts = [posts[1], posts[2], posts[4]]
        team.posts[0].mail?.teamReference = Envelope.reference(posts[0].mail!.messageID)
        team.revision = posts[4].id
        team.destination = .gmail(thread: "team", to: maya, messageID: posts[4].mail!.messageID, subject: team.title)
        inbox.items.append(team)
    }
    return inbox
}

private func decoded(_ draft: MailDraft) throws -> String {
    let data = try #require(Data(urlEncoded: draft.raw()))
    return String(decoding: data, as: UTF8.self)
}

@Test func teamAndEmailHaveSeparateTransportAndText() throws {
    var db = mailbox()
    let original = db.items[0].posts[0]
    let reply = Audience.customer(postID: original.id)
    db.items[0].write("For Maya only", for: .team)
    db.items[0].write("Hello Anna", for: reply)
    db.items[0].write("Different question", for: .customer(postID: db.items[0].posts[1].id))
    let c = db.conversation(for: db.items[0])
    let team = try c.draft(for: .team)
    #expect(try db.verifiedConversationDraft(team) == team)
    #expect(team.thread == nil && team.parent == nil && team.references.isEmpty)
    #expect(team.to == [finance, maya].joined(separator: ", "))
    #expect(team.body == "For Maya only")
    let privateWire = try decoded(team)
    #expect(privateWire.contains("X-Rocket-Team-V1: "))
    #expect(!privateWire.contains("In-Reply-To") && !privateWire.contains(anna))
    let customer = try c.draft(for: reply)
    #expect(try db.verifiedConversationDraft(customer) == customer)
    #expect(customer.to == anna && customer.cc.isEmpty && customer.files.isEmpty)
    #expect(customer.thread == "customer" && customer.parent == original.mail?.messageID)
    #expect(customer.references == [original.mail!.messageID])
    #expect(customer.body == "Hello Anna")
    let publicWire = try decoded(customer)
    #expect(!publicWire.contains("X-Rocket-Team"))
    #expect(customer.bcc == [finance, maya])
    #expect(publicWire.contains("Bcc: " + finance + ",\r\n " + maya))
    #expect(!publicWire.contains("Cc: "))
}

@Test func mixedTimelineLinksOnlyTheCorrectMessages() throws {
    var db = mailbox(linked: true)
    db.items[0].write("Sure", for: .team)
    let c = db.conversation(for: db.items[0])
    #expect(c.posts.map(\.id) == Samples.support().posts.map(\.id))
    #expect(c.posts.filter(c.internalPost).count == 3)
    #expect(c.visible(to: anna) == db.items[0].posts)
    #expect(c.visible(to: maya).isEmpty && c.visible(to: support).isEmpty)
    #expect(c.contact(c.posts[2])?.kind == .agent)
    #expect(ConversationIndex(items: db.items, team: db.team).latest(in: c.item)?.id == c.posts.last?.id)
    let next = try c.draft(for: .team)
    #expect(next.thread == "team" && next.parent == c.posts.last?.mail?.messageID)
    db.items[0].teamTo = [maya]
    let narrower = try db.conversation(for: db.items[0]).draft(for: .team)
    #expect(narrower.thread == nil && narrower.parent == nil && narrower.to == maya)
    #expect(throws: Problem.self) { try db.verifiedConversationDraft(next) }
}

@Test func forgedAmbiguousOrUntrustedTeamMailStaysSeparate() {
    let db = mailbox(linked: true)
    func linked(_ modified: Inbox) -> Bool { !modified.conversation(for: modified.items[0]).linked.isEmpty }
    #expect(linked(db))
    var changed = db
    changed.items[1].posts[0].mail?.authenticated = false
    #expect(!linked(changed))
    changed = db
    changed.items[1].posts[1].mail?.uncertainAudience = true
    #expect(!linked(changed))
    changed = db
    changed.items[1].posts[2].mail?.teamReference = String(repeating: "0", count: 64)
    #expect(!linked(changed))
    changed = db
    changed.items[1].mailAccount = "sales@studio.example"
    #expect(!linked(changed))
    changed = db
    changed.items[1].posts.append(db.items[0].posts[0])
    #expect(!linked(changed))
    changed = db
    var second = changed.items[0]
    second.id = "gmail:duplicate"
    changed.items.append(second)
    #expect(!linked(changed))
    changed = db
    changed.teammates = [maya]
    #expect(!linked(changed))
    #expect(changed.conversation(for: changed.items[1]).customers.isEmpty)
}

@Test func recipientAndDraftRevalidation() throws {
    var db = mailbox()
    let target = Audience.customer(postID: db.items[0].posts[0].id)
    db.items[0].write("Internal", for: .team)
    db.items[0].write("Thanks", for: target)
    let c = db.conversation(for: db.items[0])
    let team = try c.draft(for: .team)
    let letter = try c.draft(for: target)
    var injected = letter
    injected.cc = maya
    #expect(throws: Problem.self) { try db.verifiedConversationDraft(injected) }
    db.directory?[0].kind = .group
    #expect(throws: Problem.self) { try db.verifiedConversationDraft(team) }
    db.directory?[0].kind = .human
    db.teammates?.remove(maya)
    #expect(throws: Problem.self) { try db.verifiedConversationDraft(team) }
    db.items[0].revision = "changed"
    #expect(throws: Problem.self) { try db.verifiedConversationDraft(letter) }
    db.items[0].revision = c.item.revision
    db.items[0].write("Modified", for: target)
    #expect(throws: Problem.self) { try db.verifiedConversationDraft(letter) }
    db.items[0].write("Thanks", for: target)
    db.mailboxes[0].email = "another@studio.example"
    #expect(throws: Problem.self) { try db.verifiedConversationDraft(letter) }
}

@Test func eachCustomerSeesOnlyMailTheyParticipatedIn() throws {
    var db = mailbox()
    let other = "other@example.org"
    db.items[0].posts[1].mail = Envelope(
        from: other, to: [support], cc: [], replyTo: [anna],
        messageID: "<another@example.org>", references: [], attachments: [])
    db.items[0].notes = [Post("Me", "Not part of the conversation")]
    let reply = Audience.customer(postID: db.items[0].posts[1].id)
    db.items[0].write("A reply", for: reply)
    let c = db.conversation(for: db.items[0])
    #expect(c.customers == [other, anna])
    #expect(c.visible(to: anna) == [c.posts[0]])
    #expect(c.visible(to: other) == [c.posts[1]])
    #expect(throws: Problem.self) { try c.draft(for: reply) }
}

@Test func strictGmailAudienceParsing() throws {
    let tag = String(repeating: "f", count: 64)
    func parse(_ extra: [String: String]) throws -> Post {
        var fields = [
            "From": maya, "To": support, "Subject": "Team", "X-Rocket-Team-V1": tag,
            "Message-ID": "<private@studio.example>",
            "Authentication-Results": "mx.google.com; dmarc=pass header.from=studio.example",
        ]
        fields.merge(extra, uniquingKeysWith: { _, new in new })
        let headers = fields.map { ["name": $0.key, "value": $0.value] }
        let message: [String: Any] = ["id": "incoming", "payload": ["headers": headers]]
        return try #require(
            Service.parseThread(JSON(["messages": [message]]), id: "team", account: support)?.posts.first)
    }
    let post = try parse([:])
    #expect(post.mail?.teamReference == tag)
    #expect(Conversation.internalPost(post, account: support, members: [maya]))
    for fields in [["Cc": "unknown, " + finance], ["Bcc": anna], ["Reply-To": maya + ", malformed"], ["Cc": anna]] {
        let unclear = try parse(fields)
        #expect(!Conversation.internalPost(unclear, account: support, members: [maya, finance]))
    }
}

@Test func scopedDraftPersistenceAndRefresh() throws {
    var db = mailbox()
    let target = Audience.customer(postID: db.items[0].posts[0].id)
    var fresh = db.items[0]
    fresh.revision = "new"
    fresh.teamTo = nil
    db.items[0].write("Private", for: .team)
    db.items[0].write("Reply", for: target)
    db.merge([fresh])
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = Persistence(url: dir.appendingPathComponent("db.sqlite"))
    try store.save(db)
    let loaded = try store.load()
    #expect(loaded.team == db.team)
    #expect(loaded.items[0].teamTo == [maya, finance])
    #expect(loaded.items[0].text(for: .team) == "Private")
    #expect(loaded.items[0].text(for: target) == "Reply")
    #expect(loaded.items[0].revision == "new")
}

@Test func simulationCannotReachDeliveryOrCopyPrivateText() throws {
    var item = Samples.support()
    let target = Audience.customer(postID: item.posts[3].id)
    item.write("Internal note", for: .team)
    item.write("Public response", for: target)
    var db = mailbox()
    db.items = [item]
    let draft = try db.conversation(for: item).draft(for: target)
    #expect(throws: Problem.self) { try db.verifiedConversationDraft(draft) }
    try item.simulate(draft)
    #expect(item.text(for: .team) == "Internal note" && item.text(for: target).isEmpty)
    let posted = try db.conversation(for: item).draft(for: .team)
    try item.simulate(posted)
    let c = db.conversation(for: item)
    #expect(c.visible(to: anna).last?.text == "Public response")
    #expect(c.posts.last?.text == "Internal note")
    #expect(throws: Problem.self) { try item.simulate(posted) }
}

@Test func trackedRequestsKeepActionsAndOutcomesSeparateFromAIMail() throws {
    let examples = Samples.make()
    var budget = try #require(examples.first { $0.id == "sample-budget" })
    #expect(budget.requests.map(\.status) == [.review, .waiting])
    let first = try #require(budget.requests.first)
    try budget.resolveSample(first, text: "Approve the smaller increase.")
    #expect(budget.requests.map(\.status) == [.resolved, .waiting])
    #expect(budget.requests.first?.outcome == "Approve the smaller increase.")
    #expect(throws: Problem.self) { try budget.resolveSample(first, text: "Duplicate") }
    let suggested = try #require(examples.first { $0.decision?.category == .review })
    #expect(suggested.requests.isEmpty)
}

private func externalPost(_ sender: String, to: [String] = [support], cc: [String] = []) -> Post {
    var post = Post(sender, "This is the original email.")
    post.mail = Envelope(
        from: sender, to: to, cc: cc, replyTo: [sender],
        messageID: "<\(post.id)@external.example>", references: [], attachments: [])
    return post
}

@Test func switchingToTeamPreselectsOnlyTeammatesOnTheLatestEmail() throws {
    var db = mailbox()
    let earlier = externalPost(anna, cc: [finance])
    var latest = externalPost(anna, to: [maya, support], cc: ["guest@studio.example"])
    latest.mail?.authenticated = false
    db.items[0].posts = [earlier, latest]
    db.items[0].teamTo = nil
    let conversation = db.conversation(for: db.items[0])
    var selection = ComposerSelection()
    #expect(selection.current(in: conversation) == .customer(postID: latest.id))
    selection.select(.team)
    let mode = try #require(selection.current(in: conversation))
    let recipients = try #require(conversation.displayedRecipients(for: mode))
    #expect(recipients.to == [maya] && recipients.cc.isEmpty && recipients.bcc.isEmpty)
    #expect(ReplyRecipientReview(in: conversation, for: mode).selected == [maya])
    db.items[0].write("Private question", for: mode, recipients: recipients)
    let draft = try db.conversation(for: db.items[0]).draft(for: mode)
    #expect(draft.to == maya && draft.thread == nil && draft.parent == nil)
    #expect(try db.verifiedConversationDraft(draft) == draft)

    let reply = try #require(conversation.recipients(for: .customer(postID: earlier.id)))
    #expect(reply.cc == [finance] && reply.bcc.isEmpty)

    db.items[0].posts.append(externalPost(anna, cc: [finance]))
    let changed = db.conversation(for: db.items[0])
    #expect(changed.displayedRecipients(for: .team) == recipients && changed.recipientsChanged(for: .team))
    #expect(throws: Problem.self) { try changed.draft(for: .team) }
}

@Test func teamDefaultsRespectSelectionsAndPrivateDiscussions() {
    var db = mailbox(linked: true)
    db.items[0].posts.append(externalPost(anna, cc: [maya]))
    var discussion = externalPost(finance)
    discussion.mail?.authenticated = true
    discussion.mail?.teamReference = db.items[1].posts[0].mail?.teamReference
    db.items[1].posts = [discussion]
    db.items[0].teamTo = nil
    #expect(db.conversation(for: db.items[0]).teamRecipients == [finance])
    db.items[0].teamTo = [maya]
    #expect(db.conversation(for: db.items[0]).teamRecipients == [maya])
    db.items.removeLast()
    db.items[0].teamTo = []
    #expect(db.conversation(for: db.items[0]).teamRecipients.isEmpty)
}

@Test func teamDefaultsSkipUnclearMailAndUnverifiedSenders() {
    var db = mailbox()
    db.items[0].teamTo = nil
    var latest = externalPost(maya, to: [support, anna], cc: [finance, finance])
    latest.mail?.authenticated = false
    db.items[0].posts = [latest]
    #expect(db.conversation(for: db.items[0]).teamRecipients == [finance])
    db.items[0].posts[0].mail?.authenticated = true
    #expect(db.conversation(for: db.items[0]).teamRecipients == [finance, maya])
    db.items[0].posts[0].mail?.uncertainAudience = true
    #expect(db.conversation(for: db.items[0]).teamRecipients.isEmpty)
    db.items[0].posts = [externalPost(anna, to: [maya])]
    #expect(db.conversation(for: db.items[0]).teamRecipients.isEmpty)
}

@Test func externalCopyVisibilityIsSpecificToOneCustomer() throws {
    var db = mailbox(linked: true)
    let target = Audience.customer(postID: db.items[0].posts[1].id)
    db.items[0].write("Email body", for: target)
    db.items[0].posts[0] = externalPost(anna, cc: [maya, "bystander@other.example"])
    db.items[0].posts.append(externalPost("someone@other.example", cc: [finance]))
    db.items[0].teamTo = [maya, finance, maya]
    let conversation = db.conversation(for: db.items[0])
    let draft = try conversation.draft(for: target)
    #expect(draft.to == anna && draft.cc == maya && draft.bcc == [finance])
    #expect(draft.body == "Email body")
    let frozen = try JSONDecoder().decode(MailDraft.self, from: JSONEncoder().encode(draft))
    #expect(try db.verifiedConversationDraft(frozen) == draft)
    #expect(!conversation.visible(to: anna).contains(where: { $0.mail?.participants.contains(finance) == true }))
    db.items[0].teamTo = []
    let withoutTeam = try db.conversation(for: db.items[0]).draft(for: target)
    #expect(withoutTeam.to == anna && withoutTeam.cc.isEmpty && withoutTeam.bcc.isEmpty)
    #expect(throws: Problem.self) { try db.verifiedConversationDraft(draft) }
}

@Test func externalDeliveryHasExactHeadersAndNoTeamHistory() async throws {
    var db = mailbox(linked: true)
    let origin = externalPost(anna, to: [support, maya], cc: ["another@other.example"])
    db.items[0].posts.append(origin)
    let target = Audience.customer(postID: origin.id)
    db.items[0].write("Customer message", for: target)
    db.items[0].write("Private draft", for: .team)
    let draft = try db.conversation(for: db.items[0]).draft(for: target)
    let service = Service(
        token: "test-only",
        transport: Transport { request in
            let payload = try JSON(data: #require(request.httpBody))
            #expect(payload["threadId"].text == "customer")
            let wire = try #require(Data(urlEncoded: payload["raw"].text))
            let parts = String(decoding: wire, as: UTF8.self).components(separatedBy: "\r\n\r\n")
            let headers = parts[0].components(separatedBy: "\r\n")
            #expect(headers.contains("From: Studio Support <\(support)>"))
            #expect(headers.contains("To: " + anna))
            #expect(parts[0].contains("Cc: another@other.example,\r\n " + maya + "\r\n"))
            #expect(headers.contains("Bcc: " + finance))
            #expect(!parts[0].contains("Cc: " + finance))
            #expect(!parts[0].contains("X-Rocket-Team"))
            #expect(Data(base64Encoded: parts.last ?? "") == Data("Customer message".utf8))
            return Data(#"{"id":"sent", "threadId":"customer"}"#.utf8)
        })
    let sent = try await service.deliver(db.verifiedConversationDraft(draft), senderName: "Studio Support")
    #expect(sent.id == "sent")
}

@Test func copyPlanCannotExpandToDirectoryOrChangeAfterReview() throws {
    var db = mailbox()
    let origin = externalPost(anna, cc: [maya])
    let audience = Audience.customer(postID: origin.id)
    db.items[0].posts.append(origin)
    db.items[0].teamTo = nil
    db.items[0].write("Reviewed reply", for: audience)
    let existing = try db.conversation(for: db.items[0]).draft(for: audience)
    #expect(existing.cc == maya && existing.bcc.isEmpty)
    db.items[0].teamTo = [finance, maya]
    #expect(throws: Problem.self) { try db.verifiedConversationDraft(existing) }
    let mixed = try db.conversation(for: db.items[0]).draft(for: audience)
    #expect(mixed.cc == maya && mixed.bcc == [finance])
    db.teammates?.remove(finance)
    #expect(throws: Problem.self) { try db.verifiedConversationDraft(mixed) }
    #expect(throws: Problem.self) { try db.conversation(for: db.items[0]).draft(for: audience) }
}

@Test func blindCopiesRejectOverlapsInjectionAndExcessRecipients() throws {
    var db = mailbox()
    let target = Audience.customer(postID: db.items[0].posts[0].id)
    db.items[0].write("Email", for: target)
    let reviewed = try db.conversation(for: db.items[0]).draft(for: target)
    for invalid in [
        [anna], [support], [maya, maya], ["bad@studio.example\r\nCc: evil@studio.example"],
        (0..<100).map { "copy\($0)@test.example" },
    ] {
        var draft = reviewed
        draft.intent = MailIntent(
            root: db.items[0].id, revision: db.items[0].revision, audience: target,
            teamReference: nil, blindCopies: invalid)
        #expect(throws: Problem.self) { try draft.raw() }
    }
    var promoted = reviewed
    promoted.cc = maya
    #expect(throws: Problem.self) { try promoted.raw() }
}

@Test func simulationKeepsBlindCopiesOutOfCustomerViewAndLaterReplies() throws {
    var item = try #require(Samples.make().first { $0.sender == "Dana Ruiz" })
    let target = Audience.customer(postID: item.posts[0].id)
    let draft = try Conversation(item: item, linked: [], team: []).draft(for: target)
    #expect(draft.cc == maya && draft.bcc == [finance])
    try item.simulate(draft)
    let c = Conversation(item: item, linked: [], team: [])
    let sent = try #require(c.visible(to: draft.to).last?.mail)
    #expect(sent.cc == [maya] && !sent.participants.contains(finance))
    #expect(c.copies(for: target) == ReplyCopies(cc: [maya], bcc: [finance]))
}

@Test func bubbleGroupsKeepSenderAudienceAndDaySeparate() throws {
    let item = Samples.support()
    let c = Conversation(item: item, linked: [], team: [])
    let calendar = Calendar.current
    let noon = try #require(calendar.date(bySettingHour: 12, minute: 0, second: 0, of: .now))
    var first = item.posts[1]
    first.date = noon
    var next = first
    next.id = "another-team-message"
    next.date = noon.addingTimeInterval(30)
    #expect(c.groups(first, with: next))
    #expect(!c.groups(next, with: first))
    next.date = noon.addingTimeInterval(300)
    #expect(!c.groups(first, with: next))
    next = item.posts[2]
    next.date = noon.addingTimeInterval(30)
    #expect(!c.groups(first, with: next))
    next = first
    next.mail?.teamReference = "different-thread"
    #expect(!c.groups(first, with: next))
    var external = item.posts[0]
    external.date = noon
    #expect(!c.groups(external, with: external))
    next = first
    next.date = calendar.startOfDay(for: noon)
    first.date = next.date.addingTimeInterval(-20)
    #expect(!c.groups(first, with: next))
}

@Test func volunteeringIsPrivateAndNewTeamMailInvalidatesCustomerReview() throws {
    var db = mailbox(linked: true)
    let original = db.items[0].posts[1]
    let audience = Audience.customer(postID: original.id)
    db.items[0].write("Here is the invoice.", for: audience)
    let reviewed = try db.conversation(for: db.items[0]).draft(for: audience)
    var volunteer = db.items[1].posts[0]
    volunteer.date = .now
    volunteer.id = "claim"
    volunteer.text = Conversation.ownershipNote
    db.items[1].posts.append(volunteer)
    db.items[1].revision = volunteer.id
    let updated = db.conversation(for: db.items[0])
    #expect(updated.replyOwner == "Maya Chen")
    #expect(!updated.visible(to: anna).contains(volunteer))
    #expect(throws: Problem.self) { try db.verifiedConversationDraft(reviewed) }
    var external = original
    external.date = volunteer.date.addingTimeInterval(1)
    external.id = "follow-up"
    external.text = Conversation.ownershipNote
    db.items[0].posts.append(external)
    #expect(db.conversation(for: db.items[0]).replyOwner == nil)
}

@Test func readingPositionSurvivesNewRootAndTeamRevisions() {
    var db = mailbox(linked: true)
    let original = db.conversation(for: db.items[0]).posts
    db.items[0].lastReadPostID = original[0].id
    var update = db.items[0]
    update.lastReadPostID = nil
    update.revision = "new"
    update.posts.append(Post("Anna", "More detail", id: "new"))
    db.merge([update])
    let posts = db.conversation(for: db.items[0]).posts
    let unread = UnreadRange(item: db.items[0], posts: posts)
    #expect(unread?.first == original[1].id)
    #expect(unread?.latest == "new")
}

@Test func linkedSearchUsesLiveTextAndTheRootFilters() async throws {
    var db = mailbox(linked: true)
    db.items[0].unread = false
    db.items[1].unread = true
    db.items[0].draft = "rootonly sharedterm"
    db.items[1].draft = "teamonly sharedterm"
    let search = InboxSearch()
    let first = ConversationIndex(items: db.items, team: db.team)
    let results = try await search.find("sharedterm", in: db, generation: 0, index: first)
    #expect(results.map(\.id) == [db.items[0].id])
    let mixed = try await search.find("teamonly rootonly", in: db, generation: 0, index: first)
    #expect(mixed.isEmpty)
    var unread = InboxFilters()
    unread.unreadOnly = true
    let excluded = try await search.find("teamonly", in: db, generation: 0, filters: unread, index: first)
    #expect(excluded.isEmpty)
    db.items[1].draft = "Changed in café"
    let refreshed = ConversationIndex(items: db.items, team: db.team, reusing: first)
    let changed = try await search.find("CAFE\u{301}", in: db, generation: 1, index: refreshed)
    #expect(changed.map(\.id) == [db.items[0].id])
    let stale = try await search.find("teamonly", in: db, generation: 1, index: refreshed)
    #expect(stale.isEmpty)
}

@Test func linksRevalidateHeadersAndMembershipEvenAtTheSameRevision() {
    var db = mailbox(linked: true)
    let first = ConversationIndex(items: db.items, team: db.team)
    #expect(first.parent[db.items[1].id] == db.items[0].id)
    let changed = ConversationIndex(items: db.items, team: [], reusing: first)
    #expect(changed.parent.isEmpty)
    db.items[1].posts[0].mail?.uncertainAudience = true
    let updated = ConversationIndex(items: db.items, team: db.team, reusing: first)
    #expect(updated.parent.isEmpty && updated.discussions.isEmpty)
}

@Test func linkedActivityOrdersOnlyVisibleRootConversations() throws {
    var db = mailbox(linked: true)
    let root = db.items[0]
    let team = db.items[1]
    var other = try AgentNotice.parse(["notify", "Batch", "Complete"]) { Data() }.item()
    other.posts[0].date = root.date.addingTimeInterval(team.date.timeIntervalSince(root.date) / 2)
    db.items.append(other)
    for i in db.items.indices { db.items[i].unread = true }
    let index = ConversationIndex(items: db.items, team: db.team)
    #expect(db.filtered(newest: true, index: index).map(\.id) == [root.id, other.id])
    #expect(db.filtered(index: index, including: \.isNotification).map(\.id) == [other.id])
    #expect(InboxOverview(inbox: db, index: index).unread == 2)
}

@Test func composerFollowsNewestAudienceUntilExplicitlyTargeted() throws {
    var db = mailbox(linked: true)
    let original = db.conversation(for: db.items[0])
    let latest = try #require(original.latestReply)
    #expect(latest == .customer(postID: db.items[0].posts[1].id))
    #expect(original.defaultAudience == .team)
    let internalMail = db.conversation(for: db.items[1])
    #expect(internalMail.latestReply == nil && internalMail.defaultAudience == .team)
    var selection = ComposerSelection()
    selection.select(latest)
    let sam = externalPost("sam@example.org")
    db.items[0].posts.append(sam)
    let changed = db.conversation(for: db.items[0])
    #expect(changed.defaultAudience == .customer(postID: sam.id))
    #expect(selection.current(in: changed) == latest)
    selection.select(.team)
    #expect(selection.current(in: changed) == .team)
    #expect(selection.reply(in: changed) == latest)
    var sent = sam
    sent.mine = true
    sent.id = "outgoing"
    sent.date = sam.date.addingTimeInterval(1)
    db.items[0].posts.append(sent)
    #expect(db.conversation(for: db.items[0]).latestReply == .customer(postID: sam.id))
}

@Test func noTeamAndUnclearMailNeverTargetAnEarlierSenderAutomatically() throws {
    var db = mailbox()
    db.teammates = []
    db.items[0].teamTo = nil
    let mail = db.conversation(for: db.items[0])
    #expect(mail.members.isEmpty && mail.defaultAudience == mail.latestReply)
    var unknown = externalPost("other@example.org")
    unknown.mail?.uncertainAudience = true
    db.items[0].posts.append(unknown)
    let changed = db.conversation(for: db.items[0])
    let reply = try #require(changed.latestReply)
    #expect(reply == .customer(postID: unknown.id))
    #expect(changed.recipients(for: reply) == nil)
    #expect(changed.recipients(for: reply, senderOnly: true) == nil)
    db.items[0].posts = [Post("You", "Sent", mine: true)]
    #expect(db.conversation(for: db.items[0]).defaultAudience == nil)
}

@Test func sentFollowUpsUseOnlyTheLatestEnvelopeAndKeepDraftRecipientsStable() throws {
    var db = mailbox()
    db.items[0].teamTo = nil
    var first = externalPost(support, to: ["earlier@example.org"])
    first.mine = true
    var last = externalPost(support, to: [anna, support, anna], cc: [anna, maya, "pat@example.org"])
    last.mine = true
    db.items[0].posts = [first, last]
    let c = db.conversation(for: db.items[0])
    let target = try #require(c.defaultAudience)
    #expect(c.teamRecipients == [maya])
    let recipients = try #require(c.recipients(for: target))
    #expect(recipients.to == [anna] && recipients.cc == ["pat@example.org", maya] && recipients.bcc.isEmpty)
    var selection = ComposerSelection()
    selection.select(target)
    let sam = Mention(email: "sam@example.org", name: "Sam", handle: "sam", team: false, agent: false)
    db.items[0] = try c.mentioning(sam, in: target, text: "Can @sam join?").item
    let edited = db.conversation(for: db.items[0])
    let draft = try edited.draft(for: target)
    #expect(draft.parent == last.mail?.messageID && draft.to == anna)
    #expect(draft.cc == "pat@example.org, sam@example.org" && draft.bcc == [maya])
    #expect(try db.verifiedConversationDraft(draft) == draft)
    let incoming = externalPost(anna)
    db.items[0].posts.append(incoming)
    db.items[0].revision = incoming.id
    #expect(throws: Problem.self) { try db.verifiedConversationDraft(draft) }
    #expect(db.conversation(for: db.items[0]).defaultAudience == target)
    db.items[0].write("", for: target)
    let answered = db.conversation(for: db.items[0])
    #expect(selection.current(in: answered) == .customer(postID: incoming.id))
}

@Test func sentFollowUpsRequireAVerifiedOutgoingRecipient() throws {
    var db = mailbox()
    db.teammates = []
    db.items[0].teamTo = nil
    var valid = externalPost(support, to: [anna])
    valid.mine = true
    var unclear = valid
    unclear.id = "unclear"
    unclear.mail?.uncertainAudience = true
    var privatePost = valid
    privatePost.mail?.teamReference = "private"
    var alias = externalPost("other@example.org", to: [anna])
    alias.mine = true
    var selfOnly = externalPost(support)
    selfOnly.mine = true
    for post in [unclear, privatePost, alias, selfOnly] {
        db.items[0].posts = [valid, post]
        #expect(db.conversation(for: db.items[0]).defaultAudience == nil)
    }
}

@Test func replyAllUsesOnlyTheSelectedEnvelopeAndProtectsPrivateCopies() throws {
    var db = mailbox()
    let sam = "sam@example.org"
    let pat = "pat@example.org"
    let earlier = externalPost(anna, cc: [maya, "unrelated@example.org"])
    let latest = externalPost(anna, to: [support, sam, anna, sam], cc: [sam, support, pat, anna])
    db.items[0].posts = [earlier, latest]
    let mode = Audience.customer(postID: latest.id)
    let conversation = db.conversation(for: db.items[0])
    let all = try #require(conversation.recipients(for: mode))
    #expect(all.to == [anna])
    #expect(all.cc == [sam, pat])
    // Maya was visible to Anna alone. The new recipients have never seen her.
    #expect(all.bcc == [finance, maya])
    db.items[0].write("Public", for: mode, recipients: all)
    db.items[0].write("Private", for: .team)
    let draft = try db.conversation(for: db.items[0]).draft(for: mode)
    #expect(draft.to == anna && draft.cc == sam + ", " + pat && draft.bcc == [finance, maya])
    #expect(draft.parent == latest.mail?.messageID && draft.text == "Public")
    #expect(try db.verifiedConversationDraft(draft) == draft)
    let senderOnly = try #require(conversation.recipients(for: mode, senderOnly: true))
    db.items[0].setRecipients(senderOnly, for: mode)
    #expect(throws: Problem.self) { try db.verifiedConversationDraft(draft) }
    let single = try db.conversation(for: db.items[0]).draft(for: mode)
    #expect(single.to == anna && single.cc.isEmpty && single.bcc.isEmpty)
    #expect(try db.verifiedConversationDraft(single) == single)
    db.items[0].write("", for: mode, recipients: senderOnly)
    #expect(db.items[0].draftRecipients?[mode.key] == senderOnly)
    db.items[0].write("", for: mode)
    #expect(db.items[0].draftRecipients == nil)
    #expect(db.items[0].text(for: .team) == "Private")
}

@Test func newArrivalsCannotSilentlyChangeRecipientsOfStoredDrafts() throws {
    var db = mailbox()
    let c = db.conversation(for: db.items[0])
    let mode = try #require(c.latestReply)
    let original = try #require(c.recipients(for: mode))
    db.items[0].write("In progress", for: mode, recipients: original)
    var changed = db.items[0]
    changed.revision = "new"
    changed.posts.append(externalPost(anna, cc: [finance]))
    changed.draftRecipients = nil
    db.merge([changed])
    let loaded = try JSONDecoder().decode(Inbox.self, from: JSONEncoder().encode(db))
    let live = loaded.conversation(for: loaded.items[0])
    #expect(live.displayedRecipients(for: mode) == original)
    #expect(live.recipientsChanged(for: mode))
    #expect(throws: Problem.self) { try live.draft(for: mode) }
    db.items[0].setRecipients(live.recipients(for: mode), for: mode)
    let confirmed = try db.conversation(for: db.items[0]).draft(for: mode)
    #expect(confirmed.cc == finance && confirmed.bcc == [maya])
    #expect(confirmed.parent == c.item.posts.last?.mail?.messageID)
}

@Test func upgradingAnOldDraftDoesNotAddPublicRecipients() throws {
    var db = mailbox()
    let original = externalPost(anna, cc: ["someone@example.org"])
    db.items[0].posts.append(original)
    let mode = Audience.customer(postID: original.id)
    db.items[0].write("For Anna", for: mode)
    db.protectExistingReplyDrafts()
    let c = db.conversation(for: db.items[0])
    let draft = try c.draft(for: mode)
    #expect(draft.to == anna && draft.cc.isEmpty && draft.bcc.isEmpty)
    db.items[0].setRecipients(c.recipients(for: mode), for: mode)
    db.protectExistingReplyDrafts()
    let all = try db.conversation(for: db.items[0]).draft(for: mode)
    #expect(all.cc == "someone@example.org")
}

@Test func agentReplySuggestionsStaySeparateAndExpireWhenTheConversationChanges() throws {
    var db = mailbox(linked: true)
    db.items[0].write("Private draft", for: .team)
    let c = db.conversation(for: db.items[0])
    let context = try #require(c.replyContext)
    #expect(context.posts == c.visible(to: anna))
    #expect(context.notes.isEmpty && !context.hasConversationDraft && context.draft.isEmpty)
    let suggestion = try #require(ReplyProposal(in: c, author: "Agent", text: "Yes, I can check."))
    db.items[0].replyProposal = suggestion
    #expect(db.conversation(for: db.items[0]).suggestion == suggestion)
    #expect(db.items[0].text(for: .team) == "Private draft")
    #expect(db.items[0].text(for: suggestion.audience).isEmpty)
    db.items[1].revision = "new-discussion"
    #expect(db.conversation(for: db.items[0]).suggestion == nil)
    db.items[1].revision = db.items[1].posts.last!.id
    db.items[0].teamTo = []
    #expect(db.conversation(for: db.items[0]).suggestion == nil)
    db.items[0].teamTo = [maya, finance]
    #expect(db.conversation(for: db.items[0]).suggestion == suggestion)
    db.items[0].write("Edited text", for: suggestion.audience, recipients: suggestion.recipients)
    #expect(db.items[0].replyProposal == nil)
    #expect(db.conversation(for: db.items[0]).replyContext == nil)
    let draft = try db.conversation(for: db.items[0]).draft(for: suggestion.audience)
    #expect(draft.text == "Edited text" && draft.to == anna)
    #expect(draft.bcc == [finance, maya].sorted())
}

@Test func suggestionsAfterSendingRequireTheSameVerifiedAudience() throws {
    var db = mailbox()
    let incoming = externalPost(anna, cc: ["pat@example.org"])
    let target = Audience.customer(postID: incoming.id)
    var sent = externalPost(support, to: [anna])
    sent.mine = true
    db.items[0].posts = [incoming, sent]
    db.items[0].revision = sent.id
    let all = db.conversation(for: db.items[0])
    // Reply All would bring Pat back into a private exchange.
    #expect(all.replyContext == nil)
    db.items[0].setRecipients(all.recipients(for: target, senderOnly: true), for: target)
    let direct = db.conversation(for: db.items[0])
    #expect(direct.replyContext?.posts == [incoming, sent])
    let proposal = try #require(ReplyProposal(in: direct, author: "Agent", text: "Here it is."))
    #expect(proposal.recipients.senderOnly && proposal.recipients.cc.isEmpty && proposal.recipients.bcc.isEmpty)

    var other = externalPost(support, to: ["someone@example.org"])
    other.mine = true
    var unclear = sent
    unclear.mail?.uncertainAudience = true
    var sensitive = sent
    sensitive.mail?.hasPasscodeHeader = true
    for last in [other, unclear, sensitive] {
        db.items[0].posts = [incoming, last]
        let changed = db.conversation(for: db.items[0])
        #expect(changed.replyContext == nil && !proposal.matches(changed))
    }
}

@Test func onlyAuthenticatedTeamMailQualifiesForTheFocusedList() throws {
    let db = mailbox(linked: true)
    var item = db.items[1]
    item.posts = [item.posts[0]]
    item.bucket = .inbox
    item.reason = ""
    item.mailRoute = .bulk
    #expect(!item.isPriority(at: .now))
    #expect(InboxFocus(db).includes(item, at: .now))
    #expect(item.inInbox)
    item.posts[0].mail?.authenticated = false
    #expect(!InboxFocus(db).includes(item, at: .now))
}

@Test func externalMentionKeepsTheExistingCustomerDraftAndPrivateHistorySeparate() throws {
    var db = mailbox(linked: true)
    let mode = try #require(db.conversation(for: db.items[0]).latestReply)
    db.items[0].write("Earlier customer draft", for: mode)
    db.items[0].write("Adding @sa", for: .team)
    let sam = Mention(email: "sam@example.org", name: "Sam", handle: "sam", team: false, agent: false)
    let change = try db.conversation(for: db.items[0]).mentioning(sam, in: .team, text: "Adding @sam")
    db.items[0] = change.item
    let loaded = try JSONDecoder().decode(Inbox.self, from: JSONEncoder().encode(db))
    let live = loaded.conversation(for: loaded.items[0])
    #expect(live.item.text(for: mode) == "Earlier customer draft")
    #expect(live.item.text(for: .team).isEmpty)
    #expect(live.defaultAudience == change.mode)
    let draft = try live.draft(for: change.mode)
    #expect(try loaded.verifiedConversationDraft(draft) == draft)
    #expect(draft.to == sam.email && draft.cc.isEmpty && draft.bcc == [finance, maya])
    #expect(draft.thread == "customer" && draft.parent == db.items[0].posts.last?.mail?.messageID)
    #expect(draft.references == [draft.parent] && draft.body == "Adding @sam")
    #expect(try !decoded(draft).contains("X-Rocket-Team"))
    #expect(throws: Problem.self) {
        try live.mentioning(sam, in: .team, text: "Don’t overwrite an external draft")
    }
    #expect(throws: Problem.self) {
        try db.conversation(for: db.items[1]).mentioning(sam, in: .team, text: "From a private linked thread")
    }
    db.items[1].revision = "new-private-message"
    #expect(throws: Problem.self) { try db.verifiedConversationDraft(draft) }
}

@Test func replyMentionRechecksTeamVisibilityAndNeverChangesOtherDrafts() throws {
    var db = mailbox()
    let origin = externalPost(anna, cc: [maya])
    db.items[0].posts.append(origin)
    db.items[0].teamTo = nil
    let mode = Audience.customer(postID: origin.id)
    let sam = Mention(email: "sam@example.org", name: "Sam", handle: "sam", team: false, agent: false)
    let before = db.conversation(for: db.items[0])
    #expect(before.recipients(for: mode)?.cc == [maya])
    #expect(before.recipients(for: .team)?.to == [maya])
    db.items[0] = try before.mentioning(sam, in: mode, text: "Hello @sam").item
    let first = db.conversation(for: db.items[0])
    db.items[0] = try first.mentioning(sam, in: mode, text: "Hello @sam, thanks @sam").item
    let live = db.conversation(for: db.items[0])
    let draft = try live.draft(for: mode)
    #expect(draft.to == anna && draft.cc == sam.email && draft.bcc == [maya])
    #expect(try db.verifiedConversationDraft(draft) == draft)
    #expect(live.recipients(for: .team) == before.recipients(for: .team))
    #expect(live.recipients(for: .customer(postID: db.items[0].posts[0].id))?.cc.isEmpty == true)
    db.items[0] = try live.removing(sam.email, from: mode).item
    let after = db.conversation(for: db.items[0])
    #expect(after.recipients(for: mode) == before.recipients(for: mode))
    #expect(throws: Problem.self) { try db.verifiedConversationDraft(draft) }
    db.items[0].write("Literal @sam", for: mode)
    #expect(try db.conversation(for: db.items[0]).draft(for: mode).cc == maya)
}

@Test func mentionsRespectSenderOnlyAndChangesToTeamMembership() throws {
    var db = mailbox()
    let original = db.conversation(for: db.items[0])
    let mode = try #require(original.latestReply)
    let sam = Mention(email: "sam@example.org", name: "Sam", handle: "sam", team: false, agent: false)
    let single = try #require(original.recipients(for: mode, senderOnly: true))
    db.items[0].write("Hello @sam", for: mode, recipients: single)
    let restricted = db.conversation(for: db.items[0])
    #expect(throws: Problem.self) { try restricted.mentioning(sam, in: mode, text: "Hello @sam") }
    #expect(try restricted.draft(for: mode).cc.isEmpty)
    db.items[0].setRecipients(original.recipients(for: mode), for: mode)
    db.items[0] = try db.conversation(for: db.items[0]).mentioning(sam, in: mode, text: "Hello @sam").item
    let reviewed = try db.conversation(for: db.items[0]).draft(for: mode)
    db.directory?.append(Identity(name: sam.name, handle: sam.handle, email: sam.email))
    db.teammates?.insert(sam.email)
    #expect(throws: Problem.self) { try db.verifiedConversationDraft(reviewed) }
    #expect(throws: Problem.self) { try db.conversation(for: db.items[0]).mentioning(sam, in: .team, text: "@sam") }
}

@Test func searchTargetsFollowAuthenticatedTimelineAndExcludeUnsentText() throws {
    let db = mailbox(linked: true)
    let conversation = db.conversation(for: db.items[0])
    let matches = conversation.matches(try #require(SearchPhrase("invoice number")))
    #expect(
        matches.map(\.id) == [
            .post(db.items[1].posts[1].id), .post(db.items[0].posts[1].id), .note(db.items[0].notes[0].id),
        ])
    #expect(matches.map(\.audience) == [.team, .customer, .privateNote])
    #expect(conversation.matches(try #require(SearchPhrase("I’ll send the updated PDF"))).isEmpty)
}

@Test func searchExcerptsAreLocalToEachMessageAndIncludeFoldedText() throws {
    var item = Samples.support()
    let prefix = String(repeating: "Unrelated earlier sentence. ", count: 40)
    item.posts[0].text = prefix + "\nOn Monday, Anna wrote:\n> My legal\nname here. And again: LEGAL NAME."
    #expect(!item.posts[0].readableText.contains("legal"))
    let phrase = try #require(SearchPhrase("  Legal   name  "))
    let matches = Conversation(item: item, linked: [], team: []).matches(phrase)
    #expect(matches.count == 1)
    let match = try #require(matches.first)
    #expect(match.excerpt.hasPrefix("… ") && match.excerpt.contains("My legal name here."))
    #expect(match.excerpt.count < 90 && !match.excerpt.contains("Unrelated"))
    #expect(SearchPhrase(" \n ") == nil)
    #expect(phrase.excerpt(in: "legal new name") == nil)
    #expect(phrase.excerpt(in: "LEGAL NAME") == "LEGAL NAME")
}

@Test func relatedTeamMessageUsesRootAccountAndAudience() async throws {
    var inbox = mailbox(linked: true)
    inbox.items[1].posts[0].text = "refund"
    inbox.items[0].unread = false
    inbox.items[1].unread = true
    let semantic = SemanticSearch { TestEncoder() }
    let index = ConversationIndex(items: inbox.items, team: inbox.team)
    try await semantic.update(inbox)
    let hits = try await semantic.related("money back", in: inbox, index: index)
    #expect(hits.map(\.item.id) == [inbox.items[0].id])
    let match = try #require(hits.first?.match)
    let conversation = inbox.conversation(for: inbox.items[0])
    let messages = conversation.matches(try #require(SearchPhrase("money back")), related: match)
    #expect(messages.count == 1 && messages.first?.audience == .team)
    var unread = InboxFilters()
    unread.unreadOnly = true
    #expect(try await semantic.related("money back", in: inbox, index: index, filters: unread).isEmpty)
}

@Test func uncertainTeamDeliveryLocksOnlyItsAudienceAndPreservesNewerText() throws {
    var db = mailbox(linked: true)
    let customer = Audience.customer(postID: db.items[0].posts[0].id)
    db.items[0].write("For the team", for: .team)
    db.items[0].write("For Anna", for: customer)
    let conversation = db.conversation(for: db.items[0])
    var attempt = try conversation.draft(for: .team)
    let sameAudience = try conversation.draft(for: .team)
    let otherAudience = try conversation.draft(for: customer)
    attempt.attempted = .now
    attempt.missingFromSentAt = .now
    db.keep(attempt)
    #expect(attempt.id != sameAudience.id && !db.canQueue(sameAudience))
    #expect(db.canQueue(otherAudience))
    db.items[0].write("New team draft", for: .team)
    db.items[0].clearReply(matching: attempt)
    #expect(throws: Problem.self) { try db.reopenForReview(attempt) }
    #expect(db.drafts == [attempt] && db.items[0].text(for: .team) == "New team draft")
    db.items[0].write("", for: .team)
    let editable = try db.reopenForReview(attempt)
    #expect(db.drafts.isEmpty && editable.attempted == nil && db.canQueue(sameAudience))
    #expect(db.items[0].text(for: .team) == "For the team")
    #expect(db.items[0].text(for: customer) == "For Anna")
}

@Test func confirmingDeliveryRequiresASentCopyInTheDraftMailbox() throws {
    var db = mailbox()
    var draft = MailDraft()
    draft.from = support
    draft.to = anna
    draft.subject = "Invoice"
    draft.text = "Please review"
    draft.attempted = .now
    draft.accepted = "shared"
    db.keep(draft)
    var sent = db.items[0]
    sent.posts = [Post("You", draft.text, mine: true, id: "shared")]
    var other = sent
    other.mailAccount = "home@example.org"
    var incoming = sent
    incoming.posts[0].mine = false
    #expect(db.confirmedDeliveries(in: [other, incoming]).isEmpty)
    let confirmed = db.confirmedDeliveries(in: [other, incoming, sent])
    #expect(confirmed.count == 1 && confirmed.first?.draft == draft && confirmed.first?.threadID == sent.id)
}

@Test func undoDiscardDoesNotDisplaceANewerReplyOrUnlockAnAttempt() throws {
    var db = mailbox()
    var discarded = try MailDraft(reply: db.items[0], from: support, all: false)
    discarded.text = "Original draft"
    var replacement = discarded
    replacement.id = UUID()
    replacement.text = "New reply"
    db.keep(replacement)
    let replaced = db.restoreDiscarded(discarded, at: 0)
    #expect(!replaced && db.drafts == [replacement])
    db.outbox = []
    discarded.attempted = .now
    let unlocked = db.restoreDiscarded(discarded, at: 0)
    #expect(!unlocked && db.drafts.isEmpty)
}

@Test func fileOnlyRepliesSurviveRefreshAndStayWithTheirReviewedAudience() throws {
    var db = mailbox(linked: true)
    let root = db.items[0]
    let target = Audience.customer(postID: root.posts[0].id)
    let conversation = db.conversation(for: root)
    let sender = try #require(conversation.recipients(for: target, senderOnly: true))
    let invoice = MailFile(name: "Invoice.pdf", data: Data("customer copy".utf8))
    let privateFile = MailFile(name: "Private.csv", data: Data("internal figures".utf8))
    db.items[0].write("", for: .team, recipients: conversation.recipients(for: .team), files: [privateFile])
    db.items[0].write("Hello", for: target, recipients: sender, files: [invoice])
    db.items[0].write("", for: target)
    var fresh = root
    fresh.revision = "changed"
    db.merge([fresh])
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = Persistence(url: dir.appendingPathComponent("inbox.sqlite"))
    try store.save(db)
    db = try store.load()
    let current = db.conversation(for: db.items[0])
    #expect(current.item.hasConversationDraft)
    #expect(current.item.hasDraft(for: target))
    #expect(current.displayedRecipients(for: target) == sender)
    let customer = try current.draft(for: target)
    #expect(customer.files == [invoice] && customer.cc.isEmpty && customer.bcc.isEmpty)
    #expect(try db.verifiedConversationDraft(customer) == customer)
    let wire = try decoded(customer)
    #expect(wire.contains("Content-Type: application/pdf"))
    #expect(wire.contains(invoice.data.base64EncodedString()))
    #expect(!wire.contains(privateFile.name) && !wire.contains(privateFile.data.base64EncodedString()))
    #expect(try current.draft(for: .team).files == [privateFile])
    let outsider = Mention(email: "alex@example.org", name: "Alex", handle: "alex", team: false, agent: false)
    #expect(throws: Problem.self) { try current.mentioning(outsider, in: .team, text: "@alex ") }

    var replacement = invoice
    replacement.data = Data("different bytes".utf8)
    db.items[0].write("", for: target, files: [replacement])
    #expect(throws: Problem.self) { try db.verifiedConversationDraft(customer) }
    db.items[0].clearReply(matching: customer)
    #expect(db.items[0].files(for: target) == [replacement])
    var attempted = customer
    attempted.attempted = Date.distantPast
    attempted.missingFromSentAt = .now
    db.keep(attempted)
    #expect(throws: Problem.self) { try db.reopenForReview(attempted) }
    db.items[0].write("", for: target, files: [])
    _ = try db.reopenForReview(attempted)
    #expect(db.items[0].files(for: target) == [invoice])
    #expect(db.items[0].draftRecipients?[target.key] == sender)
    db.items[0].clearReply(matching: customer)
    #expect(!db.items[0].hasDraft(for: target) && db.items[0].files(for: .team) == [privateFile])
}

@Test func attachmentOnlyMailUsesSafeNamesTypesAndExactBytes() async throws {
    var draft = MailDraft()
    draft.to = anna
    draft.from = support
    let binary = Data(0...255)
    draft.files = [
        MailFile(name: "Café 100%.png", data: binary), MailFile(name: "Proof.unknown-format", data: Data()),
    ]
    let prepared = try draft.prepared(people: [], account: support)
    #expect(prepared.subject == "Café 100%.png and 1 more" && prepared.body.isEmpty)
    let service = Service(
        token: "test",
        transport: Transport { request in
            #expect(request.url?.path.hasSuffix("/messages/send") == true)
            let payload = try JSON(data: #require(request.httpBody))
            let data = try #require(Data(urlEncoded: payload["raw"].text))
            let wire = String(decoding: data, as: UTF8.self)
            let parts = wire.components(separatedBy: "--Rocket-" + prepared.id.uuidString)
            try #require(parts.count == 5)
            #expect(parts[2].contains("Content-Type: image/png"))
            #expect(parts[2].contains("filename*=UTF-8''Caf%C3%A9%20100%25.png"))
            let encoded = try #require(parts[2].components(separatedBy: "\r\n\r\n").last)
            #expect(Data(base64Encoded: encoded, options: .ignoreUnknownCharacters) == binary)
            #expect(parts[3].contains("Content-Type: application/octet-stream"))
            #expect(parts[4] == "--")
            return Data(#"{"id":"sent","threadId":"new"}"#.utf8)
        })
    _ = try await service.deliver(prepared, senderName: nil)
    for invalid in ["", ".", "..", "a\r\nBcc: stranger@example.org", "dir/report.pdf", "report\u{202E}fdp.exe"] {
        draft.files[0].name = invalid
        #expect(throws: Problem.self) { try draft.prepared(people: [], account: support) }
    }
    draft.files = []
    draft.subject = "Missing body"
    #expect(throws: Problem.self) { try draft.prepared(people: [], account: support) }
}

@Test func filenamesFindTheRightMessageWithoutIndexingAttachmentBytes() throws {
    var db = mailbox()
    let doc = MailFile(name: "Agreement v2.pdf", data: Data("confidential terms".utf8))
    var draft = MailDraft()
    draft.from = support
    draft.to = anna
    draft.files = [doc]
    let post = try draft.outgoingPost()
    db.items[0].posts.append(post)
    let item = db.items[0]
    #expect(item.searchText.contains(doc.name) && !item.searchText.contains("confidential terms"))
    let match = try #require(SearchPhrase("v2.pdf"))
    let hits = db.conversation(for: item).matches(match)
    #expect(hits.map(\.id) == [.post(post.id)] && hits.first?.excerpt == doc.name)
}

@Test func recentContactConversationsIncludeLinkedParticipantsOnce() async {
    let db = mailbox(linked: true)
    let index = ConversationIndex(items: db.items, team: db.team)
    for email in [anna, maya, finance] {
        let ids = await db.recentConversations(with: email, index: index)
        #expect(ids == [db.items[0].id])
    }
}

@Test func recentContactConversationsRequireExactAddressesAndReturnNewestThree() async {
    var db = mailbox()
    let seed = db.items[0]
    db.items = [1, 3, 0, 2].map { offset in
        var item = seed
        item.id = String(offset)
        item.posts[1].date = Date(timeIntervalSince1970: Double(50000 + offset))
        item.posts[1].mail = Envelope(
            from: support, to: [finance], cc: [maya], replyTo: ["other@example.org"],
            messageID: "<out\(offset)@studio.example>", references: [], attachments: [])
        item.posts[1].mine = true
        item.posts[1].text = "Quoted: other@example.org"
        return item
    }
    var spoof = seed
    spoof.id = "unverified"
    spoof.posts[0].mail?.authenticated = false
    spoof.posts[1].mail?.uncertainAudience = true
    db.items += [Samples.support(), spoof]
    let index = ConversationIndex(items: db.items, team: db.team)
    for email in [anna, maya, finance] {
        let ids = await db.recentConversations(with: email, index: index)
        #expect(ids == ["3", "2", "1"])
    }
    let absent = await db.recentConversations(with: "other@example.org", index: index)
    #expect(absent.isEmpty)
}

@Test func inlineReplyEditsRoundTripAndRecheckTheOriginalEnvelope() throws {
    var db = mailbox()
    let guest = "guest@outside.example"
    let other = "other@outside.example"
    let original = externalPost(anna, cc: [guest, maya])
    db.items[0].posts = [original]
    let mode = Audience.customer(postID: original.id)
    let c = db.conversation(for: db.items[0])
    var fields = try #require(c.recipients(for: mode)?.fields)
    fields.move(guest, to: .bcc)
    fields.remove(finance)
    try fields.add([other], to: .cc)
    let edited = try c.editedReply(fields, for: mode)
    #expect(edited.cc == [other])
    #expect(edited.bcc == [guest, maya])
    let snapshot = try JSONDecoder().decode(ConversationRecipients.self, from: JSONEncoder().encode(edited))
    db.items[0].setRecipients(snapshot, for: mode)
    db.items[0].write("", for: mode, recipients: snapshot)
    #expect(db.items[0].draftRecipients?[mode.key] == edited)
    db.items[0].write("Looks good.", for: mode, recipients: snapshot)
    let draft = try db.conversation(for: db.items[0]).draft(for: mode)
    #expect(try db.verifiedConversationDraft(draft) == draft)
    #expect(draft.to == anna && draft.cc == other && draft.bcc == [guest, maya])
    #expect(draft.parent == original.mail?.messageID)
    let wire = try decoded(draft)
    #expect(wire.contains("Cc: \(other)") && wire.contains("Bcc: \(guest)"))
    #expect(!wire.contains(finance))
    #expect(db.items[0].teamTo == c.item.teamTo)
    #expect(try draft.outgoingPost().mail?.participants == [support, anna, other])

    db.items[0].posts[0].mail = externalPost(anna, cc: [maya]).mail
    let changed = db.conversation(for: db.items[0])
    #expect(changed.recipientsChanged(for: mode))
    #expect(throws: Problem.self) { try db.verifiedConversationDraft(draft) }
    #expect(throws: Problem.self) { try changed.draft(for: mode) }
}

@Test func editingCopiesDoesNotExposePrivateTeammatesOrRestoreRemovedRecipientsOnMention() throws {
    var db = mailbox()
    let c = db.conversation(for: db.items[0])
    let mode = try #require(c.latestReply)
    var fields = try #require(c.recipients(for: mode)?.fields)
    fields.move(maya, to: .cc)
    fields.remove(finance)
    let edited = try c.editedReply(fields, for: mode)
    #expect(edited.cc.isEmpty && edited.bcc == [maya])
    db.items[0].setRecipients(edited, for: mode)
    let mentioned = Mention(email: "pat@example.org", name: "Pat", handle: "pat", team: false, agent: false)
    let updated = try db.conversation(for: db.items[0]).mentioning(mentioned, in: mode, text: "Thanks @pat")
    let draft = try db.conversation(for: updated.item).draft(for: mode)
    #expect(draft.cc == mentioned.email && draft.bcc == [maya])
    #expect(updated.item.teamTo == c.item.teamTo)
    fields.remove(anna)
    let empty = try c.editedReply(fields, for: mode)
    db.items[0].setRecipients(empty, for: mode)
    #expect(throws: Problem.self) { try db.conversation(for: db.items[0]).draft(for: mode) }
    #expect(throws: Problem.self) { try c.editedReply(fields, for: .team) }
    fields.to = [support]
    #expect(throws: Problem.self) { try c.editedReply(fields, for: mode) }
    fields.to = ["invalid"]
    #expect(throws: Problem.self) { try c.editedReply(fields, for: mode) }
    fields.to = (1...101).map { "person\($0)@example.org" }
    #expect(throws: Problem.self) { try c.editedReply(fields, for: mode) }
}

@Test func replyAddressListsDoNotSilentlyMoveBlindCopies() throws {
    let pasted = try ReplyFields.resolve("\"Chen, Maya\" <maya@studio.example>\nAna <ana@example.org>", people: [])
    #expect(pasted == [maya, "ana@example.org"])
    var fields = ReplyFields(to: [anna], cc: [], bcc: [maya])
    #expect(throws: Problem.self) { try fields.add(pasted, to: .cc) }
    #expect(fields.cc.isEmpty && fields.bcc == [maya])
    try fields.add([anna, anna], to: .to)
    #expect(fields.to == [anna])
    try fields.add(["new@example.org"], to: .to, replacing: anna)
    #expect(fields.to == ["new@example.org"])
    #expect(throws: Problem.self) { try ReplyFields.resolve("bad, Ana <ana@example.org>", people: []) }
    let mixed = try ReplyFields.resolve("one@example.org; Ana <ana@example.org>, ", people: [])
    #expect(mixed == ["one@example.org", "ana@example.org"])
    #expect(throws: Problem.self) {
        try ReplyFields.resolve("one@example.org Ana <ana@example.org>", people: [])
    }
}
