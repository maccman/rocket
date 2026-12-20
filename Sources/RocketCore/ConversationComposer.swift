import Foundation

/// An addressed draft never silently follows a changed team list or a new message.
package struct ConversationRecipients: Codable, Sendable, Equatable {
    package let to: [String]
    package let cc: [String]
    package let bcc: [String]
    package let senderOnly: Bool
    /// External addresses explicitly chosen for this draft, independent of the reply envelope.
    package var added: [String]?
    /// The unedited envelope we started from. Absent on legacy and automatic replies.
    package var original: ReplyFields?

    package var fields: ReplyFields { ReplyFields(to: to, cc: cc, bcc: bcc) }
}

extension Item {
    package mutating func setRecipients(_ recipients: ConversationRecipients?, for mode: Audience) {
        var saved = draftRecipients ?? [:]
        saved[mode.key] = recipients
        draftRecipients = saved.isEmpty ? nil : saved
    }
}

extension Conversation {
    /// Forward a single external email. Never quote the merged timeline, notes or drafts.
    package var forwardableEmail: Post? {
        guard case .gmail = item.destination, !account.isEmpty,
            item.posts.allSatisfy({ $0.mail?.teamReference == nil })
        else { return nil }
        let team = teamAddresses.union([account])
        let latest = item.posts.lazy.filter { post in
            guard let mail = post.mail else { return false }
            return !mail.participants.isSubset(of: team)
        }.max { $0.date < $1.date }
        guard let mail = latest?.mail, mail.uncertainAudience != true, !mail.from.isEmpty else { return nil }
        return latest
    }

    package func forwardDraft() -> MailDraft? {
        guard let post = forwardableEmail, let mail = post.mail else { return nil }
        var draft = MailDraft()
        draft.from = account
        let subject = (post.subject ?? item.title).singleLine
        draft.subject = subject.lowercased().hasPrefix("fwd:") ? subject : "Fwd: " + subject
        draft.text = """


            ---------- Forwarded message ---------
            From: \(mail.from)
            Date: \(post.date.formatted())
            Subject: \(subject)

            \(post.messageText)
            """
        return draft
    }

    /// Use the newest incoming external message, even if we replied or discussed it
    /// since. Never skip over an ambiguous sender to address a different person.
    package var latestReply: Audience? {
        guard
            let origin = item.posts.reversed().lazy.filter({ !$0.mine && !internalPost($0) }).max(by: {
                $0.date < $1.date
            })
        else { return nil }
        let mode = Audience.customer(postID: origin.id)
        return customer(for: mode) == nil ? nil : mode
    }

    package var externalDraft: Audience? {
        guard item.hasConversationDraft else { return nil }
        for post in item.posts.reversed() {
            for mode in [Audience.followUp(postID: post.id), .external(postID: post.id)] {
                if item.hasDraft(for: mode) { return mode }
            }
        }
        return nil
    }

    package var replyAudience: Audience? {
        if let externalDraft { return externalDraft }
        if let latestReply { return latestReply }
        // With no incoming email, continue from our last sent envelope. Never
        // fall back to an older address if the newest one can't be verified.
        guard let last = item.posts.last(where: { !internalPost($0) }), last.mine else { return nil }
        let mode = Audience.followUp(postID: last.id)
        return recipients(for: mode) == nil ? nil : mode
    }

    package var defaultAudience: Audience? {
        if let externalDraft { return externalDraft }
        if !members.isEmpty, let last = posts.last, internalPost(last) { return .team }
        return replyAudience ?? (members.isEmpty ? nil : .team)
    }

    package func recipients(for mode: Audience, senderOnly: Bool = false, adding: [String]? = nil)
        -> ConversationRecipients?
    {
        let added = adding ?? item.draftRecipients?[mode.key]?.added ?? []
        guard Set(added).count == added.count, !added.contains(account),
            added.allSatisfy({ (try? Address.email($0)) == $0 && !teamAddresses.contains($0) })
        else { return nil }
        switch mode {
        case .team:
            return ConversationRecipients(to: teamRecipients, cc: [], bcc: [], senderOnly: false)
        case .customer(let id):
            guard let sender = customer(for: mode),
                let mail = item.posts.first(where: { $0.id == id })?.mail,
                mail.replyTo == [sender], mail.uncertainAudience != true, MailDraft.validID(mail.messageID)
            else { return nil }
            if senderOnly {
                return ConversationRecipients(to: [sender], cc: [], bcc: [], senderOnly: true)
            }
            guard let copies = copies(for: mode, adding: added) else { return nil }
            return ConversationRecipients(
                to: [sender], cc: copies.cc, bcc: copies.bcc, senderOnly: false,
                added: added.isEmpty ? nil : added)
        case .followUp(let id), .external(let id):
            // Never use a linked private discussion as a public email parent.
            guard item.posts.allSatisfy({ $0.mail?.teamReference == nil }),
                let origin = item.posts.first(where: { $0.id == id }), let mail = origin.mail,
                mail.uncertainAudience != true, MailDraft.validID(mail.messageID),
                mail.replyTo == [mail.from], !origin.mine || mail.from == account
            else { return nil }
            if case .followUp = mode {
                guard origin.mine, !internalPost(origin) else { return nil }
                var seen = teamAddresses.union([account])
                let targets = mail.to.filter { seen.insert($0).inserted }
                guard !targets.isEmpty, let copies = copies(of: mail, to: targets, adding: added) else { return nil }
                return ConversationRecipients(
                    to: targets, cc: copies.cc, bcc: copies.bcc, senderOnly: false,
                    added: added.isEmpty ? nil : added)
            }
            // A Team conversion addresses only the people explicitly chosen.
            // Older versions also used this mode for follow-ups after a Team conversion.
            var targets = added
            if targets.isEmpty, origin.mine, !internalPost(origin) {
                targets = mail.to.filter { $0 != account && !teamAddresses.contains($0) }
            }
            guard !targets.isEmpty, let copies = copies(to: targets, cc: []) else { return nil }
            return ConversationRecipients(
                to: targets, cc: copies.cc, bcc: copies.bcc, senderOnly: false,
                added: added.isEmpty ? nil : added)
        }
    }

    package func displayedRecipients(for mode: Audience) -> ConversationRecipients? {
        item.draftRecipients?[mode.key] ?? recipients(for: mode)
    }

    package func recipientsChanged(for mode: Audience) -> Bool {
        guard let saved = item.draftRecipients?[mode.key] else { return false }
        return saved != verifiedRecipients(for: mode)
    }

    func verifiedRecipients(for mode: Audience) -> ConversationRecipients? {
        let saved = item.draftRecipients?[mode.key]
        if let saved, saved.original != nil {
            return try? editedReply(saved.fields, for: mode)
        }
        return recipients(for: mode, senderOnly: saved?.senderOnly == true)
    }
}

/// One selection per open conversation. Remember an explicitly targeted email
/// across visits to Team, without moving text between message IDs.
package struct ComposerSelection {
    private var choice: Audience?
    private var previousReply: Audience?

    package init() {}

    private func resolved(_ mode: Audience?, in conversation: Conversation) -> Audience? {
        // After sending, follow the new message instead of replying to the first
        // one again. Keep an in-progress follow-up pinned to its original audience.
        if case .followUp = mode, let mode, !conversation.item.hasDraft(for: mode) {
            return conversation.replyAudience
        }
        if case .external = mode, let mode, conversation.displayedRecipients(for: mode) == nil { return nil }
        return mode
    }

    package func current(in conversation: Conversation) -> Audience? {
        resolved(choice, in: conversation) ?? conversation.defaultAudience
    }

    package func reply(in conversation: Conversation) -> Audience? {
        resolved(previousReply, in: conversation) ?? conversation.replyAudience
    }

    package mutating func select(_ mode: Audience) {
        choice = mode
        if mode != .team { previousReply = mode }
    }
}

extension Inbox {
    /// A reply saved before Reply All shipped must never gain outside recipients on upgrade.
    package mutating func protectExistingReplyDrafts() {
        let pending = items.indices.filter {
            items[$0].hasConversationDraft && !items[$0].sample && items[$0].usesTimeline
        }
        guard !pending.isEmpty else { return }
        let members = team
        let index = ConversationIndex(items: items, team: members)
        let teammates = Set(members.map(\.email))
        for i in pending {
            let root = items[i]
            let c = Conversation(item: root, linked: index.discussions[root.id] ?? [], team: members)
            for post in root.posts {
                let mode = Audience.customer(postID: post.id)
                guard root.draftRecipients?[mode.key] == nil, root.hasDraft(for: mode),
                    let list = c.recipients(for: mode)
                else { continue }
                let existing = Set(list.cc).isSubset(of: teammates) ? list : c.recipients(for: mode, senderOnly: true)
                items[i].setRecipients(existing, for: mode)
            }
            if root.draftRecipients?[Audience.team.key] == nil, root.hasDraft(for: .team) {
                items[i].setRecipients(c.recipients(for: .team), for: .team)
            }
        }
    }
}
