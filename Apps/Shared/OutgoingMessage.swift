import RocketCore
import SwiftUI

/// Render the reviewed message without changing the thread used for delivery checks.
struct OutgoingMessage {
    let message: MailDraft
    let post: Post
    let toNames: [String: String]
    let threadID: String?
    let archive: Bool
    let nextDraftID = UUID()
    let replyRecipients: ConversationRecipients?
    var reconciled = false

    func belongs(to item: Item?) -> Bool {
        guard let item, item.source == .gmail, item.mailAccount == message.from
        else { return false }
        // Team mail may use a different Gmail thread, or start a new one.
        if let intent = message.intent { return intent.root == item.id }
        return item.id == threadID
    }

    var recipientTitle: String {
        let names = post.mail?.to.map { toNames[$0] ?? $0 }.joined(separator: ", ")
        return includingCopies(names ?? message.to)
    }

    var recipients: String { includingCopies(message.to) }

    private func includingCopies(_ to: String) -> String {
        var addresses = to
        if !message.cc.isEmpty { addresses += " · Cc " + message.cc }
        if !message.bcc.isEmpty { addresses += " · Bcc " + message.bcc.joined(separator: ", ") }
        return addresses
    }
}

extension Model {
    var visibleDrafts: [MailDraft] {
        let next = delivery?.outgoing?.nextDraftID
        let email = route.filters.mailAccount
        return db.drafts.filter { $0.id != next && (email == nil || $0.from == email) }
    }

    func outgoing(in item: Item) -> OutgoingMessage? {
        guard let outgoing = delivery?.outgoing, !outgoing.reconciled, outgoing.belongs(to: item)
        else { return nil }
        return outgoing
    }

    // Keep typing separate from the exact draft revalidated at delivery. Undo, failure or
    // a restart leaves this as an unaddressed draft, never part of the earlier message.
    func nextMessage(after outgoing: OutgoingMessage) -> Binding<String> {
        Binding(
            get: { self.db.drafts.first { $0.id == outgoing.nextDraftID }?.text ?? "" },
            set: { text in
                self.updateNextMessage(after: outgoing) { $0.text = text }
            })
    }

    func nextFiles(after outgoing: OutgoingMessage) -> [MailFile] {
        db.drafts.first { $0.id == outgoing.nextDraftID }?.files ?? []
    }

    func updateNextMessage(after outgoing: OutgoingMessage, change: (inout MailDraft) -> Void) {
        guard let current = delivery?.outgoing, current.nextDraftID == outgoing.nextDraftID,
            !current.reconciled || firstMessage?.nextDraftID == outgoing.nextDraftID
        else { return }
        var draft = db.drafts.first { $0.id == outgoing.nextDraftID } ?? MailDraft()
        draft.id = outgoing.nextDraftID
        draft.from = outgoing.message.from
        change(&draft)
        db.keep(draft)
    }

    // Reattach only to a verified audience. A different or occupied draft stays untouched.
    func continueWriting(after outgoing: OutgoingMessage, in id: String) {
        guard let next = db.drafts.first(where: { $0.id == outgoing.nextDraftID }),
            let root = lookup(id), root.mailAccount == outgoing.message.from
        else { return }
        let conversation = db.conversation(for: root)
        guard let mode = outgoing.message.intent?.audience ?? conversation.defaultAudience,
            !root.hasDraft(for: mode), !conversation.recipientsChanged(for: mode),
            let recipients = outgoing.replyRecipients ?? conversation.displayedRecipients(for: mode),
            recipients.to == outgoing.post.mail?.to, recipients.cc == outgoing.post.mail?.cc,
            recipients.bcc == outgoing.message.bcc
        else { return }
        if let saved = root.draftRecipients?[mode.key], saved != recipients { return }
        edit(id) { $0.write(next.text, for: mode, recipients: recipients, files: next.files) }
        db.outbox?.removeAll { $0.id == next.id }
    }
}
