import Foundation
import RocketCore

extension Model {
    // Delivery can finish while another conversation or a new draft is open.
    func archiveSent(_ sent: Item) {
        if route.thread == sent.id, composing == nil, firstMessage == nil, quickLookup == nil {
            move(sent, to: .closed, advance: true)
        } else {
            decisions.cancel(id: sent.id)
            edit(sent.id) { $0.move(to: .closed) }
        }
    }

    func send(_ item: Item, archive: Bool = false) {
        guard item.source == .gmail, !item.draft.trimmed.isEmpty else { return }
        guard let current = lookup(item.id),
            current.canSend(reviewed: item)
        else {
            error = "This thread changed. Review the current draft before sending."
            return
        }
        if !item.sample {
            do {
                guard db.replyDraft(for: current) == nil else {
                    throw Problem("Continue the saved reply in \(Page.drafts.rawValue).")
                }
                try queueSend(MailDraft(reply: current, from: current.mailAccount ?? "", all: true), archive: archive)
            } catch { self.error = error.localizedDescription }
            return
        }
        edit(item.id) {
            $0.posts.append(Post("You", item.draft, mine: true))
            $0.draft = ""
            $0.draftedBy = nil
            $0.bucket = .active
            $0.reason = "You replied last"
            $0.wake = nil
        }
        if archive, let sent = lookup(item.id) {
            archiveSent(sent)
        } else {
            notify("Sample reply saved locally")
        }
        save()
    }

    func forwardEmail(_ item: Item) {
        guard composing == nil, let current = visibleItem(item.id), current.revision == item.revision,
            let owner = db.mailbox(for: current.mailAccount)
        else {
            notify("Open an external email to forward it.")
            return
        }
        let conversation = Conversation(item: current, linked: [], team: db.team)
        guard let draft = conversation.forwardDraft(), let post = conversation.forwardableEmail else {
            notify("Open an external email to forward it.")
            return
        }
        composing = draft
        let files = post.mail?.visibleAttachments ?? []
        attachToMessage(
            files.map {
                .received(MailAttachment(account: owner.email, message: post.id, part: $0, connection: owner.id))
            })
    }

    #if os(macOS)
        /// Finder opens are normally attachments. Never turn a possible OAuth download into a draft during setup.
        func handleOpenURL(_ url: URL) {
            guard url.isFileURL else { return }
            if setupStep != nil || gmailSheet != nil {
                error =
                    url.pathExtension.lowercased() == "json"
                    ? "For Google OAuth credentials, choose the JSON file on the Gmail step or drop it there. Rocket hasn’t opened or attached this file."
                    : "Rocket can’t attach files during setup. Open your inbox, then open the file again to start a message."
                return
            }
            attachToMessage([.local(url)])
        }
    #endif

    /// A drop outside a reply starts unaddressed. An open draft always keeps its recipients.
    func attachToMessage(_ sources: [AttachmentSource]) {
        guard !sources.isEmpty else { return }
        if let firstMessage {
            composeImport.add(
                sources, store: attachments, files: { self.nextFiles(after: firstMessage) },
                commit: { files in
                    guard self.firstMessage?.nextDraftID == firstMessage.nextDraftID else {
                        throw Problem("Delivery finished. Add the files to your next reply.")
                    }
                    self.updateNextMessage(after: firstMessage) { $0.files = files }
                })
            return
        }
        if composing == nil { compose() }
        guard let id = composing?.id else { return }
        composeImport.add(
            sources, store: attachments, files: { self.composing?.files ?? [] },
            commit: { files in
                guard var current = self.composing, current.id == id else { throw CancellationError() }
                current.files = files
                self.composing = current
                self.db.keep(current)
            })
    }

    func compose(reply: Item? = nil, all: Bool = true, address: String = "") {
        quickLookup = nil
        do {
            var draft = MailDraft()
            draft.from = db.mailbox(for: route.filters.mailAccount)?.email ?? db.mailboxes.first?.email ?? ""
            draft.to = address
            if let reply {
                guard let owner = db.mailbox(for: reply.mailAccount) else { throw Problem("Account disconnected.") }
                draft = try MailDraft(reply: reply, from: owner.email, all: all)
                if let existing = db.replyDraft(for: reply) {
                    guard existing.attempted == nil, existing.id != posting else {
                        throw Problem("Check delivery in \(Page.drafts.rawValue) before replying again.")
                    }
                    // Never widen the audience of an existing draft when reopening it.
                    draft = existing
                }
            }
            composing = draft
        } catch { self.error = error.localizedDescription }
    }

    /// Accept only the text and audience the user just reviewed. Undo returns an editable reply.
    func queueSuggestedReply(_ proposal: ReplyProposal, archive: Bool = false) throws {
        guard let item, db.replyDraft(for: item) == nil, db.conversation(for: item).suggestion == proposal else {
            throw Problem("This suggestion changed. Review the latest message.")
        }
        edit(item.id) { $0.write(proposal.text, for: proposal.audience, recipients: proposal.recipients) }
        guard let updated = lookup(item.id) else { throw Problem("This conversation is no longer available.") }
        try queueSend(db.conversation(for: updated).draft(for: proposal.audience), archive: archive)
    }

    func act(_ action: RequestAction, on request: TrackedRequest, in item: Item) {
        do {
            guard let account = db.mailbox(for: item.mailAccount)?.email else {
                throw Problem("Connect the Gmail account that owns this request.")
            }
            let draft = try MailDraft(action: action, request: request, item: item, from: account)
            if let existing = db.drafts.first(where: {
                $0.from == draft.from && $0.requestRecord?.update == draft.record.update && $0.thread == draft.thread
            }) {
                guard existing.attempted == nil, existing.id != posting else {
                    throw Problem("Check the pending delivery in \(Page.drafts.rawValue).")
                }
                composing = existing
            } else {
                composing = draft
            }
        } catch { self.error = error.localizedDescription }
    }
}
