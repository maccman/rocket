import Foundation

extension Inbox {
    /// Match visible addresses, never display names, quoted text, or a Reply-To.
    /// Linked discussions open at their parent, just like they do in the inbox.
    @concurrent package func recentConversations(with email: String, index: ConversationIndex) async -> [String] {
        func involvesContact(_ item: Item) -> Bool {
            item.posts.contains { post in
                guard let mail = post.mail, mail.uncertainAudience != true,
                    post.mine || mail.authenticated == true
                else { return false }
                return mail.from == email || mail.to.contains(email) || mail.cc.contains(email)
            }
        }

        let matches = filtered(newest: true, index: index) { item in
            guard !Task.isCancelled, !item.sample, item.source == .gmail else { return false }
            return involvesContact(item) || index.discussions[item.id]?.contains(where: involvesContact) == true
        }
        return matches.prefix(3).map(\.id)
    }
}
