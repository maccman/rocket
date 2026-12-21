import AppKit
import SwiftUI
import Testing

@testable import Rocket
@testable import RocketCore

@Test @MainActor func switchingAwayFromAnUneditedSuggestionDoesNotAdoptIt() async throws {
    try await withInbox { model in
        let item = Samples.support()
        model.db.items = [item]
        model.open(item.id)
        let conversation = model.db.conversation(for: item)
        let proposal = try #require(conversation.suggestion)
        var choice = ComposerSelection()
        let selection = Binding(get: { choice }, set: { choice = $0 })
        let reply = InlineReply(model: model, conversation: conversation, mode: proposal.audience)
        let body = reply.text(selection: selection)
        #expect(reply.initialText == proposal.text)
        choice.select(.team)
        body.wrappedValue = proposal.text
        #expect(choice.current(in: conversation) == .team && model.item?.replyProposal == proposal)
        #expect(try reply.submit(selection: choice, archive: false) == .inactive)
        let team = InlineReply(model: model, conversation: conversation, mode: .team)
        #expect(team.proposal == nil && team.initialText.isEmpty)
        team.text(selection: selection).wrappedValue = "Private"
        #expect(body.wrappedValue == proposal.text)
        choice.select(proposal.audience)
        body.wrappedValue = "Edited reply"
        #expect(model.item?.replyProposal == nil)
        #expect(body.wrappedValue == "Edited reply" && model.item?.text(for: .team) == "Private")
        #expect(model.delivery == nil)
    }
}

@Test @MainActor func inlineSubmitRechecksTheReviewedEnvelopeBeforeQueueing() async throws {
    try await withInbox { model in
        var item = Samples.support()
        let original = model.db.conversation(for: item)
        let mode = try #require(original.latestReply)
        item.write("Reviewed", for: mode, recipients: original.recipients(for: mode))
        model.db.items = [item]
        model.open(item.id)
        var choice = ComposerSelection()
        choice.select(mode)
        let reply = InlineReply(model: model, conversation: model.db.conversation(for: item), mode: mode)
        #expect(!reply.needsReview)
        model.edit(item.id) { $0.teamTo = [] }
        #expect(try reply.submit(selection: choice, archive: false) == .review)
        let changed = model.db.conversation(for: try #require(model.item))
        let team = InlineReply(model: model, conversation: changed, mode: .team)
        #expect(team.needsReview)
        // A second review can also replace a saved envelope between render and Send.
        let sender = try #require(changed.recipients(for: mode, senderOnly: true))
        model.edit(item.id) { $0.setRecipients(sender, for: mode) }
        #expect(try reply.submit(selection: choice, archive: false) == .review)
        #expect(model.pendingSend == nil && model.item?.text(for: mode) == "Reviewed")
    }
}

@Test @MainActor func undoAfterSendingASuggestionIsolatesNextMessageTyping() async throws {
    try await withInbox { model in
        let item = Samples.support()
        model.db.items = [item]
        model.open(item.id)
        let original = model.db.conversation(for: item)
        let proposal = try #require(original.suggestion)
        let reply = InlineReply(model: model, conversation: original, mode: proposal.audience)
        var choice = ComposerSelection()
        choice.select(proposal.audience)
        let selection = Binding(get: { choice }, set: { choice = $0 })
        let before = reply.text(selection: selection)
        #expect(try reply.submit(selection: choice, archive: false) == .queued)
        let pending = try #require(model.pendingSend)
        let current = model.db.conversation(for: try #require(model.item))
        let queued = InlineReply(model: model, conversation: current, mode: proposal.audience)
        let next = queued.text(selection: selection)
        #expect(queued.proposal == nil && queued.initialText == "")
        before.wrappedValue = "Late commit"
        next.wrappedValue = "Follow-up"
        #expect(queued.initialText == "Follow-up")
        #expect(model.item?.text(for: proposal.audience) == proposal.text)
        #expect(model.pendingSend?.message.text == proposal.text)
        #expect(InlineReply(model: model, conversation: current, mode: .team).outgoing == nil)

        model.undoSend(pending.id)
        await pending.job.value
        next.wrappedValue = "Late edit"
        let restored = InlineReply(model: model, conversation: current, mode: proposal.audience)
        #expect(restored.initialText == proposal.text && restored.recipients == proposal.recipients)
        let saved = try #require(model.visibleDrafts.first)
        #expect(saved.id == pending.outgoing.nextDraftID && saved.text == "Follow-up")
        #expect(saved.to.isEmpty && saved.cc.isEmpty && saved.intent == nil)
    }
}

@Test @MainActor func externalMentionMovesOnlyTheTeamDraftAndRestoresTheMidWordCaret() async throws {
    try await withInbox { model in
        var item = Samples.support()
        let customer = try #require(model.db.conversation(for: item).latestReply)
        item.write("Separate reply", for: customer)
        let prefix = "👋🏽 Hi @al"
        let text = prefix + "xx, how are you?"
        item.write(text, for: .team)
        model.db.items = [item]
        model.open(item.id)
        let current = try #require(model.item)
        let reply = InlineReply(model: model, conversation: model.db.conversation(for: current), mode: .team)
        let query = try #require(MentionQuery(text, selection: NSRange(location: prefix.utf16.count, length: 0)))
        let edit = query.completing(
            Mention(email: "alex@outside.example", name: "Alex", handle: "alex", team: false, agent: false))
        var editor = DraftEditor<Audience>()
        var focus: Audience? = .team
        editor.complete(edit, in: .team, focus: &focus) { try reply.apply(edit) }
        try #require(editor.issue == nil)
        let moved = try #require(model.item)
        let external = try #require(model.db.conversation(for: moved).externalDraft)
        #expect(focus == nil && moved.text(for: .team).isEmpty)
        #expect(editor.restoration?.field == external && editor.restoration?.focusOnMount == true)
        #expect(moved.text(for: external) == "👋🏽 Hi @alex, how are you?")
        #expect(moved.text(for: customer) == "Separate reply")
        #expect(editor.selection.editor == TextSelection(insertionPoint: edit.caret))
        let request = try #require(editor.restoration)
        let all = NSRange(location: 0, length: edit.text.utf16.count)
        #expect(request.insertion(in: edit.text, range: all, focused: .team) == nil)
        #expect(request.insertion(in: text, range: all, focused: external) == nil)
        #expect(request.insertion(in: edit.text, range: NSRange(location: 3, length: 2), focused: external) == nil)
        #expect(request.insertion(in: edit.text, range: all, focused: external)?.location == "👋🏽 Hi @alex".utf16.count)
        let addressed = InlineReply(model: model, conversation: model.db.conversation(for: moved), mode: external)
        #expect(addressed.recipients?.to == [edit.person.email])
        #expect(try addressed.remove(edit.person.email) == .team)
        #expect(model.item?.text(for: .team) == edit.text && model.item?.text(for: customer) == "Separate reply")
    }
}

@Test @MainActor func draftTransitionsClearCleanupAndSelectionWithoutReplayingObservedCarets() async {
    var editor = DraftEditor<Audience>()
    var focus: Audience? = .team
    let draft = "First line\nSecond"
    let selected = draft.range(of: "First line")!
    editor.selection.editor = TextSelection(range: selected)
    #expect(editor.selection.selectedText(in: draft) == "First line")
    #expect(editor.selection.selectedText(in: "New") == "")
    #expect(editor.selection.editor == nil)
    editor.cleanup.perform(on: .constant(draft)) { _ in "Edited" }
    let job = editor.cleanup.job
    editor.focus(.team, text: draft, in: &focus)
    await job?.value
    #expect(job?.isCancelled == true && editor.cleanup.state == .idle)
    #expect(editor.selection.value == nil && editor.restoration?.offset == draft.utf16.count)
    let first = editor.restoration
    editor.focus(.team, text: draft, in: &focus)
    let all = NSRange(location: 0, length: draft.utf16.count)
    #expect(first?.insertion(in: draft, range: all, focused: focus) == nil)
    #expect(editor.restoration?.insertion(in: draft, range: all, focused: focus)?.location == draft.utf16.count)
    #expect(editor.restoration?.insertion(in: draft, range: all, focused: focus) == nil)
    editor.focus(.customer(postID: "other"), text: "", in: &focus)
    let pending = editor.restoration
    #expect(focus == nil && pending?.focusOnMount == true)
    editor.sent(archive: false, next: .team, focus: &focus)
    #expect(pending?.focusOnMount == false)
    #expect(focus == .team && editor.restoration == nil)
    editor.sent(archive: true, next: .team, focus: &focus)
    #expect(focus == nil)
}

private struct EditingConversation: View {
    let model: Model

    var body: some View {
        if let item = model.item {
            ConversationView(m: model, item: item).environment(model.photos)
        }
    }
}

extension ComposerWindow {
    fileprivate func focusedBody(_ expected: String, sourceLocation: SourceLocation = #_sourceLocation) async throws
        -> NSTextView
    {
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        repeat {
            try await Task.sleep(for: .milliseconds(50))
            contentView?.layoutSubtreeIfNeeded()
            displayIfNeeded()
            if let editor = firstResponder as? NSTextView, editor.string == expected { return editor }
        } while ContinuousClock.now < deadline
        let editor = try #require(
            firstResponder as? NSTextView, "Waiting for \(expected)", sourceLocation: sourceLocation)
        try #require(editor.string == expected, sourceLocation: sourceLocation)
        return editor
    }
}

@Test @MainActor func inlineMidDraftTypingSurvivesSwitchingToTeamAndBack() async throws {
    _ = NSApplication.shared
    try await withInbox { model in
        var item = Samples.support()
        let mode = try #require(model.db.conversation(for: item).latestReply)
        item.write("Hi 👋 there", for: mode)
        item.write("Internal", for: .team)
        model.db.items = [item]
        model.focusComposer(for: item, team: false)
        let window = ComposerWindow(
            hosting: EditingConversation(model: model)
                .environment(\.colorScheme, .dark)
                .transaction { $0.disablesAnimations = true })
        defer { window.close() }
        let editor = try await window.focusedBody("Hi 👋 there")
        editor.setSelectedRange(NSRange(location: "Hi 👋 ".utf16.count, length: 0))
        for letter in ["o", "u", "t", " "] {
            editor.insertText(letter, replacementRange: editor.selectedRange())
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(model.item?.text(for: mode) == "Hi 👋 out there")
        model.focusComposer(for: item, team: true)
        let team = try await window.focusedBody("Internal")
        team.insertText(" only", replacementRange: NSRange(location: 8, length: 0))
        _ = try await window.focusedBody("Internal only")
        model.focusComposer(for: item, team: false)
        _ = try await window.focusedBody("Hi 👋 out there")
        window.setContentSize(NSSize(width: 660, height: 480))
        _ = try await window.focusedBody("Hi 👋 out there")
        #expect(model.item?.text(for: .team) == "Internal only")
        #expect(model.pendingSend == nil)
    }
}

@Test @MainActor func fullReplyMidDraftTypingKeepsSubjectAndRecipients() async throws {
    _ = NSApplication.shared
    try await withInbox { model in
        var draft = MailDraft()
        draft.thread = "thread"
        draft.subject = "Re: " + String(repeating: "Long subject ", count: 20)
        draft.to = "anna@example.org"
        draft.cc = "copy@example.org"
        draft.text = "We have the invoice."
        model.composing = draft
        let window = ComposerWindow(
            hosting: ComposeView(m: model, draft: draft).environment(model.photos).environment(\.colorScheme, .light))
        defer { window.close() }
        let editor = try await window.focusedBody(draft.text)
        #expect(editor.selectedRange() == NSRange(location: draft.text.utf16.count, length: 0))
        editor.setSelectedRange(NSRange(location: 8, length: 0))
        for letter in ["s", "e", "n", "t", " "] {
            editor.insertText(letter, replacementRange: editor.selectedRange())
            try await Task.sleep(for: .milliseconds(30))
        }
        draft.text = "We have sent the invoice."
        #expect(editor.selectedRange().location == 13)
        #expect(model.db.drafts.first == draft && model.pendingSend == nil)
    }
}

@Test @MainActor func newMessageKeepsTheRecipientFieldReadyForMoreAddresses() async throws {
    _ = NSApplication.shared
    try await withInbox { model in
        model.compose()
        let draft = try #require(model.composing)
        let window = ComposerWindow(hosting: ComposeView(m: model, draft: draft).environment(model.photos))
        defer { window.close() }
        let editor = try await window.focusedEditor()
        try #require(editor.isFieldEditor)

        @MainActor func insert(_ input: String) async throws {
            let field = try await window.focusedEditor()
            field.insertText(input, replacementRange: field.selectedRange())
            try await Task.sleep(for: .milliseconds(80))
        }

        try await insert("first@example.org")
        try window.pressReturn()
        try await Task.sleep(for: .milliseconds(80))
        #expect(editor.string.isEmpty)
        try await insert("second@example.org, ")
        try window.typeKey("\u{7f}", code: 51)
        try await Task.sleep(for: .milliseconds(80))
        #expect(editor.string == "second@example.org")
        try window.pressReturn()
        try await Task.sleep(for: .milliseconds(80))
        try await insert("third@example.org")
        let targets = "first@example.org, second@example.org, third@example.org"
        #expect(model.composing?.to == targets)
        #expect(editor.string == "third@example.org")

        let cc = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "C",
                charactersIgnoringModifiers: "C", isARepeat: false, keyCode: 8))
        NSApp.sendEvent(cc)
        try await Task.sleep(for: .milliseconds(100))
        try await insert("copy@example.org; another@example.org")
        #expect(model.composing?.to == targets)
        #expect(model.composing?.cc == "copy@example.org, another@example.org")
        #expect(model.composing?.text == "")
        try window.pressReturn()
        try await Task.sleep(for: .milliseconds(80))
        try await insert("Message body")
        #expect(model.composing?.text == "Message body")
        #expect(model.pendingSend == nil)
    }
}

@Test @MainActor func inlineRecipientsStartCollapsedAndSupportKeyboardEditing() async throws {
    _ = NSApplication.shared
    try await withInbox { model in
        var item = Samples.support()
        let mode = try #require(model.db.conversation(for: item).latestReply)
        item.write("Reviewed copy", for: mode)
        item.write("Private", for: .team)
        model.db.items = [item]
        model.focusComposer(for: item, team: true)
        let window = ComposerWindow(hosting: EditingConversation(model: model))
        defer { window.close() }
        @MainActor func layout() {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
        @MainActor func press(_ text: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) throws {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: modifiers,
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: text,
                    charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
            NSApp.sendEvent(event)
            layout()
        }
        _ = try await window.focusedBody("Private")
        model.focusComposer(for: item, team: false)
        _ = try await window.focusedBody("Reviewed copy")
        #expect(model.recipientReview == nil)
        try press("T", 17, [.command, .shift])
        let to = try await window.focusedBody("")
        try #require(to.isFieldEditor)
        to.insertText("incomplete@", replacementRange: to.selectedRange())
        layout()
        #expect(model.recipientReview?.unfinished == true)
        model.focusComposer(for: item, team: true)
        layout()
        #expect(model.recipientReview?.id == mode && to.string == "incomplete@")
        try press("\u{1b}", 53)
        #expect(model.recipientReview?.unfinished == false)
        try press("c", 8, [.command, .shift])
        let cc = try await window.focusedBody("")
        #expect(model.recipientReview?.id == mode && cc.isFieldEditor)
        cc.insertText("one@example.org; two@example.org", replacementRange: cc.selectedRange())
        layout()
        try press("\t", 48)
        let bcc = try await window.focusedBody("")
        #expect(model.item?.draftRecipients?[mode.key]?.cc == ["one@example.org", "two@example.org"])
        bcc.insertText("hidden@example.org", replacementRange: bcc.selectedRange())
        layout()
        try press("\r", 36)
        #expect(model.item?.draftRecipients?[mode.key]?.bcc.last == "hidden@example.org")
        try press("\u{7f}", 51)
        #expect(model.item?.draftRecipients?[mode.key]?.bcc.contains("hidden@example.org") == false)
        try press("z", 6, .command)
        #expect(model.item?.draftRecipients?[mode.key]?.bcc.last == "hidden@example.org")
        try press("\u{1b}", 53)
        _ = try await window.focusedBody("Reviewed copy")
        #expect(model.recipientReview == nil)
        try press("b", 11, [.shift, .command])
        _ = try await window.focusedBody("")
        try press("\t", 48, .shift)
        let copies = try await window.focusedBody("")
        copies.insertText("three@example.org", replacementRange: copies.selectedRange())
        layout()
        try press("\r", 36)
        #expect(model.item?.draftRecipients?[mode.key]?.cc.last == "three@example.org")
        let recipients = try #require(model.item?.draftRecipients?[mode.key])

        // Lay out the next row, then press Tab again without yielding for it to take focus.
        try press("\t", 48)
        #expect(model.recipientReview?.id == mode)
        try press("\t", 48)
        _ = try await window.focusedBody("Reviewed copy")
        #expect(model.recipientReview == nil)

        // The same handoff goes through To when moving backwards from Cc.
        try press("c", 8, [.command, .shift])
        _ = try await window.focusedBody("")
        try press("\t", 48, .shift)
        #expect(model.recipientReview?.id == mode)
        try press("\t", 48, .shift)
        _ = try await window.focusedBody("Reviewed copy")
        #expect(model.recipientReview == nil && model.pendingSend == nil)
        #expect(model.item?.draftRecipients?[mode.key] == recipients)
        #expect(model.item?.text(for: mode) == "Reviewed copy")
        #expect(model.item?.text(for: .team) == "Private")
    }
}

@Test @MainActor func undoingAnInferredTeamChangeKeepsFutureParticipantsAutomatic() async throws {
    try await withInbox { model in
        var item = Samples.support()
        item.teamTo = nil
        model.db.items = [item]
        model.open(item.id)
        let initial = model.db.conversation(for: try #require(model.item))
        let inferred = try #require(initial.recipients(for: .team))
        let member = try #require(inferred.to.first)
        var selection = ReplyRecipientReview(in: initial, for: .team)
        selection.include(member, false)
        let edited = try #require(selection.preview(in: initial).proposed)
        try InlineReply(model: model, conversation: initial, mode: .team).address(edited)
        #expect(model.item?.teamTo == edited.to)
        let changed = model.db.conversation(for: try #require(model.item))
        try InlineReply(model: model, conversation: changed, mode: .team).address(inferred, inferTeam: true)
        let restored = try #require(model.item)
        #expect(restored.teamTo == nil && restored.draftRecipients?[Audience.team.key] == nil)
        #expect(model.db.conversation(for: restored).displayedRecipients(for: .team) == inferred)
    }
}

@Test @MainActor func recipientEditPreservesVisibleSuggestionAndCannotRetargetAQueuedSend() async throws {
    try await withInbox { model in
        let item = Samples.support()
        model.db.items = [item]
        model.open(item.id)
        let original = model.db.conversation(for: try #require(model.item))
        let suggestion = try #require(original.suggestion)
        let mode = suggestion.audience
        var fields = suggestion.recipients.fields
        try fields.add(["hidden@example.org"], to: .bcc)
        let list = try original.editedReply(fields, for: mode)
        let reply = InlineReply(model: model, conversation: original, mode: mode)
        try reply.address(list)
        let edited = try #require(model.item)
        #expect(edited.replyProposal == nil && edited.text(for: mode) == suggestion.text)
        #expect(edited.teamTo == item.teamTo)
        #expect(throws: Problem.self) { try reply.address(suggestion.recipients) }
        let active = InlineReply(model: model, conversation: model.db.conversation(for: edited), mode: mode)
        var selection = ComposerSelection()
        selection.select(mode)
        #expect(try active.submit(selection: selection, archive: false) == .queued)
        let pending = try #require(model.pendingSend)
        #expect(pending.message.bcc == list.bcc)
        #expect(throws: Problem.self) { try active.address(suggestion.recipients) }
        model.undoSend(pending.id)
        await pending.job.value
        #expect(model.item?.draftRecipients?[mode.key] == list)
    }
}
