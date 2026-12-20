import RocketCore
import SwiftUI

/// The envelope and suggestion shown for one audience. Recheck the model
/// before changing recipients or sending, even if SwiftUI hasn't redrawn yet.
@MainActor struct InlineReply {
    let model: Model
    let conversation: Conversation
    let mode: Audience
    let outgoing: OutgoingMessage?
    let recipients: ConversationRecipients?
    let proposal: ReplyProposal?
    let changed: Bool

    init(model: Model, conversation: Conversation, mode: Audience) {
        self.model = model
        self.conversation = conversation
        self.mode = mode
        outgoing = model.outgoing(in: conversation.item).flatMap { $0.message.intent?.audience == mode ? $0 : nil }
        recipients = outgoing?.replyRecipients ?? conversation.displayedRecipients(for: mode)
        proposal = conversation.suggestion.flatMap {
            $0.audience == mode && model.db.replyDraft(for: conversation.item) == nil ? $0 : nil
        }
        changed = conversation.recipientsChanged(for: mode)
    }

    private var item: Item { conversation.item }

    var pending: Bool {
        outgoing == nil
            && model.db.drafts.contains {
                $0.intent?.root == item.id && $0.intent?.audience == mode && $0.attempted != nil
            }
    }

    var needsReview: Bool { changed || (mode == .team && conversation.teamRecipients.isEmpty) }

    private var draftText: String {
        guard let current = model.lookup(item.id) else { return "" }
        // An asynchronous edit can outlive the suggestion it started from.
        if let proposal, current.replyProposal == proposal { return proposal.text }
        return current.text(for: mode)
    }

    var initialText: String {
        if let outgoing { return model.nextMessage(after: outgoing).wrappedValue }
        return draftText
    }

    func text(selection: Binding<ComposerSelection>) -> Binding<String> {
        if let outgoing { return model.nextMessage(after: outgoing) }
        return Binding(
            get: { draftText },
            set: { newValue in
                // AppKit can commit an unchanged field when focus moves between audiences.
                guard model.outgoing(in: item)?.message.intent?.audience != mode,
                    newValue != (proposal?.text ?? model.lookup(item.id)?.text(for: mode))
                else { return }
                selection.wrappedValue.select(mode)
                model.edit(item.id) { $0.write(newValue, for: mode, recipients: recipients) }
            })
    }

    var files: [MailFile] {
        if let outgoing { return model.nextFiles(after: outgoing) }
        return model.lookup(item.id)?.files(for: mode) ?? []
    }

    func updateFiles(_ files: [MailFile]) throws {
        guard let current = model.item, current.id == item.id, current.mailAccount == item.mailAccount,
            !pending
        else { throw Problem("The reply changed. Check the conversation and try again.") }
        if let outgoing {
            guard model.outgoing(in: current)?.nextDraftID == outgoing.nextDraftID else {
                throw Problem("Delivery finished. Add the files to your next reply.")
            }
            model.updateNextMessage(after: outgoing) { $0.files = files }
            return
        }
        let live = model.db.conversation(for: current)
        guard model.outgoing(in: current)?.message.intent?.audience != mode,
            let recipients, live.displayedRecipients(for: mode) == recipients
        else {
            throw Problem("The recipients changed. Check the conversation and try again.")
        }
        // Attaching to a visible suggestion adopts the text just like typing in it.
        let text = draftText
        model.edit(current.id) { $0.write(text, for: mode, recipients: recipients, files: files) }
    }

    private func editRecipients(
        _ change: (Conversation) throws -> (item: Item, mode: Audience)
    ) throws -> Audience {
        guard let current = model.lookup(item.id), current == item,
            model.outgoing(in: current)?.message.intent?.audience != mode
        else { throw Problem("The conversation changed. Check the recipients and try again.") }
        let result = try change(model.db.conversation(for: current))
        model.edit(current.id) { $0 = result.item }
        return result.mode
    }

    func apply(_ completion: MentionCompletion) throws -> Audience {
        guard completion.original == draftText else { throw Problem("The message changed. Try mentioning again.") }
        return try editRecipients { try $0.mentioning(completion.person, in: mode, text: completion.text) }
    }

    func remove(_ email: String) throws -> Audience {
        try editRecipients { try $0.removing(email, from: mode) }
    }

    /// Apply only the audience the user saw, including when restoring an undo snapshot.
    func address(_ next: ConversationRecipients, inferTeam: Bool = false) throws {
        guard !pending, let recipients else { throw Problem("Check the reply before editing recipients.") }
        _ = try editRecipients { live in
            guard live.displayedRecipients(for: mode) == recipients else {
                throw Problem("Recipients changed. Review the addresses again.")
            }
            var updated = live.item
            if mode == .team { updated.teamTo = inferTeam ? nil : next.to }
            updated.setRecipients(next, for: mode)
            let candidate = Conversation(item: updated, linked: live.linked, team: live.members)
            guard !candidate.recipientsChanged(for: mode),
                mode != .team || Set(next.to).isSubset(of: live.members.map(\.email))
            else { throw Problem("Recipients changed. Review the addresses again.") }
            // A blank Team composer follows the conversation until someone starts writing.
            if mode == .team, !updated.hasDraft(for: mode) { updated.setRecipients(nil, for: mode) }
            if let proposal, proposal.recipients != next {
                updated.write(proposal.text, for: mode, recipients: next)
            }
            return (updated, mode)
        }
    }

    enum Submission { case inactive, review, queued }

    func submit(selection: ComposerSelection, archive: Bool) throws -> Submission {
        guard outgoing == nil, !pending, let current = model.item, current.id == item.id else { return .inactive }
        let live = model.db.conversation(for: current)
        guard mode == selection.current(in: live) else { return .inactive }
        if needsReview || live.recipientsChanged(for: mode) || live.displayedRecipients(for: mode) != recipients
            || (mode == .team && live.teamRecipients.isEmpty)
        {
            return .review
        }
        if let proposal {
            try model.queueSuggestedReply(proposal, archive: archive)
        } else {
            try model.queueSend(live.draft(for: mode), archive: archive)
        }
        return .queued
    }
}
