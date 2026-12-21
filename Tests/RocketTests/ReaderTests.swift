import AppKit
import Foundation
import RocketCore
import SwiftUI
import Testing

@testable import Rocket

@Test func rewrapProsePreservingListsShortLinesAndParagraphs() {
    let first = "On Thursday we can meet in the afternoon to review our plans"
    let input = "\(first)\r\ntogether.\r\n\r\n\r\n-Name\r\n\r\n- Age\r\n\r\nTaylor\nBlue\n2/3/24"
    #expect(MailTypography.reflow(input) == "\(first) together.\n\n•  Name\n•  Age\n\nTaylor\nBlue\n2/3/24")
    #expect(MailTypography.reflow("    \(first)\n    on two lines") == "    \(first)\n    on two lines")
    #expect(MailTypography.reflow("-123\n-3°C\n- ok") == "-123\n-3°C\n•  ok")
}

@Test func emphasisPreservesUnicodeAndOnlyLiteralWebLinksAreInteractive() {
    let text = MailTypography.styled("🟢 *All set* **today** https://example.com/test. [Open](file:///tmp/test)")
    #expect(String(text.characters) == "🟢 All set today https://example.com/test. [Open](file:///tmp/test)")
    #expect(text.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }.count == 2)
    #expect(text.runs.compactMap { $0.link?.absoluteString } == ["https://example.com/test"])
    #expect(String(MailTypography.styled("3 * 5 * 2").characters) == "3 * 5 * 2")
}

@Test func summaryLimitsInputToExternalMailAndOmitsUnsentText() throws {
    var item = Samples.support()
    item.write("Confidential draft", for: .team)
    item.notes = [Post("A", "Private note")]
    var linked = item
    linked.posts[0].text = "Private discussion"
    let conversation = Conversation(item: item, linked: [linked], team: [])
    let input = try #require(SummaryInput(conversation)).text
    #expect(input.contains("Pine Studio LLC"))
    #expect(input.contains("for our records"))
    for privateText in [
        "Confidential draft", "Private note", "Private discussion", "The customer profile",
        "corrected copy", "Maya, can you", "@",
    ] {
        #expect(!input.contains(privateText))
    }
}

@Test func gmailEmphasisWithFinalSpaceKeepsWordBoundaries() {
    let copy = MailTypography.styled("Pay *$24 *per year.\n\nYour **next invoice** arrives on Monday.")
    #expect(String(copy.characters) == "Pay $24 per year.\n\nYour next invoice arrives on Monday.")
    #expect(copy.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }.count == 2)
}

@Test func sentMentionsStayBlueWithoutChangingEmailLinksOrEmphasis() throws {
    var draft = MailDraft()
    draft.from = "me@studio.example"
    draft.to = "maya@studio.example"
    draft.cc = "anna@pine.example"
    draft.text = "👋 **Thanks @maya** and @anna. @other maya@studio.example https://example.org/@anna"
    let post = try draft.outgoingPost()
    let handles = Mention.sentHandles(in: post, people: Samples.members)
    let rendered = MailTypography.message(post.readableText, mentions: handles)
    #expect(String(rendered.characters) == draft.text.replacingOccurrences(of: "**", with: ""))
    let blue = rendered.runs.filter { $0.foregroundColor == Color.letterBlue }
    #expect(blue.map { String(rendered[$0.range].characters) } == ["@maya", "@anna"])
    #expect(blue.first?.inlinePresentationIntent == .stronglyEmphasized)
    #expect(rendered.runs.compactMap { $0.link?.absoluteString } == ["https://example.org/@anna"])
    #expect(post.text == draft.text)
    var incoming = post
    incoming.mine = false
    #expect(Mention.sentHandles(in: incoming, people: Samples.members).isEmpty)
}

@Test func sentChatMentionsKeepVerbatimTextAndContrastWithTheBubble() throws {
    var draft = MailDraft()
    draft.from = "me@example.org"
    draft.to = "cfo@example.org"
    draft.text = "Hi @cfo,\n\n*keep this text*"
    let post = try draft.outgoingPost()
    let handles = Mention.sentHandles(in: post, people: Samples.members)
    let bubble = MailTypography.message(post.readableText, mentions: handles, bubble: true)
    #expect(String(bubble.characters) == draft.text)
    let highlighted = try #require(bubble.runs.first { $0.backgroundColor != nil })
    #expect(highlighted.foregroundColor != nil)
    #expect(String(bubble[highlighted.range].characters) == "@cfo")
}

private let notesURL = "https://docs.google.com/document/d/123456789-example-long-id/edit?usp=sharing"
private let planURL = "https://drive.google.com/file/d/another-test-id/view?usp=drive_link"

@Test func ordinaryRepliesOnlyUseTextKitForParagraphLayoutOrLinks() {
    #expect(!MailTypography.needsTextKit(MailTypography.styled("Hi,\nSee you *tomorrow*.")))
    for raw in ["Hi,\n\nSee you tomorrow.", "Agenda\n1. Logistics", "- Details", "Notes: \(notesURL)"] {
        #expect(MailTypography.needsTextKit(MailTypography.styled(raw)))
    }
}

@Test func gmailLinksRejoinTheirSentencesAndKeepTheirDestinations() {
    let raw = """
        👋 Here are the *notes*
        <\(notesURL)>
        for context. Floor plan:
        \(planURL)

        Thanks @maya.
        """
    let copy = MailTypography.message(raw, mentions: ["maya"])
    #expect(
        String(copy.characters)
            == "👋 Here are the notes (docs.google.com) for context. Floor plan: drive.google.com\n\nThanks @maya.")
    #expect(copy.runs.compactMap { $0.link?.absoluteString } == [notesURL, planURL])
    #expect(
        copy.runs.filter { $0.foregroundColor == .letterBlue }.map { String(copy[$0.range].characters) } == ["@maya"])
    #expect(String(MailTypography.message(raw, mentions: [], bubble: true).characters) == raw)
}

@Test func standaloneAndUnusualAddressesStayVisible() {
    let path = "/a-long-path-that-should-remain-visible-in-full"
    for url in ["http://example.org", "https://example.org:8443", "https://example.org@elsewhere.org"] {
        let raw = "Website: \(url)\(path)"
        #expect(String(MailTypography.styled(raw).characters) == raw)
    }
    let separate = "\(notesURL)\n\(planURL)"
    #expect(String(MailTypography.styled(separate).characters) == separate)
    #expect(MailTypography.reflow("Name <mail@example.org>\nnext line") == "Name <mail@example.org>\nnext line")
    #expect(MailTypography.reflow("Link:\n\n\(notesURL)") == "Link:\n\n\(notesURL)")
    let code = "```\nLink:\n\(notesURL)\n```"
    #expect(MailTypography.reflow(code) == code)
}

@Test @MainActor func nativeMailKeepsLinksAndRevealsURLSearchMatches() throws {
    let raw = "Notes <\(notesURL)> and plan: \(planURL)"
    let phrase = try #require(SearchPhrase("example-long-id"))
    let marked = phrase.highlighted(MailTypography.message(raw, mentions: [], search: phrase))
    let text = MailText.typeset(marked)
    try #require(text.string == "Notes <\(notesURL)> and plan: drive.google.com")
    let match = (text.string as NSString).range(of: phrase.text).location
    #expect(text.attribute(.backgroundColor, at: match, effectiveRange: nil) != nil)
    #expect(text.attribute(.link, at: match, effectiveRange: nil) as? URL == URL(string: notesURL))
    let plan = (text.string as NSString).range(of: "drive.google.com").location
    #expect(text.attribute(.link, at: plan, effectiveRange: nil) as? URL == URL(string: planURL))
    #expect(text.attribute(.toolTip, at: plan, effectiveRange: nil) as? String == planURL)
}

@MainActor private func reader(in view: NSView) -> MailText.Reader? {
    if let text = view as? MailText.Reader { return text }
    return view.subviews.lazy.compactMap { reader(in: $0) }.first
}

@Test(arguments: [false, true]) @MainActor
func foldedReplyKeepsOriginalActionsWithoutAFooter(bubble: Bool) throws {
    _ = NSApplication.shared
    var post = Samples.support().posts[0]
    post.text = "Friday works.\n\nSent from my iPhone\n\nOn Monday Alex wrote:\n> How about Friday?"
    post.mine = bubble
    let host = NSHostingView(
        rootView: MessageBody(post: post, speaker: bubble ? "You" : nil, content: .includingForward)
            .fixedSize(horizontal: false, vertical: true).frame(width: 420))
    host.setFrameSize(host.fittingSize)
    host.layoutSubtreeIfNeeded()
    let view = try #require(reader(in: host))
    #expect(view.string == "Friday works.")
    #expect(abs(host.bounds.height - view.bounds.height) <= 1)
    if bubble {
        #expect(view.bounds.width > 0 && view.bounds.width < 200)
        let ink = view.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect(ink == .white)
    }
    let click = try #require(
        NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 0))
    let menu = try #require(view.menu(for: click))
    for title in ["Show Original", "Copy Full Message"] {
        let action = try #require(menu.item(withTitle: title))
        #expect(action.target === view)
    }

    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    post.copyFullMessage(to: pasteboard)
    #expect(pasteboard.string(forType: .string) == post.text)
}

@Test(arguments: [CGFloat(396), 750]) @MainActor
func teamForwardKeepsTheNoteCompactAndRevealsHiddenSearchHits(width: CGFloat) throws {
    _ = NSApplication.shared
    var post = Samples.support().posts[1]
    post.text = """
        Good news!

        ---------- Forwarded message ---------
        From: Jordan Kim <jordan@client.example>
        Date: Tue, Feb 17, 2026 at 2:18 PM
        Subject: Re: Proof

        Approved.

        On Mon, Feb 16, 2026 at 5:04 PM Maya Chen <maya@studio.example> wrote:
        > Can you review the cover?
        """
    let portraits = Portraits(folder: FileManager.default.temporaryDirectory, permission: nil)
    func render(_ forward: TeamForward?, search: SearchPhrase? = nil) throws -> (text: String, height: CGFloat) {
        let host = NSHostingView(
            rootView: ChatBubble(post: post, name: "Maya Chen", agent: false)
                .modifier(TeamForwardReader(post: post, name: "Maya Chen", forward: forward, chat: true))
                .environment(portraits).environment(\.messageSearch, search)
                .frame(width: width))
        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let view = try #require(reader(in: host))
        return (view.string, host.bounds.height)
    }
    let compact = try render(nil)
    let preview = try render(TeamForward(post))
    #expect(preview.text == "Good news!")
    let ambiguous = post.text.replacingOccurrences(of: "5:04 PM", with: "unknown time")
    let search = try #require(SearchPhrase("review the cover"))
    let hit = try render(TeamForward(post, search: search), search: search)
    #expect(hit.text == post.text)
    post.text = ambiguous
    let fallback = try render(TeamForward(post))
    #expect(fallback.text == "Good news!")
    #expect(fallback.height > compact.height)
    #expect(preview.height > fallback.height)
}

@Test @MainActor func wrappedListsAlignWithTheirTextAndStaySelectableTogether() throws {
    _ = NSApplication.shared
    let raw = """
        Here are the details 👋

        - *First item* has enough text to wrap even on a wide screen. Please take a look before we meet on Friday.
        12. Another item has a longer marker and needs more room on the left.

        Back to prose.
        """
    let copy = MailTypography.styled(raw)
    let host = NSHostingView(
        rootView: MailText(content: copy, showOriginal: {}, copyFull: {}).fixedSize(horizontal: false, vertical: true))
    host.frame = NSRect(x: 0, y: 0, width: 600, height: 800)
    host.layoutSubtreeIfNeeded()
    let view = try #require(reader(in: host))
    #expect(view.isSelectable && !view.isEditable)
    let storage = try #require(view.textStorage)
    let container = try #require(view.textContainer)
    let layout = try #require(view.layoutManager)
    let source = storage.string as NSString
    let first = source.range(of: "First item")
    let second = source.range(of: "Another item")
    let end = source.range(of: "Back to prose")
    try #require([first, second, end].allSatisfy { $0.location != NSNotFound })
    let style = try #require(
        storage.attribute(.paragraphStyle, at: second.location, effectiveRange: nil) as? NSParagraphStyle)
    #expect(style.paragraphSpacingBefore > 0)
    #expect(
        storage.attribute(.font, at: first.location, effectiveRange: nil) as? NSFont != storage.attribute(
            .font, at: end.location, effectiveRange: nil) as? NSFont)
    for width in [CGFloat(240), 360] {
        host.setFrameSize(CGSize(width: width, height: 800))
        host.layoutSubtreeIfNeeded()
        layout.ensureLayout(for: container)
        #expect(container.containerSize.width == width)
        #expect(abs(layout.usedRect(for: container).height - view.bounds.height) <= 1)
        for range in [first, second] {
            let glyph = layout.glyphIndexForCharacter(at: range.location)
            var line = NSRange()
            let origin = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line).minX
            let firstX = origin + layout.location(forGlyphAt: glyph).x
            let next = NSMaxRange(line)
            let wrappedX =
                layout.lineFragmentRect(forGlyphAt: next, effectiveRange: nil).minX
                + layout.location(forGlyphAt: next).x
            #expect(abs(wrappedX - firstX) < 1)
        }
    }
    view.setSelectedRange(NSRange(location: first.location, length: end.location - first.location))
    #expect(source.substring(with: view.selectedRange()).contains("\n12. Another item"))
}
