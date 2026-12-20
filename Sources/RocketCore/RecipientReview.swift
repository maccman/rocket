import Foundation

/// Preview conversation-wide team changes independently of per-reply address edits.
package struct ReplyRecipientReview {
    private let mode: Audience
    private var edited = false
    package private(set) var selected: Set<String>
    package var senderOnly: Bool

    package init(in conversation: Conversation, for mode: Audience) {
        self.mode = mode
        let copies = conversation.recipients(for: mode).map { $0.cc + $0.bcc } ?? []
        let emails = mode == .team ? conversation.teamRecipients : copies
        selected = Set(emails).intersection(conversation.members.map(\.email))
        senderOnly = conversation.displayedRecipients(for: mode)?.senderOnly == true
    }

    package mutating func include(_ email: String, _ include: Bool) {
        edited = true
        if include { selected.insert(email) } else { selected.remove(email) }
    }

    private func applyTeam(to item: inout Item) {
        if edited && !senderOnly { item.teamTo = selected.sorted() }
    }

    private func candidate(in conversation: Conversation) -> Conversation {
        guard edited && !senderOnly else { return conversation }
        var item = conversation.item
        applyTeam(to: &item)
        return Conversation(item: item, linked: conversation.linked, team: conversation.members)
    }

    package func preview(in conversation: Conversation) -> (
        all: ConversationRecipients?, proposed: ConversationRecipients?
    ) {
        let candidate = candidate(in: conversation)
        let all = candidate.recipients(for: mode)
        return (all, senderOnly ? candidate.recipients(for: mode, senderOnly: true) : all)
    }

    package func apply(_ proposed: ConversationRecipients, to item: inout Item) {
        applyTeam(to: &item)
        // Sender Only must survive an empty draft. Otherwise let a blank
        // composer follow the current envelope until the user starts typing.
        let keep = senderOnly || item.hasDraft(for: mode)
        item.setRecipients(keep ? proposed : nil, for: mode)
    }
}

/// Address fields can be incomplete while editing. Keep invalid input distinct
/// from an empty Cc and never discard valid recipients from the other field.
package struct DraftAddresses {
    package let to: [String]?
    package let cc: [String]?
    package var all: [String] { (to ?? []) + (cc ?? []) }

    package init(to: String, cc: String, people: [Identity]) {
        self.to = try? Address.resolve(to, people: people)
        self.cc = try? Address.resolve(cc, people: people)
    }
}
