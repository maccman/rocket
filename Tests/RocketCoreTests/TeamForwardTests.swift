import Foundation
import Testing

@testable import RocketCore

private let divider = "---------- Forwarded message ---------"
private let stamp = "Tue, Feb 17, 2026 at 2:18\u{202F}PM"
private let earlier = "On Mon, Feb 16, 2026 at 5:04 PM Maya Chen <maya@studio.example> wrote:"

private func forward(_ text: String, date: String = stamp, note: String = "Great!") -> Post {
    var post = Samples.support().posts[1]
    post.text = """
        \(note)

        \(divider)
        From: Jordan Kim <jordan@client.example>
        Date: \(date)
        Subject: Re: Proof
        To: Maya Chen <maya@studio.example>

        \(text)
        """.replacingOccurrences(of: "\n", with: "\r\n")
    return post
}

@Test func nestedForwardKeepsOldestFirstWithoutChangingTheTeamConversation() throws {
    var chain = "Hi Maya,\n\nThe proof looks good. Go ahead!\n\nBest,\nJordan"
    for level in 0..<14 {
        let quote = String(repeating: ">", count: level)
        let prefix = quote.isEmpty ? "" : quote + " "
        let name = level.isMultiple(of: 2) ? "Maya Chen" : "Jordan Kim"
        let email = level.isMultiple(of: 2) ? "maya@studio.example" : "jordan@client.example"
        let day = 16 - level
        let wrap = level > 3 ? "\n\(prefix)" : " "
        chain += "\n\(quote)\n\(prefix)On Mon, Feb \(day), 2026 at 9:07\u{202F}AM \(name)\(wrap)<\(email)>\(wrap)wrote:"
        chain += "\n\(quote)\n\(quote)> Proof version \(day)"
    }
    let post = forward(chain + "\n>>>>>>>>>>>>>\n")
    var item = Samples.support()
    item.posts = [post]
    item.notes = []
    item.teamTo = nil
    let c = Conversation(item: item, linked: [], team: [])
    #expect(c.internalOnly)
    #expect(c.forwardDisclosure(at: 0, startingAt: 0) == nil)
    guard case .exchange(let messages) = TeamForward(post) else {
        Issue.record("Expected a fully attributed exchange")
        return
    }
    try #require(messages.count == 15)
    #expect(messages[0].text == "Proof version 3")
    #expect(messages[13].author == "Maya Chen")
    #expect(messages[13].text == "Proof version 16")
    #expect(messages[14].author == "Jordan Kim")
    #expect(messages[14].address == "jordan@client.example")
    #expect(messages[14].date.ISO8601Format() == "2026-02-17T00:00:00Z")
    #expect(messages[14].preview == "The proof looks good. Go ahead!")
    #expect(messages[14].text.contains("Best,\nJordan"))
    #expect(c.readerEntries().map(\.post) == [post])
    #expect(c.defaultAudience == .team)
    #expect(c.customers.isEmpty && c.teamRecipients == ["finance@studio.example", "maya@studio.example"])
    #expect(c.visible(to: "jordan@client.example").isEmpty)
    #expect(SummaryInput(c) == nil)
    #expect(post.readableText == "Great!")
    #expect(item.searchText.contains("Proof version 3"))
}

@Test func ambiguousForwardsPreserveTheCompleteSourceBelowTheNote() throws {
    for post in [
        forward("Approved.\n\nOn Monday someone wrote:\n> First proof."),
        forward("Approved.\n\n\(earlier)\n> First proof.\nActually, please wait."),
        forward("Approved.\n\n\(earlier)\n>> Skipped indentation."),
        forward("Approved.\n\n\(earlier)\nUnmarked text."),
        forward("Approved.\n\n\(earlier)\n> "),
        forward("Approved.\n\n\(divider)\nFrom: other@example.org\nSubject: Another thread\n\nNested."),
        forward("Review.\n\n-----Original Message-----\nFrom: someone@example.org\nEarlier."),
        forward("Uncertain date.", date: "Friday"),
        forward("Uncertain date.", date: "Tue, Feb 31, 2026 at 1:09 PM"),
        forward("Uncertain time.", date: "Tue, Feb 17, 2026 at 27:09 PM"),
        forward("Translated reply.\n\nLe mardi 17 février 2026, Maya a écrit :\nOlder text."),
        forward("One message.\n\nOn Tue, Feb 17, 2026 at 1:00 PM a@example.org, b@example.org wrote:\n> Earlier."),
        forward(String(repeating: "long ", count: 26_000)),
    ] {
        guard case .original(let body) = TeamForward(post) else {
            Issue.record("Expected a single disclosure for \(post.messageText.suffix(50))")
            continue
        }
        #expect(String(body) == String(post.text[try #require(post.text.range(of: divider)).lowerBound...]))
        #expect(post.readableText == "Great!")
    }
}

@Test func singleAndShortForwardsKeepLiteralAttributionsAndBodyFormatting() {
    let one = forward("Here’s the list:\n    A   B\n    C   D", date: "Feb 17, 2026")
    guard case .exchange(let messages) = TeamForward(one) else {
        Issue.record("Expected one forwarded message")
        return
    }
    #expect(messages.map(\.text) == ["Here’s the list:\n    A   B\n    C   D"])

    let two = forward("Done.\n\nOn Mon, Feb 16, 2026 at 17:04\nmaya@example.org wrote:\n> Is this ready?")
    guard case .exchange(let pair) = TeamForward(two) else {
        Issue.record("Expected a hard-wrapped sender with a 24-hour time")
        return
    }
    #expect(pair.map(\.author) == ["maya@example.org", "Jordan Kim"])
    #expect(pair.map(\.preview) == ["Is this ready?", "Done."])
}

@Test func hiddenSearchHitsRevealOneCopyOfTheOriginal() throws {
    let phrase = try #require(SearchPhrase("First proof"))
    let reaction = try #require(SearchPhrase("great"))
    for post in [
        forward("Approved.\n\n\(earlier)\n> First proof."),
        forward("Approved.\n\nOn Monday someone wrote:\n> First proof."),
    ] {
        #expect(TeamForward(post, search: phrase) == nil)
        #expect(TeamForward(post, search: reaction) == TeamForward(post))
        #expect(TeamForward(post, search: SearchPhrase("Other mail")) == TeamForward(post))
    }
}

@Test func forwardsBreakChatGroupsOnBothSides() {
    let note = forward("Please review this.")
    let conversation = Conversation(item: Samples.support(), linked: [], team: [])
    var chat = note
    chat.text = "OK"
    chat.id += "-other"
    var more = chat
    more.id += "-more"
    #expect(conversation.groups(chat, with: more))
    #expect(!conversation.groups(chat, with: note))
    #expect(!conversation.groups(note, with: more))
}

@Test func recognizedForwardUsesTheOriginalWhenHTMLHasFoldedTheBody() throws {
    var post = forward("Looks good.\n\n\(earlier)\n> Please check.")
    post.mail?.unquotedHTMLText = "Great!"
    guard case .exchange(let messages) = TeamForward(post) else {
        Issue.record("The compact HTML text omits the entire exchange")
        return
    }
    #expect(messages.map(\.preview) == ["Please check.", "Looks good."])
    post.mail?.unquotedHTMLText = "Great!\n\nWait for my note."
    post.text += "\r\nWait for my note."
    guard case .original(let source) = TeamForward(post) else {
        Issue.record("The postscript must not be attributed to the earlier sender")
        return
    }
    #expect(post.readableText.contains("Wait for my note."))
    #expect(source.contains("Please check."))
}

@Test func incompleteHeadersGetADisclosureOnlyWhenContentIsHidden() {
    var post = forward("Missing sender.")
    post.text = "Great!\n\n\(divider)\nFrom: A colleague\n\nPlease review this."
    #expect(TeamForward(post) == nil)
    #expect(post.readableText == post.text)
    post.mail?.unquotedHTMLText = "Great!"
    #expect(post.readableText == "Great!")
    #expect(TeamForward(post) == .original("\(divider)\nFrom: A colleague\n\nPlease review this."))
    post.text += "\nWait until Monday."
    post.mail?.unquotedHTMLText = "Great!\nWait until Monday."
    #expect(TeamForward(post) == .original("\(divider)\nFrom: A colleague\n\nPlease review this.\nWait until Monday."))
    #expect(post.readableText.contains("Wait until Monday."))
}

@Test func plainChatOrdinaryQuotesAndUnfoldedForwardsStayUnchanged() {
    var post = forward("All the content.", note: "")
    #expect(TeamForward(post) == nil)
    #expect(post.readableText == post.messageText)
    for text in ["Agreed", "Reply.\n\n\(earlier)\n> First proof.", "Only a subject.\n\n--\nJordan"] {
        post.subject = "Fwd: Proof"
        post.text = text
        #expect(TeamForward(post) == nil)
    }
    post = forward("One message.")
    post.mail = nil
    #expect(TeamForward(post) == nil)
}

@Test func replyToAForwardIncludesTheInterveningMessageInTheDisclosure() throws {
    for intervening in ["\(earlier)\nHere's the latest proof.", "> Here's the latest proof."] {
        let post = forward("Approved.", note: "Great!\n\n\(intervening)")
        #expect(post.readableText == "Great!")
        let first = try #require(intervening.split(separator: "\n").first)
        let start = try #require(post.text.range(of: first)).lowerBound
        #expect(TeamForward(post) == .original(post.text[start...]))
    }
}

@Test func partiallyFoldedForwardWithMissingHeadersStillRevealsTheOlderReply() throws {
    var post = forward("Missing sender.")
    let visible = "Great!\n\n\(divider)\nFrom: A colleague\n\nApproved."
    let hidden = "\(earlier)\n> First proof."
    post.text = visible + "\n\n" + hidden
    #expect(post.readableText == visible)
    #expect(TeamForward(post) == .original(hidden[...]))
    let phrase = try #require(SearchPhrase("First proof"))
    #expect(TeamForward(post, search: phrase) == nil)
    post.text = visible + "\n\n--\nJordan Kim\njordan@client.example"
    #expect(TeamForward(post) == nil)
}

@Test func partialForwardDisclosesOnlyAnActuallyFoldedReply() {
    var post = forward("Missing sender.")
    let opening = "Great!\n\n\(divider)\nFrom: A colleague\n\n"
    post.text = opening + "Budget > 1000\n\n> 100"
    #expect(post.readableText == opening + "Budget > 1000")
    #expect(TeamForward(post) == .original("> 100"))

    let contact = "Please contact <person@example.org>:"
    post.text = opening + contact + "\n\n--\nJordan Kim\njordan@client.example"
    #expect(post.readableText == opening + contact)
    #expect(TeamForward(post) == nil)
}

@Test func unindentedTranslatedRepliesDoNotInheritTheForwardSender() throws {
    for attribution in [
        "Il giorno lun 16 feb 2026 Maya ha scritto:",
        "Il giorno lun 16 feb 2026 Maya <maya@studio.example> ha scritto:",
        "Em seg., 16 de fev. de 2026, Maya <maya@studio.example>\nescreveu:",
    ] {
        let post = forward("Approved.\n\n\(attribution)\nFirst proof.")
        let start = try #require(post.text.range(of: divider)).lowerBound
        #expect(TeamForward(post) == .original(post.text[start...]))
    }
}
