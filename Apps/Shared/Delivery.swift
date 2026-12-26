import Foundation
import RocketCore

struct PendingSend: Identifiable {
    let id = UUID()
    let outgoing: OutgoingMessage
    var message: MailDraft { outgoing.message }
    let sample: Bool
    let deadline: SuspendingClock.Instant
    let job: Task<Void, Never>

    var notice: ActionNotice {
        let text = sample ? "Send simulated" : "Message sent"
        let symbol = message.intent?.audience == .team ? "lock.fill" : "paperplane.fill"
        return ActionNotice(
            id: id, text: outgoing.archive ? text + " · Archiving" : text, symbol: symbol, undo: nil)
    }
}

/// A Sent lookup and a send must never run concurrently. Only the queued
/// phase can be undone, and only the sending phase can reconcile with sync.
enum MailDelivery {
    case queued(PendingSend)
    case sending(OutgoingMessage)
    case checkingSent(UUID)

    var outgoing: OutgoingMessage? {
        switch self {
        case .queued(let pending): pending.outgoing
        case .sending(let outgoing): outgoing
        case .checkingSent: nil
        }
    }

    var draftID: UUID {
        switch self {
        case .queued(let pending): pending.message.id
        case .sending(let outgoing): outgoing.message.id
        case .checkingSent(let id): id
        }
    }
}

extension Model {
    var pendingSend: PendingSend? {
        guard case .queued(let pending) = delivery else { return nil }
        return pending
    }

    var delivering: OutgoingMessage? {
        guard case .sending(let outgoing) = delivery else { return nil }
        return outgoing
    }

    var posting: UUID? { delivery?.outgoing?.message.id }

    // Only the editable draft survives a restart. Never persist a scheduled send.
    func queueSend(
        _ draft: MailDraft, archive: Bool = false, delay: Duration = .seconds(5),
        service: (@MainActor () async throws -> Service)? = nil
    ) throws {
        guard delivery == nil else { throw Problem("Wait for the current delivery to finish.") }
        guard writable else { throw Problem("Save the draft and connect Gmail in Settings to send mail.") }
        let sample = draft.intent.flatMap { lookup($0.root) }?.sample == true
        let message = sample ? draft : try db.preparedForDelivery(draft)
        try checkDelivery(message)
        let outgoing = try makeOutgoing(message, archive: archive)
        if draft.intent == nil {
            try persistChanges { $0.keep(draft) }
        } else {
            // Inline replies are already stored on the conversation.
            try writer.save(db)
        }

        let deadline = SuspendingClock.now.advanced(by: delay)
        #if os(iOS)
            let lifetime = sample ? nil : BackgroundLifetime()
        #endif
        let job = Task { [weak self] in
            #if os(iOS)
                defer { lifetime?.finish() }
            #endif
            do { try await Task.sleep(until: deadline, clock: .suspending) } catch { return }
            guard let self, !Task.isCancelled else { return }
            do {
                if sample {
                    self.delivery = nil
                    try self.simulate(outgoing)
                } else {
                    self.delivery = .sending(outgoing)
                    defer { self.delivery = nil }
                    try await self.sendReviewed(draft, outgoing: outgoing, service: service)
                }
            } catch { self.error = "Message not sent. \(error.localizedDescription)" }
        }
        let pending = PendingSend(outgoing: outgoing, sample: sample, deadline: deadline, job: job)
        delivery = .queued(pending)
        #if os(iOS)
            lifetime?.begin(name: "Finish Gmail delivery") { [weak self, id = pending.id] in
                if self?.pendingSend?.id == id {
                    self?.cancelPendingSend()
                    self?.error = "Send interrupted. Your draft is saved."
                } else {
                    // A request in flight already has a durable record. Reconcile with Sent before retrying.
                    job.cancel()
                }
            }
        #endif
    }

    private func makeOutgoing(_ message: MailDraft, archive: Bool) throws -> OutgoingMessage {
        let post = try message.outgoingPost()
        let threadID = db.threadID(for: message)
        let thread = threadID.flatMap(lookup)
        // Freeze display names at Send, before the Undo countdown or a contact refresh.
        var toNames = [String: String]()
        for email in post.mail?.to ?? [] {
            toNames[email] = toName(for: email, account: message.from, thread: thread)
        }
        try message.validateForSending()
        return OutgoingMessage(
            message: message, post: post, toNames: toNames, threadID: threadID, archive: archive,
            replyRecipients: message.intent.flatMap { intent in
                lookup(intent.root).flatMap { db.conversation(for: $0).displayedRecipients(for: intent.audience) }
            })
    }

    private func simulate(_ outgoing: OutgoingMessage) throws {
        let message = outgoing.message
        guard let index = db.items.firstIndex(where: { $0.id == message.intent?.root }) else {
            throw Problem("Sample no longer available.")
        }
        try db.items[index].simulate(message)
        continueWriting(after: outgoing, in: db.items[index].id)
        if outgoing.archive { archiveSent(db.items[index]) }
        save()
    }

    private func sendReviewed(
        _ draft: MailDraft, outgoing: OutgoingMessage, service: (@MainActor () async throws -> Service)?
    ) async throws {
        // The draft, contacts, or reply target can change at every suspension point.
        let message = outgoing.message
        try validateSend(draft, message: message)
        guard let owner = db.mailbox(for: message.from) else { throw Problem("Account disconnected.") }
        let gmail: Service
        if let service {
            gmail = try await service()
        } else {
            gmail = try await access.service(for: owner.id)
        }
        try validateSend(draft, message: message)
        let sender = try await gmail.mailSender(account: message.from, profile: photos.google[message.from]?.profile)
        try Task.checkCancellation()
        try validateSend(draft, message: message)
        try await deliver(outgoing, senderName: sender.name, with: gmail)
    }

    func cancelPendingSend() {
        guard let pendingSend else { return }
        pendingSend.job.cancel()
        delivery = nil
    }

    func undoSend(_ id: UUID) {
        guard let pending = pendingSend, pending.id == id else { return }
        cancelPendingSend()
        // The toolbar can still be reached after opening another draft.
        if let composing, composing.id != pending.message.id {
            db.keep(composing)
            self.composing = nil
        }
        if db.drafts.contains(where: { $0.id == pending.outgoing.nextDraftID }) {
            notify("Next message saved in \(Page.drafts.rawValue)")
        }
        if let intent = pending.message.intent {
            if route.thread != intent.root { open(intent.root) }
            focusCompose = ComposeFocus(thread: intent.root, audience: intent.audience)
        } else if composing == nil {
            composing = db.drafts.first { $0.id == pending.message.id && $0.attempted == nil }
        }
    }

    private func checkDelivery(_ message: MailDraft) throws {
        guard db.canQueue(message) else { throw Problem("Check the pending delivery in \(Page.drafts.rawValue).") }
    }

    private func validateSend(_ draft: MailDraft, message: MailDraft) throws {
        try checkDelivery(message)
        guard writable, draft.intent != nil || db.drafts.contains(draft), try db.preparedForDelivery(draft) == message
        else {
            throw Problem("The draft or recipients changed. Check the draft before sending again.")
        }
    }

    // Once the attempt is on disk, a failed request might still have reached Gmail.
    private func deliver(_ outgoing: OutgoingMessage, senderName: String?, with service: Service) async throws {
        let message = outgoing.message
        var frozen = message
        frozen.attempted = .now
        frozen.archiveAfterSend = outgoing.archive ? true : nil
        try persistChanges { $0.keep(frozen) }
        do {
            let sent = try await service.deliver(frozen, senderName: senderName, toNames: outgoing.toNames)
            frozen.accepted = sent.id
            if db.drafts.contains(where: { $0.id == message.id }) { db.keep(frozen) }
            save()
            if let remote = try await service.thread(sent.thread, account: frozen.from),
                let owner = db.mailbox(for: frozen.from)
            {
                let item = owner.localItem(remote)
                let latest = mergeSentCopy(item, of: frozen)
                if message.intent == nil, let delivering, latest {
                    continueWriting(after: delivering, in: item.id)
                }
                if !outgoing.archive, previewSendID == message.id, let sent = visibleItem(item.id) {
                    openFromLookup(sent)
                    focusComposer(for: sent, team: false)
                }
            }
            save()
            if let delivering, db.drafts.contains(where: { $0.id == delivering.nextDraftID }) {
                notify("Next message saved in \(Page.drafts.rawValue)")
            } else if outgoing.archive {
                if delivering?.reconciled != true { notify("Sent with Gmail · Archive pending sync") }
            }
        } catch {
            self.error =
                frozen.accepted == nil
                ? "Delivery unconfirmed. Check Sent in \(Page.drafts.rawValue) before retrying.\n\(error.localizedDescription)"
                : "Gmail accepted your message. Sync to see it in Sent."
        }
    }
}
