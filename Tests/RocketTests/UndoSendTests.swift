import Foundation
import Synchronization
import Testing

@testable import Rocket
@testable import RocketCore

@MainActor private func newDraft(_ model: Model) -> MailDraft {
    model.db.mailboxes = [Mailbox(email: "support@studio.example", cursor: "1")]
    model.db.directory = Samples.members
    var draft = MailDraft()
    draft.from = "support@studio.example"
    draft.to = "@maya"
    draft.cc = "@finance"
    draft.subject = "Invoice"
    draft.text = "Please check the amount."
    draft.files = [MailFile(name: "invoice.txt", data: Data("Example".utf8))]
    draft.record.asks = [Ask(owner: "@maya", title: "Check the invoice")]
    return draft
}

private func unexpectedService() async throws -> Service {
    Issue.record("Gmail was accessed unexpectedly")
    throw Problem("Unexpected Gmail access")
}

@MainActor private func withSentArchive(expected: Bool, _ run: (Model) async throws -> Void) async throws {
    let writes = Mutex<[[String: [String]]]>([])
    let access = AccountAccess(
        read: { _, _ in Credential(token: "fixture") },
        transport: Transport { request in
            if request.url?.lastPathComponent == "profile" {
                return Data(#"{"emailAddress":"support@studio.example","historyId":"1"}"#.utf8)
            }
            #expect(request.url?.path.hasSuffix("/messages/example-39/modify") == true)
            let body = try JSONDecoder().decode([String: [String]].self, from: #require(request.httpBody))
            writes.withLock { $0.append(body) }
            return Data(#"{"id":"example-39"}"#.utf8)
        })
    try await withInbox(access: access) { model in
        try await run(model)
        try await waitForSync(model)
        #expect(model.issues.isEmpty)
        #expect(writes.withLock { $0 } == (expected ? [["removeLabelIds": ["INBOX"]]] : []))
    }
}

@Test @MainActor func undoRestoresTheOriginalEditableDraftAndCancelsOnlyThatSend() async throws {
    try await withInbox { model in
        let draft = newDraft(model)
        try model.queueSend(draft, service: unexpectedService)
        let first = try #require(model.pendingSend)
        #expect(model.outgoing(in: Samples.support()) == nil)
        #expect(first.message.to == "maya@studio.example" && first.message.cc == "finance@studio.example")
        #expect(first.outgoing.toNames == ["maya@studio.example": "Maya Chen"])
        #expect(first.message.record.asks.first?.owner == first.message.to)
        #expect(try model.store.load().drafts == [draft])
        #expect(throws: Problem.self) { try model.queueSend(draft, service: unexpectedService) }
        let notice = try #require(model.toolbarNotice)
        #expect(notice.id == first.id && notice.text == "Message sent" && notice.symbol == "paperplane.fill")
        #expect(model.undoHistory.isEmpty && model.noticeDeadline == nil)
        #expect(OutgoingDetails(first.outgoing) != nil)
        model.notify("Sync complete")
        #expect(model.toolbarNotice?.id == first.id)
        model.undoToolbarNotice(notice.id)
        #expect(model.composing == draft && model.posting == nil)
        #expect(model.toolbarNotice?.text == "Sync complete")
        model.composing = nil
        try model.queueSend(draft, service: unexpectedService)
        let second = try #require(model.pendingSend)
        model.undoToolbarNotice(first.id)
        model.dismissToolbarNotice(first.id)
        await first.job.value
        #expect(model.pendingSend?.id == second.id && model.toolbarNotice?.id == second.id)
        model.stop()
        await second.job.value
        #expect(model.pendingSend == nil && model.posting == nil)
        #expect(try model.store.load().drafts == [draft])
    }
}

@Test @MainActor func dismissingSendNoticeKeepsKeyboardUndoAndEarlierActions() async throws {
    try await withInbox { model in
        let item = try #require(model.rows.first)
        model.move(item, to: .closed)
        let archive = try #require(model.toolbarNotice)
        let draft = newDraft(model)
        try model.queueSend(draft, service: unexpectedService)
        let pending = try #require(model.pendingSend)
        model.undoToolbarNotice(archive.id)
        model.dismissToolbarNotice(pending.id)
        #expect(model.toolbarNotice == nil && model.pendingSend?.id == pending.id)
        #expect(!pending.job.isCancelled && model.undoHistory.count == 1)
        model.undo()
        await pending.job.value
        #expect(pending.job.isCancelled && model.composing == draft)
        #expect(model.lookup(item.id)?.bucket == .closed && model.toolbarNotice?.id == archive.id)
        model.undoToolbarNotice(pending.id)
        #expect(model.undoHistory.count == 1)
        model.undoToolbarNotice(archive.id)
        #expect(model.lookup(item.id) == item && model.undoHistory.isEmpty)
    }
}

@Test @MainActor func undoFromAnotherEditorPreservesItsDraftAndReopensTheOriginal() async throws {
    try await withInbox { model in
        let draft = newDraft(model)
        try model.queueSend(draft, service: unexpectedService)
        let pending = try #require(model.pendingSend)
        var other = MailDraft()
        other.from = draft.from
        other.to = "other@example.org"
        other.text = "A separate draft"
        model.composing = other
        model.undoToolbarNotice(pending.id)
        await pending.job.value
        #expect(model.composing == draft && model.db.drafts.contains(other))
    }
}

@Test(arguments: [false, true]) @MainActor
func undoReturnsToTheExactReplyAndKeepsTheTeamDraft(archive: Bool) async throws {
    try await withInbox { model in
        var item = Samples.support()
        let mode = Audience.customer(postID: item.posts[0].id)
        let recipients = try #require(model.db.conversation(for: item).recipients(for: mode, senderOnly: true))
        item.write("To Anna", for: mode, recipients: recipients)
        item.write("Internal", for: .team)
        model.db.items = [item]
        model.open(item.id)
        let draft = try model.db.conversation(for: item).draft(for: mode)
        try model.queueSend(draft, archive: archive, service: unexpectedService)
        let pending = try #require(model.pendingSend)
        #expect(pending.outgoing.archive == archive && model.item?.inInbox == true)
        let preview = try #require(model.outgoing(in: item)?.post)
        #expect(preview.mine && preview.text == "To Anna")
        #expect(preview.mail?.to == ["anna@pine.example"] && preview.mail?.cc == [])
        #expect(!model.db.conversation(for: item).internalPost(preview))
        #expect(try model.store.load().items.first?.posts == item.posts)
        model.navigate(Route(page: .drafts))
        #expect(!pending.outgoing.belongs(to: model.item))
        let notice = try #require(model.toolbarNotice)
        #expect(notice.id == pending.id && notice.text.contains("Archiving") == archive)
        #expect(OutgoingDetails(pending.outgoing) == nil)
        model.undoToolbarNotice(notice.id)
        await pending.job.value
        #expect(model.outgoing(in: item) == nil)
        #expect(model.item?.posts == item.posts && model.item?.inInbox == true)
        #expect(model.focusCompose == Model.ComposeFocus(thread: item.id, audience: mode))
        let restored = try #require(model.item)
        #expect(try model.db.conversation(for: restored).draft(for: mode, id: draft.id) == draft)
        #expect(restored.text(for: .team) == "Internal")
        #expect(model.db.drafts.isEmpty)
    }
}

@Test(arguments: [false, true]) @MainActor
func simulatedSendWaitsAndPostsOnlyOnceLocally(archive: Bool) async throws {
    try await withInbox { model in
        var item = Samples.support()
        item.write("Team update", for: .team)
        model.db.items = [item]
        model.open(item.id)
        let draft = try model.db.conversation(for: item).draft(for: .team)
        try model.queueSend(draft, archive: archive, delay: .milliseconds(30), service: unexpectedService)
        let pending = try #require(model.pendingSend)
        let notice = try #require(model.toolbarNotice)
        #expect(notice.symbol == "lock.fill" && notice.text.contains("simulated"))
        model.setNoticePaused(true, id: notice.id)
        let preview = try #require(model.outgoing(in: item)?.post)
        #expect(draft.thread == nil && model.db.conversation(for: item).internalPost(preview))
        #expect(preview.mine && preview.text == draft.text)
        #expect(model.db.items[0].posts == item.posts)
        await pending.job.value
        #expect(SuspendingClock.now >= pending.deadline)
        #expect(model.toolbarNotice?.id != notice.id)
        model.undoToolbarNotice(notice.id)
        #expect(model.outgoing(in: item) == nil)
        #expect(model.db.items[0].posts.last?.id == preview.id)
        #expect(model.db.items[0].posts.count == item.posts.count + 1)
        #expect(model.db.items[0].posts.last?.text == draft.text)
        #expect(model.db.items[0].text(for: .team).isEmpty)
        #expect(model.db.drafts.isEmpty && model.posting == nil && model.error == nil)
        #expect((model.db.items[0].bucket == .closed) == archive)
        #expect((model.item == nil) == archive)
        if archive {
            model.undo()
            #expect(model.item?.inInbox == true && model.item?.posts.last?.text == draft.text)
        }
    }
}

@Test @MainActor func fullEditorPreviewIsScopedToItsThreadAndUndoRestoresAttachments() async throws {
    try await withInbox { model in
        var draft = newDraft(model)
        var item = Samples.support()
        item.id = model.db.mailboxes[0].threadID("invoice")
        item.destination = .gmail(
            thread: "invoice", to: "maya@studio.example", messageID: "<invoice@studio.example>", subject: item.title)
        model.db.items = [item]
        draft.thread = "invoice"
        draft.parent = "<invoice@studio.example>"
        draft.revision = item.revision
        try model.queueSend(draft, service: unexpectedService)
        let pending = try #require(model.pendingSend)
        let outgoing = try #require(model.outgoing(in: item))
        #expect(outgoing.post.messageText == draft.text && outgoing.message.files == draft.files)
        #expect(outgoing.post.mail?.to == ["maya@studio.example"])
        #expect(outgoing.post.mail?.cc == ["finance@studio.example"])
        var other = item
        other.id = model.db.mailboxes[0].threadID("other")
        #expect(model.outgoing(in: other) == nil)
        other = item
        other.mailAccount = "other@studio.example"
        #expect(model.outgoing(in: other) == nil)
        model.undoSend(pending.id)
        await pending.job.value
        #expect(model.composing == draft && model.outgoing(in: item) == nil)
    }
}

@Test(arguments: [false, true]) @MainActor
func sentCopyOnlyRestoresUnreadForNewIncomingMail(incomingDuringSend: Bool) async throws {
    try await withInbox { model in
        let box = Mailbox(email: "me@example.org", cursor: "1")
        model.db = Inbox()
        model.db.mailboxes = [box]
        func thread(_ messages: [[String: Any]]) throws -> Item {
            let item = try #require(Service.parseThread(JSON(["messages": messages]), id: "chat", account: box.email))
            return box.localItem(item)
        }
        var messages: [[String: Any]] = [["id": "first", "labelIds": ["INBOX", "STARRED", "UNREAD"]]]
        let original = try thread(messages)
        model.mergeMail([original])
        model.open(original.id)
        #expect(model.rows.first?.unread == false)

        // Opening in Rocket leaves the original UNREAD label in Gmail.
        if incomingDuringSend { messages.append(["id": "other", "labelIds": ["INBOX", "UNREAD"]]) }
        messages.append(["id": "sent", "labelIds": ["SENT"]])
        var draft = MailDraft()
        draft.from = box.email
        draft.accepted = "sent"
        let sent = try thread(messages)
        #expect(model.mergeSentCopy(sent, of: draft))
        #expect(model.rows.first?.unread == incomingDuringSend)
        #expect(model.overview.priorityUnread == (incomingDuringSend ? 1 : 0))

        messages.append(["id": "later", "labelIds": ["INBOX", "UNREAD"]])
        model.mergeMail([try thread(messages)])
        #expect(model.rows.first?.unread == true)
    }
}

@Test(arguments: [false, true]) @MainActor
func syncCanReplaceThePreviewBeforeTheSendRequestReturns(archive: Bool) async throws {
    try await withSentArchive(expected: archive) { model in
        let account = newDraft(model).from
        var item = Samples.support()
        item.id = model.db.mailboxes[0].threadID("invoice")
        item.destination = .gmail(
            thread: "invoice", to: "anna@pine.example", messageID: "<one@pine.example>", subject: item.title)
        item.posts = [item.posts[0]]
        item.draft = "Invoice attached"
        model.db.items = [item]
        model.open(item.id)
        let draft = try MailDraft(reply: item, from: account, all: false)
        var sent = item
        var post = try draft.outgoingPost()
        post.id = "sent"
        sent.posts.append(post)
        sent.revision = post.id
        try model.queueSend(draft, archive: archive, delay: .zero) { [sent] in
            Service(
                token: "fixture",
                transport: Transport { request in
                    if request.httpMethod == "POST" {
                        await MainActor.run {
                            #expect(model.outgoing(in: sent)?.post.text == draft.text)
                            model.mergeMail([sent])
                            #expect(model.outgoing(in: sent) == nil && model.posting == draft.id)
                            #expect(model.lookup(sent.id)?.unread == false)
                        }
                        return Data(#"{"id":"sent","threadId":"invoice"}"#.utf8)
                    }
                    return Data(#"{"messages":[]}"#.utf8)
                })
        }
        let pending = try #require(model.pendingSend)
        #expect(pending.outgoing.toNames == ["anna@pine.example": "Anna Park"])
        await pending.job.value
        #expect(model.error == nil && model.posting == nil && model.db.drafts.isEmpty)
        #expect(model.lookup(item.id)?.posts == sent.posts)
        #expect((model.lookup(item.id)?.bucket == .closed) == archive)
    }
}

@Test @MainActor func invalidOrChangedMailStaysUnsent() async throws {
    try await withInbox { model in
        let draft = newDraft(model)
        var invalid = draft
        invalid.to = "@unknown"
        #expect(throws: Problem.self) { try model.queueSend(invalid, service: unexpectedService) }
        #expect(model.pendingSend == nil && model.db.drafts.isEmpty)
        try model.queueSend(draft, delay: .zero, service: unexpectedService)
        let pending = try #require(model.pendingSend)
        model.db.directory?[0].email = "other@example.org"
        await pending.job.value
        #expect(model.error?.contains("not sent") == true)
        #expect(model.db.drafts == [draft] && model.posting == nil)
    }
}

@Test @MainActor func conversationChangeWhileAuthorizingStopsDeliveryBeforeAnAttempt() async throws {
    try await withInbox { model in
        _ = newDraft(model)
        var item = Samples.support()
        item.teamTo = nil
        item.id = model.db.mailboxes[0].threadID("customer")
        item.posts = [item.posts[0]]
        item.destination = .gmail(
            thread: "customer", to: "anna@pine.example", messageID: "<one@pine.example>", subject: item.title)
        let mode = Audience.customer(postID: item.posts[0].id)
        item.write("To Anna", for: mode)
        model.db.items = [item]
        let draft = try model.db.conversation(for: item).draft(for: mode)
        try model.queueSend(draft, delay: .zero) {
            #expect(model.pendingSend == nil && model.posting == draft.id)
            let outgoing = try #require(model.outgoing(in: item))
            #expect(outgoing.post.text == draft.text)
            model.nextMessage(after: outgoing).wrappedValue = "Unsent follow-up"
            model.db.items[0].revision = "changed"
            return Service(
                token: "fixture",
                transport: Transport { _ in
                    Issue.record("Stale message submitted")
                    throw URLError(.badURL)
                })
        }
        let pending = try #require(model.pendingSend)
        await pending.job.value
        #expect(model.error?.contains("not sent") == true)
        #expect(model.outgoing(in: item) == nil)
        #expect(model.db.items[0].text(for: mode) == draft.text)
        let saved = try #require(model.visibleDrafts.first)
        #expect(saved.text == "Unsent follow-up" && saved.to.isEmpty && saved.attempted == nil)
    }
}

@Test @MainActor func aDifferentGmailSenderLeavesTheDraftUnsentAndEditable() async throws {
    try await withInbox { model in
        let draft = newDraft(model)
        try model.queueSend(draft, delay: .zero) {
            Service(
                token: "fixture",
                transport: Transport { request in
                    #expect(request.httpMethod == "GET" && request.url?.lastPathComponent == "sendAs")
                    return Data(#"{"sendAs":[{"sendAsEmail":"other@example.org","isPrimary":true}]}"#.utf8)
                })
        }
        let pending = try #require(model.pendingSend)
        await pending.job.value
        #expect(model.error?.contains("another account") == true)
        #expect(model.posting == nil && model.db.drafts == [draft])
        #expect(try model.store.load().drafts == [draft])
    }
}

@Test @MainActor func expiredSendRecordsAnAttemptBeforeGmailAndKeepsUncertainDeliveriesLocked() async throws {
    try await withInbox { model in
        let draft = newDraft(model)
        let url = model.store.url
        try model.queueSend(draft, archive: true, delay: .milliseconds(30)) {
            #expect(model.pendingSend == nil && model.toolbarNotice == nil && model.db.drafts == [draft])
            return Service(
                token: "fixture",
                transport: Transport { request in
                    if request.url?.lastPathComponent == "sendAs" {
                        #expect(try Persistence(url: url).load().drafts.first?.attempted == nil)
                        return Data(
                            #"{"sendAs":[{"sendAsEmail":"support@studio.example","isPrimary":true,"displayName":"Studio"}]}"#
                                .utf8)
                    }
                    #expect(request.url?.path.hasSuffix("/messages/send") == true)
                    let persisted = try #require(Persistence(url: url).load().drafts.first)
                    #expect(persisted.id == draft.id && persisted.attempted != nil)
                    #expect(persisted.to == "maya@studio.example")
                    throw URLError(.timedOut)
                })
        }
        let pending = try #require(model.pendingSend)
        await pending.job.value
        #expect(SuspendingClock.now >= pending.deadline)
        #expect(model.error?.contains("Delivery unconfirmed") == true)
        #expect(model.db.drafts.first?.attempted != nil && model.posting == nil)
        var attempt = try #require(model.db.drafts.first)
        #expect(attempt.archiveAfterSend == true)
        attempt.missingFromSentAt = .now
        #expect(try attempt.retryCopy().archiveAfterSend == nil)
        model.undoSend(pending.id)
        #expect(model.composing == nil)
        #expect(throws: Problem.self) { try model.queueSend(draft, service: unexpectedService) }
    }
}

@Test(arguments: [false, true]) @MainActor
func sentMailReconcilesTheDraftAfterTheCountdown(archive: Bool) async throws {
    try await withInbox { model in
        let draft = newDraft(model)
        let original = try #require(model.db.items.first)
        model.open(original.id)
        try model.queueSend(draft, archive: archive, delay: .zero) {
            Service(
                token: "fixture",
                transport: Transport { request in
                    if request.url?.path.hasSuffix("/settings/sendAs") == true {
                        return Data(
                            #"{"sendAs":[{"sendAsEmail":"support@studio.example","isPrimary":true,"displayName":""}]}"#
                                .utf8)
                    }
                    if request.url?.path == "/v1/people/me" {
                        return Data(#"{"names":[{"displayName":"Sam Taylor"}]}"#.utf8)
                    }
                    if request.httpMethod == "POST" {
                        #expect(request.url?.path.hasSuffix("/messages/send") == true)
                        let body = try JSONDecoder().decode([String: String].self, from: #require(request.httpBody))
                        let data = try #require(Data(urlEncoded: body["raw"] ?? ""))
                        #expect(
                            String(decoding: data, as: UTF8.self).hasPrefix(
                                "From: Sam Taylor <support@studio.example>\r\n"))
                        return Data(#"{"id":"sent","threadId":"reply"}"#.utf8)
                    }
                    #expect(request.url?.path.hasSuffix("/threads/reply") == true)
                    return Data(#"{"messages":[{"id":"sent","labelIds":["SENT"],"snippet":"Delivered"}]}"#.utf8)
                })
        }
        if archive { model.previewSendID = draft.id }
        let pending = try #require(model.pendingSend)
        await pending.job.value
        #expect(model.posting == nil && model.error == nil)
        #expect(model.db.drafts.isEmpty)
        let sent = try #require(model.lookup(model.db.mailboxes[0].threadID("reply")))
        #expect(sent.posts.last?.id == "sent")
        #expect((sent.bucket == .closed) == archive)
        #expect(model.item?.id == original.id && model.item?.bucket == original.bucket)
    }
}

@Test @MainActor func newMessageOpensWithAnInlineFollowUpAndUndoRestoresIt() async throws {
    try await withInbox { model in
        let box = Mailbox(email: "me@example.org", cursor: "1")
        model.db.mailboxes = [box]
        var draft = MailDraft()
        draft.from = box.email
        draft.to = "sam@example.org"
        draft.text = "Are you free tomorrow?"
        draft.subject = draft.conversationSubject
        try model.queueSend(draft, delay: .zero) {
            Service(
                token: "fixture",
                transport: Transport { request in
                    if request.url?.path.hasSuffix("/settings/sendAs") == true {
                        return Data(
                            #"{"sendAs":[{"sendAsEmail":"me@example.org","isPrimary":true,"displayName":"Me"}]}"#.utf8)
                    }
                    if request.httpMethod == "POST" { return Data(#"{"id":"sent","threadId":"chat"}"#.utf8) }
                    #expect(request.url?.path.hasSuffix("/threads/chat") == true)
                    return Data(
                        """
                        {"messages":[{"id":"sent","labelIds":["SENT"],"snippet":"Are you free tomorrow?",
                        "payload":{"headers":[{"name":"From","value":"Me <me@example.org>"},
                        {"name":"To","value":"sam@example.org"},{"name":"Subject","value":"Are you free tomorrow?"},
                        {"name":"Message-ID","value":"<first@example.org>"}]}}]}
                        """.utf8)
                })
        }
        model.previewSendID = draft.id
        let pending = try #require(model.pendingSend)
        model.nextMessage(after: pending.outgoing).wrappedValue = "How about noon?"
        await pending.job.value
        let sent = try #require(model.item)
        #expect(sent.id == box.threadID("chat") && sent.posts.map(\.text) == [draft.text])
        #expect(model.error == nil && model.db.drafts.isEmpty)
        let c = model.db.conversation(for: sent)
        let mode = try #require(ComposerSelection().current(in: c))
        #expect(c.latestReply == nil && c.replyContext == nil)
        #expect(model.focusCompose?.audience == mode)
        model.compose(reply: sent)
        model.db.keep(try #require(model.composing))
        model.composing = nil
        #expect(model.db.replyDraft(for: sent) == nil && model.visibleDrafts.isEmpty)
        #expect(sent.text(for: mode) == "How about noon?")
        let reply = try model.db.conversation(for: #require(model.item)).draft(for: mode)
        #expect(reply.to == draft.to && reply.cc.isEmpty && reply.bcc.isEmpty)
        #expect(reply.thread == "chat" && reply.parent == "<first@example.org>")
        #expect(reply.references == ["<first@example.org>"] && reply.subject == "Re: " + draft.subject)
        try model.queueSend(reply, service: unexpectedService)
        let followUp = try #require(model.pendingSend)
        model.undoSend(followUp.id)
        await followUp.job.value
        #expect(model.item?.text(for: mode) == "How about noon?" && model.item?.posts == sent.posts)
        #expect(model.focusCompose?.audience == mode && model.db.drafts.isEmpty)
    }
}

@Test @MainActor func typingDuringUndoKeepsBothDraftsAndNeverChangesTheQueuedReply() async throws {
    try await withInbox { model in
        var item = Samples.support()
        let mode = Audience.customer(postID: item.posts[0].id)
        let recipients = try #require(model.db.conversation(for: item).recipients(for: mode, senderOnly: true))
        item.write("Reviewed reply", for: mode, recipients: recipients)
        item.write("Private note", for: .team)
        model.db.items = [item]
        model.open(item.id)
        let draft = try model.db.conversation(for: item).draft(for: mode)
        try model.queueSend(draft, service: unexpectedService)
        let pending = try #require(model.pendingSend)
        let input = model.nextMessage(after: pending.outgoing)
        #expect(input.wrappedValue.isEmpty)
        input.wrappedValue = "One more thing"
        #expect(model.visibleDrafts.isEmpty)
        #expect(model.pendingSend?.message == draft)
        #expect(model.item?.text(for: mode) == draft.text)
        model.save()
        #expect(try model.store.load().drafts.first?.text == "One more thing")
        model.undoSend(pending.id)
        await pending.job.value
        input.wrappedValue = "Late field commit"
        let recovered = try #require(model.visibleDrafts.first)
        #expect(recovered.text == "One more thing" && recovered.to.isEmpty && recovered.cc.isEmpty)
        #expect(recovered.intent == nil && recovered.thread == nil && recovered.attempted == nil)
        #expect(model.item?.text(for: .team) == "Private note")
        #expect(model.item?.text(for: mode) == draft.text)
        #expect(model.item?.draftRecipients?[mode.key] == recipients)
    }
}

@Test @MainActor func successfulSendPromotesOnlyTheNextTextToTheReviewedAudience() async throws {
    try await withInbox { model in
        var item = Samples.support()
        let mode = Audience.customer(postID: item.posts[3].id)
        let recipients = try #require(model.db.conversation(for: item).recipients(for: mode, senderOnly: true))
        item.write("First reply", for: mode, recipients: recipients)
        item.write("Still private", for: .team)
        model.db.items = [item]
        let draft = try model.db.conversation(for: item).draft(for: mode)
        try model.queueSend(draft, delay: .zero, service: unexpectedService)
        let pending = try #require(model.pendingSend)
        model.nextMessage(after: pending.outgoing).wrappedValue = "Second reply"
        await pending.job.value
        let updated = try #require(model.lookup(item.id))
        #expect(updated.posts.last?.text == "First reply" && updated.posts.count == item.posts.count + 1)
        #expect(updated.text(for: .team) == "Still private")
        let next = try model.db.conversation(for: updated).draft(for: mode)
        #expect(next.text == "Second reply" && next.to == draft.to && next.cc.isEmpty && next.bcc.isEmpty)
        #expect(model.db.drafts.isEmpty && model.posting == nil)
    }
}

@Test @MainActor func syncHandsOffTheNextDraftEvenBeforeTheSendRequestReturns() async throws {
    try await withInbox { model in
        _ = newDraft(model)
        var item = Samples.support()
        item.id = model.db.mailboxes[0].threadID("invoice")
        item.teamTo = nil
        item.posts = [item.posts[0]]
        item.destination = .gmail(
            thread: "invoice", to: "anna@pine.example", messageID: "<one@pine.example>", subject: item.title)
        let mode = Audience.customer(postID: item.posts[0].id)
        item.write("First reply", for: mode)
        model.db.items = [item]
        let draft = try model.db.conversation(for: item).draft(for: mode)
        var sent = item
        var post = try draft.outgoingPost()
        post.id = "sent"
        sent.posts.append(post)
        sent.revision = post.id
        try model.queueSend(draft, delay: .zero) { [sent] in
            Service(
                token: "fixture",
                transport: Transport { request in
                    if request.httpMethod == "POST" {
                        try await MainActor.run {
                            let sending = try #require(model.outgoing(in: sent))
                            let input = model.nextMessage(after: sending)
                            #expect(input.wrappedValue == "Second reply")
                            #expect(model.db.drafts.first { $0.attempted != nil }?.text == "First reply")
                            input.wrappedValue = "Edited while sending"
                            model.mergeMail([sent])
                            input.wrappedValue = "Late commit"
                            #expect(model.outgoing(in: sent) == nil && model.posting == draft.id)
                        }
                        return Data(#"{"id":"sent","threadId":"invoice"}"#.utf8)
                    }
                    return Data(#"{"messages":[]}"#.utf8)
                })
        }
        let pending = try #require(model.pendingSend)
        model.nextMessage(after: pending.outgoing).wrappedValue = "Second reply"
        await pending.job.value
        #expect(model.error == nil && model.posting == nil && model.db.drafts.isEmpty)
        #expect(model.lookup(item.id)?.text(for: mode) == "Edited while sending")
    }
}

@Test(arguments: [false, true]) @MainActor
func delayedTeamSendArchivesOnlyTheReviewedConversation(newerReply: Bool) async throws {
    try await withSentArchive(expected: !newerReply) { model in
        _ = newDraft(model)
        let box = model.db.mailboxes[0]
        model.db.teammates = ["maya@studio.example", "finance@studio.example"]
        var root = Samples.support()
        root.id = box.threadID("invoice")
        root.destination = .gmail(
            thread: "invoice", to: "anna@pine.example", messageID: "<one@pine.example>", subject: root.title)
        root.posts = [root.posts[0]]
        root.revision = root.posts[0].id
        root.write("Checking with the team", for: .team)
        let other = try #require(model.db.items.first { $0.source == .claude })
        model.db.items = [root, other]
        model.open(root.id)
        let draft = try model.db.conversation(for: root).draft(for: .team)
        try model.queueSend(draft, archive: true, delay: .zero) {
            Service(
                token: "fixture",
                transport: Transport { request in
                    if request.httpMethod == "POST" {
                        return Data(#"{"id":"sent","threadId":"team"}"#.utf8)
                    }
                    return Data(#"{"messages":[]}"#.utf8)
                })
        }
        let pending = try #require(model.pendingSend)
        await pending.job.value
        #expect(model.item?.inInbox == true)
        let attempt = try #require(model.store.load().drafts.first)
        #expect(attempt.accepted == "sent" && attempt.archiveAfterSend == true)
        model.open(other.id)
        var team = root
        team.id = box.threadID("team")
        team.destination = .gmail(
            thread: "team", to: draft.to, messageID: draft.messageID, subject: draft.subject)
        team.posts = [try draft.outgoingPost()]
        team.posts[0].id = "sent"
        team.posts[0].mail?.teamReference = draft.intent?.teamReference
        team.revision = "sent"
        if newerReply {
            var reply = root.posts[0]
            reply.date = team.date.addingTimeInterval(1)
            reply.id = "new"
            root.posts.append(reply)
            root.revision = reply.id
        }
        model.mergeMail([team, root])
        #expect(model.conversations.parent[team.id] == root.id)
        #expect((model.lookup(root.id)?.bucket == .closed) == !newerReply)
        #expect(model.lookup(team.id)?.bucket != .closed && model.db.drafts.isEmpty)
        #expect(model.item?.id == other.id && model.item?.bucket == other.bucket)
    }
}

@Test @MainActor func checkSentOwnsDeliveryUntilTheLookupFinishes() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let access = AccountAccess(
        read: { _, _ in Credential(token: "fixture") },
        transport: Transport { request in
            #expect(request.httpMethod == "GET")
            switch request.url?.lastPathComponent {
            case "profile": return Data(#"{"emailAddress":"support@studio.example","historyId":"1"}"#.utf8)
            case "history": return Data(#"{"historyId":"1"}"#.utf8)
            case "threads", "messages", "labels": return Data("{}".utf8)
            default: throw Problem("Unexpected request")
            }
        })
    let model = Model(folder: folder, access: access)
    defer { model.stop() }
    let draft = newDraft(model)
    var attempt = try model.db.preparedForDelivery(draft)
    attempt.attempted = .now
    model.db.keep(attempt)
    model.checkSent(attempt)
    model.cancelPendingSend()
    model.discardDraft(attempt)
    #expect(model.delivery?.draftID == draft.id && model.posting == nil && model.pendingSend == nil)
    #expect(model.db.drafts == [attempt])
    #expect(throws: Problem.self) { try model.queueSend(draft, service: unexpectedService) }
    try await waitForSync(model)
    let checked = try #require(model.db.drafts.first)
    #expect(checked.missingFromSentAt != nil && model.delivery == nil && model.error == nil)
    #expect(!model.db.canQueue(draft))
    model.reviewAgain(checked)
    let editable = try checked.retryCopy()
    #expect(model.composing == editable && model.db.canQueue(editable))
    #expect(try model.store.load().drafts == [editable])
}

@Test @MainActor func failedInboxWriteDoesNotPublishOrQueueADraft() async throws {
    try await withInbox { model in
        let draft = newDraft(model)
        model.save()
        let first = try #require(model.db.items.first)
        model.db.items.append(first)  // Persistence rejects duplicate thread IDs.
        let generation = model.dbGeneration
        #expect(throws: Problem.self) { try model.queueSend(draft, service: unexpectedService) }
        #expect(model.dbGeneration == generation && model.db.drafts.isEmpty && model.delivery == nil)
        #expect(try model.store.load().drafts.isEmpty)
        model.db.items.removeLast()
    }
}
