import RocketCore

extension Model {
    func savedName(for email: String, account: String) -> String? {
        db.people.first { $0.email == email }?.name ?? photos.google[account]?.names[email]
    }

    func toName(for email: String, account: String, thread: Item?) -> String? {
        if let saved = savedName(for: email, account: account) {
            return Address.contactName(saved, for: email)
        }
        guard let thread, thread.mailAccount == account, !thread.sample else { return nil }
        return thread.authenticatedName(for: email)
    }

    func conversationName(for item: Item) -> String {
        item.conversationName { savedName(for: $0, account: item.mailAccount ?? "") }
    }

    func recentRecipients(from account: String) -> [String] {
        recentContacts(from: account).map(\.email)
    }

    func recentContacts(from account: String) -> [PhotoContact] {
        let items = recentIDs.compactMap(visibleItem) + Array(rows.prefix(40))
        return items.filter { $0.sample ? account.isEmpty : $0.mailAccount == account }.flatMap { item in
            item.posts.suffix(8).reversed().compactMap { post -> PhotoContact? in
                guard let mail = post.mail, mail.uncertainAudience != true else { return nil }
                if post.mine {
                    guard mail.to.count == 1, let email = mail.to.first else { return nil }
                    return PhotoContact(email: email, name: email)
                }
                return PhotoContact(email: mail.from, name: post.author.singleLine)
            }
        }
    }
}

extension Item {
    func excerpt(last: Post?, team: [Identity]) -> String {
        guard usesTimeline, let last else { return preview }
        let body = last.readableText.singleLine.fallback(
            last.mail?.visibleAttachments.map(\.name).joined(separator: ", ") ?? "")
        guard !body.isEmpty else { return "" }
        let conversation = Conversation(item: self, linked: [], team: team)
        if conversation.internalPost(last), !conversation.internalOnly {
            return "Team · " + (last.mine ? "You" : last.author) + ": " + body
        }
        if last.mine { return "You: " + body }
        return last.author == sender ? body : last.author + ": " + body
    }
}
