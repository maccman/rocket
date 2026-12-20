import Foundation

package struct ReplyStyle {
    package let preferences: String
    package let examples: [String]
}

extension Inbox {
    /// A thread's latest sender can differ from the recipient of any earlier reply.
    /// Check each sent envelope against the actual customer we're replying to.
    package func replyStyle(for conversation: Conversation) -> ReplyStyle {
        let voice = preferences.voice.trimmed
        guard preferences.learnVoice, !conversation.item.sample, conversation.item.usesTimeline,
            let target = conversation.latestReply, let customer = conversation.customer(for: target),
            let box = mailbox(for: conversation.account)
        else { return ReplyStyle(preferences: voice, examples: []) }

        let mailboxPrefix = box.threadID("")
        var candidates = [Post]()
        for thread in items where thread.source == .gmail && thread.mailAccount == box.email {
            guard case .gmail(let id, _, _, _) = thread.destination, thread.id == mailboxPrefix + id,
                thread.historyOnly != true
            else { continue }
            for post in thread.posts where post.mine {
                guard let mail = post.mail, mail.from == box.email, mail.to == [customer], mail.cc.isEmpty,
                    mail.references.contains(where: MailDraft.validID), mail.teamReference == nil,
                    mail.uncertainAudience != true, mail.hasPasscodeHeader != true,
                    !MailRoute.accessCode.matches(post.subject ?? thread.title)
                else { continue }
                candidates.append(post)
            }
        }
        candidates.sort { $0.date > $1.date }
        let examples = candidates.lazy.compactMap { post -> String? in
            let text = post.readableText.trimmed
            guard !text.isEmpty, !text.hasPrefix(">"), ForwardedEmail(text) == nil,
                !MailRoute.accessCode.matches(text)
            else { return nil }
            return String(text.prefix(500))
        }.prefix(3)
        return ReplyStyle(preferences: voice, examples: Array(examples))
    }
}

/// An agent proposes text. It cannot change an audience, write into the user's drafts, or send.
/// Any change to the reviewed conversation or recipients retires the offer.
package struct ReplyProposal: Codable, Equatable, Sendable {
    package let author: String
    package let text: String
    package let audience: Audience
    package let recipients: ConversationRecipients
    private let root: String
    private let revision: String
    private let account: String
    private let discussions: [String: String]

    package init?(in conversation: Conversation, author: String, text: String) {
        guard let target = conversation.suggestionTarget, !text.trimmed.isEmpty, text.utf8.count <= 1_000_000
        else { return nil }
        self.author = author
        self.text = text.trimmed
        audience = target.audience
        recipients = target.recipients
        root = conversation.item.id
        account = conversation.account
        revision = conversation.item.revision
        discussions = Dictionary(uniqueKeysWithValues: conversation.linked.map { ($0.id, $0.revision) })
    }

    package func matches(_ conversation: Conversation) -> Bool {
        Self(in: conversation, author: author, text: text) == self
    }
}

extension Conversation {
    /// Keep the composer's incoming reply target even when we've since written to that person.
    fileprivate var suggestionTarget: (audience: Audience, customer: String, recipients: ConversationRecipients)? {
        guard let target = latestReply, let customer = customer(for: target), replyOwner == nil,
            !item.hasDraft(for: target), let list = displayedRecipients(for: target), list.original == nil,
            !recipientsChanged(for: target)
        else { return nil }
        if let last = item.posts.last(where: { !internalPost($0) }), last.mine {
            // Don't resume an older exchange or restore people omitted from the sent message.
            guard let mail = last.mail, mail.hasPasscodeHeader != true,
                let sent = recipients(for: .followUp(postID: last.id)), sent.to.contains(customer),
                Set(list.cc).isSubset(of: mail.participants)
            else { return nil }
        }
        return (target, customer, list)
    }

    package var suggestion: ReplyProposal? {
        guard let proposal = item.replyProposal, proposal.matches(self) else { return nil }
        return proposal
    }

    /// Never send linked discussions, internal messages, notes or drafts as prompt context.
    package var replyContext: Item? {
        guard let target = suggestionTarget else { return nil }
        var context = item
        context.posts = visible(to: target.customer)
        context.notes = []
        context.tags = nil
        context.agentUpdates = nil
        context.draft = ""
        context.conversationDrafts = nil
        context.conversationFiles = nil
        context.replyProposal = nil
        return context
    }
}
