import Foundation
import RocketCore

extension Model {
    func discardNewMessage(_ id: UUID) {
        guard let draft = newMessage, draft.id == id, !composeImport.busy, delivery?.draftID != id else { return }
        leaveNewMessage()
        // The editor can be ahead of autosave. Remove the saved copy by ID and keep the latest edits for Undo.
        discardDraft(draft, at: db.drafts.firstIndex { $0.id == id })
    }

    func discardDraft(_ draft: MailDraft) {
        guard delivery?.draftID != draft.id, let position = db.drafts.firstIndex(of: draft) else { return }
        discardDraft(draft, at: position)
    }

    private func discardDraft(_ draft: MailDraft, at position: Int?) {
        if let intent = draft.intent {
            edit(intent.root) { $0.clearReply(matching: draft) }
        }
        if let position { db.outbox?.remove(at: position) }
        save()
        // Submitted delivery records must never be revived as editable drafts.
        guard !draft.isEmpty, draft.intent == nil, draft.attempted == nil, draft.accepted == nil else { return }
        let undo = Reversal(route: route, selection: selection) { model in
            guard model.db.restoreDiscarded(draft, at: position ?? 0) else {
                model.notify("A draft already exists for this conversation.")
                return false
            }
            model.save()
            return true
        }
        notify("Draft discarded", undo: undo)
    }

    func reviewAgain(_ draft: MailDraft) {
        guard delivery == nil, let connection = db.mailbox(for: draft.from)?.id, !syncing.contains(connection)
        else {
            error = "Delivery changed. Check Sent again."
            return
        }
        do {
            let editable = try persistChanges { try $0.reopenForReview(draft) }
            if let root = draft.intent?.root { open(root) } else { composing = editable }
        } catch { self.error = error.localizedDescription }
    }

    func checkSent(_ draft: MailDraft) {
        guard delivery == nil, draft.attempted != nil, let owner = db.mailbox(for: draft.from),
            db.drafts.contains(draft)
        else { return }
        let connection = owner.id
        guard !syncing.contains(connection) else {
            error = "Wait for Gmail sync to finish, then check Sent."
            return
        }
        delivery = .checkingSent(draft.id)
        syncing.insert(connection)
        Task {
            defer {
                delivery = nil
                syncing.remove(connection)
                startGmailArchives(connection)
            }
            do {
                let service = try await access.service(for: connection)
                let batch = try await collectMail(owner, using: service)
                integrate(batch)
                if db.drafts.contains(where: { $0.id == draft.id }), let remote = try await service.lookup(draft) {
                    mergeSentCopy(owner.localItem(remote), of: draft)
                }
                if db.drafts.contains(where: { $0.id == draft.id }) {
                    guard draft.accepted == nil else {
                        throw Problem("Gmail confirmed sending. Open Sent in Gmail to verify delivery.")
                    }
                    var checked = draft
                    checked.missingFromSentAt = .now
                    db.keep(checked)
                    notify("No match yet. Gmail may still be indexing the message.")
                } else {
                    notify("Found in Sent")
                }
                save()
            } catch { self.error = error.localizedDescription }
        }
    }
}
