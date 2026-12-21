import Foundation

/// A customer reply names an actual received message. A team post never uses
/// that message as an email parent, even when it appears next to it onscreen.
package enum Audience: Codable, Hashable, Sendable {
    case team
    case customer(postID: String)
    /// Continue a conversation we started, using the recipients of a verified sent message.
    case followUp(postID: String)
    /// An explicitly addressed email started from Team, independent of any saved customer reply.
    case external(postID: String)

    package var key: String {
        switch self {
        case .team: "team"
        case .customer(let id): "customer-" + id
        case .followUp(let id): "follow-up-" + id
        case .external(let id): "external-" + id
        }
    }
}

package struct MailIntent: Codable, Equatable, Sendable {
    package let root: String
    package let revision: String
    package let audience: Audience
    package let teamReference: String?
    var linkedRevisions: [String: String]?
    // Kept only in the sender’s reviewed draft, never in team linkage or the public envelope.
    package let blindCopies: [String]?
    // Restore the same reviewed envelope even if an attachment-only reply needs recovery.
    var reviewedRecipients: ConversationRecipients?
}

package struct ReplyCopies: Equatable {
    package let cc: [String]
    package let bcc: [String]
}

extension Envelope {
    static func reference(_ messageID: String, matching tags: Set<String>? = nil) -> String? {
        guard messageID.utf8.count < 900 else { return nil }
        let hash = Data(messageID.utf8).sha256Hex
        guard tags?.contains(hash) != false, MailDraft.validID(messageID) else { return nil }
        return hash
    }
    var participants: Set<String> {
        Set([from] + to + cc)
    }
}

extension Item {
    package var hasConversationDraft: Bool {
        conversationDrafts?.values.contains(where: { !$0.trimmed.isEmpty }) == true
            || conversationFiles?.isEmpty == false
    }

    package func files(for audience: Audience) -> [MailFile] { conversationFiles?[audience.key] ?? [] }

    package func hasDraft(for audience: Audience) -> Bool {
        !text(for: audience).isEmpty || !files(for: audience).isEmpty
    }

    /// Editing text preserves the attachments and the reviewed envelope, even at zero characters.
    package mutating func write(
        _ value: String, for audience: Audience, recipients: ConversationRecipients? = nil, files: [MailFile]? = nil
    ) {
        if let files {
            var saved = conversationFiles ?? [:]
            saved[audience.key] = files.isEmpty ? nil : files
            conversationFiles = saved.isEmpty ? nil : saved
        }
        if replyProposal?.audience == audience { replyProposal = nil }
        if value.isEmpty && self.files(for: audience).isEmpty {
            // Erasing the text must not widen a manually addressed reply.
            let pinned = recipients?.senderOnly == true || recipients?.original != nil
            setRecipients(pinned ? recipients : nil, for: audience)
        } else if let recipients, draftRecipients?[audience.key] == nil {
            setRecipients(recipients, for: audience)
        }
        var drafts = conversationDrafts ?? [:]
        drafts[audience.key] = value.isEmpty ? nil : value
        conversationDrafts = drafts.isEmpty ? nil : drafts
    }
    package func text(for audience: Audience) -> String { conversationDrafts?[audience.key] ?? "" }

    package var usesTimeline: Bool {
        source == .gmail && mailAccount?.isEmpty == false && posts.contains { $0.mail != nil }
    }
}

extension Inbox {
    package var team: [Identity] {
        var seen = Set<String>()
        return people.filter {
            $0.isOnTeam(teammates) && seen.insert($0.email).inserted
        }
    }
    package func conversation(for item: Item) -> Conversation {
        let index = ConversationIndex(items: items, team: team)
        return Conversation(item: item, linked: index.discussions[item.id] ?? [], team: team)
    }

    /// Rebuild transport fields at confirmation time, including after credentials refresh.
    package func verifiedConversationDraft(_ draft: MailDraft) throws -> MailDraft {
        guard let intent = draft.intent, let root = items.first(where: { $0.id == intent.root }),
            !root.sample, let email = root.mailAccount, mailbox(for: email) != nil, draft.from == email,
            draft.attempted == nil, draft.accepted == nil
        else { throw Problem("Check the connected mailbox.") }
        let conversation = conversation(for: root)
        guard draft.hasContent, root.text(for: intent.audience) == draft.text else {
            throw Problem("The draft changed. Review the message again.")
        }
        let expected = try conversation.draft(for: intent.audience, id: draft.id)
        guard draft == expected else {
            throw Problem("The conversation or recipients changed. Review again before sending.")
        }
        return expected
    }
}

/// Only combine separate threads on an exact, unique Message-ID match within
/// this mailbox. A subject match or a sender-provided display name is insufficient.
package struct ConversationIndex {
    // A local edit can change a discussion's searchable text without changing its
    // Gmail revision. Reuse only the links, and always read the current discussions.
    private struct Transport: Equatable {
        let id: String
        let account: String
        let posts: [Post]
        let tagged: Bool
    }

    private var transport: [Transport] = []
    private let teamAddresses: Set<String>
    package private(set) var discussions = [String: [Item]]()
    package private(set) var parent = [String: String]()
    private var latestPost = [String: Post]()

    /// Update local fields only after the caller verified that posts, owners and links are unchanged.
    package mutating func refreshDiscussion(_ item: Item) {
        guard let root = parent[item.id],
            let i = discussions[root]?.firstIndex(where: { $0.id == item.id })
        else { return }
        discussions[root]?[i] = item
    }

    func latestDate(in item: Item) -> Date {
        max(item.date, latestPost[item.id]?.date ?? .distantPast)
    }

    package func latest(in item: Item) -> Post? {
        guard let last = latestPost[item.id], last.date > item.date else { return item.posts.last }
        return last
    }

    package init(items: [Item], team: [Identity], reusing previous: Self? = nil) {
        teamAddresses = Set(team.map(\.email))
        guard !teamAddresses.isEmpty else { return }
        var tagged: [Item] = []
        for item in items where !item.sample && item.usesTimeline {
            guard let account = item.mailAccount else { continue }
            let hasTag = item.posts.contains { $0.mail?.teamReference != nil }
            if hasTag { tagged.append(item) }
            transport.append(Transport(id: item.id, account: account, posts: item.posts, tagged: hasTag))
        }
        guard !tagged.isEmpty else {
            transport = []
            return
        }
        if let previous, teamAddresses == previous.teamAddresses, transport == previous.transport {
            parent = previous.parent
        } else {
            link(tagged)
        }
        for thread in tagged {
            guard let id = parent[thread.id] else { continue }
            discussions[id, default: []].append(thread)
            if let last = thread.posts.last, last.date > (latestPost[id]?.date ?? .distantPast) {
                latestPost[id] = last
            }
        }
    }

    private mutating func link(_ tagged: [Item]) {
        // Only validate and retain candidate owners for references actually present in team mail.
        let references = Set(tagged.flatMap { $0.posts.compactMap { $0.mail?.teamReference } })
        var owner = [String: Set<String>]()
        for item in transport where !item.tagged {
            let account = item.account
            let internalAddresses = teamAddresses.union([account])
            for post in item.posts {
                guard let mail = post.mail, let hash = Envelope.reference(mail.messageID, matching: references),
                    !mail.participants.isSubset(of: internalAddresses)
                else { continue }
                owner[account + hash, default: []].insert(item.id)
            }
        }
        for thread in tagged {
            let tags = Set(thread.posts.compactMap { $0.mail?.teamReference })
            guard let account = thread.mailAccount, tags.count == 1, let hash = tags.first,
                let matches = owner[account + hash], matches.count == 1, let id = matches.first,
                thread.posts.allSatisfy({ Conversation.internalPost($0, account: account, members: teamAddresses) })
            else { continue }
            parent[thread.id] = id
        }
    }
}

package struct Conversation {
    package let item: Item
    package let linked: [Item]
    package let members: [Identity]
    package let account: String
    let teamAddresses: Set<String>

    package init(item: Item, linked: [Item], team: [Identity]) {
        self.item = item
        self.linked = linked
        account = item.mailAccount ?? ""
        let directory = item.sample ? Samples.members : team
        members = directory.filter { $0.email != item.mailAccount && $0.kind != .group }
        teamAddresses = Set(members.map(\.email))
        posts = (item.posts + linked.flatMap(\.posts)).sorted { $0.date < $1.date }
    }

    package let posts: [Post]
    static func internalPost(_ post: Post, account: String, members: Set<String>) -> Bool {
        guard let mail = post.mail, mail.uncertainAudience != true, !mail.from.isEmpty,
            !mail.to.isEmpty, mail.participants.isSubset(of: members.union([account])),
            mail.participants.contains(account), mail.participants.count >= 2
        else { return false }
        return post.mine ? mail.from == account : mail.authenticated == true && members.contains(mail.from)
    }
    package func internalPost(_ post: Post) -> Bool {
        Self.internalPost(post, account: account, members: teamAddresses)
    }
    /// Adjacent messages can share their sender label only within the same discussion.
    package func groups(_ earlier: Post, with later: Post) -> Bool {
        guard let first = earlier.mail, let next = later.mail else { return false }
        return first.teamReference == next.teamReference && first.from == next.from
            && first.participants == next.participants
            && earlier.mine == later.mine && (0..<300).contains(later.date.timeIntervalSince(earlier.date))
            && first.attachments.isEmpty && next.attachments.isEmpty
            && Calendar.current.isDate(earlier.date, inSameDayAs: later.date)
            && internalPost(earlier) && internalPost(later)
            && ForwardedEmail.dividerRange(in: earlier.messageText) == nil
            && ForwardedEmail.dividerRange(in: later.messageText) == nil
    }

    package func contact(_ post: Post) -> Identity? {
        members.first { $0.email == post.mail?.from }
    }
    package static let ownershipNote = "I’ll reply to the customer."
    // An ordinary team-only message. A reply to/from the customer ends the claim.
    package var replyOwner: String? {
        for post in posts.reversed() {
            guard internalPost(post) else { break }
            if post.text.trimmed == Self.ownershipNote {
                return post.mine ? "You" : contact(post)?.name
            }
        }
        return nil
    }
    package var internalOnly: Bool { !item.posts.isEmpty && item.posts.allSatisfy(internalPost) }

    package var customers: [String] {
        guard item.posts.allSatisfy({ $0.mail?.teamReference == nil }) else { return [] }
        var seen = Set<String>()
        var result = [String]()
        for post in item.posts.reversed() {
            guard let mail = post.mail, mail.teamReference == nil, !internalPost(post) else { continue }
            for email in [mail.from] + mail.to + mail.cc
            where !email.isEmpty && email != account && !teamAddresses.contains(email) {
                if seen.insert(email).inserted { result.append(email) }
            }
        }
        return result
    }

    package func visible(to customer: String) -> [Post] {
        guard customers.contains(customer) else { return [] }
        // Never include local notes, unsent drafts or any linked team mail.
        return item.posts.filter {
            guard let mail = $0.mail, mail.teamReference == nil, !internalPost($0) else { return false }
            return mail.participants.contains(customer)
        }.sorted { $0.date < $1.date }
    }

    /// Only a selection or an established discussion carries across emails.
    package var teamCopies: [String] {
        if let chosen = item.teamTo { return Set(chosen).sorted() }
        let known = internalOnly ? item.posts : linked.flatMap(\.posts)
        guard let latest = known.max(by: { $0.date < $1.date }), let mail = latest.mail else { return [] }
        return mail.participants.intersection(teamAddresses).sorted()
    }

    /// Seed the first Team post from the latest email without widening replies to other messages.
    package var teamRecipients: [String] {
        let copies = teamCopies
        guard item.teamTo == nil, copies.isEmpty, let latest = posts.last, let mail = latest.mail,
            mail.teamReference == nil, mail.uncertainAudience != true
        else { return copies }
        var visible = Set(mail.to + mail.cc)
        guard latest.mine ? mail.from == account : visible.contains(account) else { return [] }
        // A visible co-recipient can be a teammate even when the sender is unverified.
        if mail.authenticated == true { visible.insert(mail.from) }
        return visible.intersection(teamAddresses).sorted()
    }

    package func customer(for audience: Audience) -> String? {
        guard case .customer(let id) = audience, let post = item.posts.first(where: { $0.id == id }),
            !post.mine, let mail = post.mail, mail.teamReference == nil,
            customers.contains(mail.from)
        else { return nil }
        return mail.from
    }

    /// Decide visibility per customer, never from an unrelated customer’s mail or a team-only post.
    /// An explicit selection (including an empty one) overrides the thread’s inferred participants.
    package func copies(for audience: Audience, adding: [String] = []) -> ReplyCopies? {
        guard let target = customer(for: audience), case .customer(let id) = audience,
            let original = item.posts.first(where: { $0.id == id })?.mail,
            original.replyTo == [target], original.uncertainAudience != true
        else { return nil }
        return copies(of: original, to: [target], adding: adding)
    }

    func copies(of original: Envelope, to targets: [String], adding: [String]) -> ReplyCopies? {
        var seen = teamAddresses.union(targets).union([account])
        let others = (original.to + original.cc + adding).filter { seen.insert($0).inserted }
        let inferred = item.teamTo == nil ? original.participants.intersection(teamAddresses) : []
        return copies(to: targets, cc: others, inferred: inferred)
    }

    // A teammate must already be visible to every external recipient to go on Cc.
    func copies(to: [String], cc: [String], inferred: Set<String> = []) -> ReplyCopies? {
        let selected = Set(teamCopies).union(inferred)
        guard selected.isSubset(of: teamAddresses), to.count + cc.count + selected.count <= 100 else { return nil }
        let shared = visibleTeammates(selected, to: to + cc)
        return ReplyCopies(cc: cc + shared.sorted(), bcc: selected.subtracting(shared).sorted())
    }

    func visibleTeammates(_ selected: Set<String>, to customers: [String]) -> Set<String> {
        var shared = selected
        for customer in customers where !shared.isEmpty {
            var known = Set<String>()
            for post in visible(to: customer) {
                guard let mail = post.mail, mail.uncertainAudience != true else { continue }
                known.formUnion(mail.participants)
            }
            shared.formIntersection(known)
        }
        return shared
    }

    private func replying(to post: Post, in thread: Item, draft: inout MailDraft) throws {
        guard let mail = post.mail, MailDraft.validID(mail.messageID) else {
            throw Problem("Missing message ID. Open this conversation in Gmail.")
        }
        if case .gmail(let id, _, _, _) = thread.destination {
            draft.thread = id
        } else if thread.sample {
            draft.thread = "sample"
        } else {
            throw Problem("This thread cannot receive email.")
        }
        draft.parent = mail.messageID
        draft.references = [mail.messageID]
        draft.revision = thread.revision
        draft.subject = thread.title.lowercased().hasPrefix("re:") ? thread.title : "Re: " + thread.title
    }

    package func draft(for audience: Audience, id: UUID = UUID()) throws -> MailDraft {
        guard item.usesTimeline, !account.isEmpty else { throw Problem("Open a mail conversation first.") }
        let saved = item.draftRecipients?[audience.key]
        guard let recipients = verifiedRecipients(for: audience),
            saved == nil || saved == recipients
        else {
            throw Problem("Recipients changed or could not be verified. Check recipients before replying.")
        }
        var draft = MailDraft()
        draft.id = id
        draft.from = account
        draft.text = item.text(for: audience)
        draft.files = item.files(for: audience)
        var tag: String?
        var blindCopies: [String]?
        switch audience {
        case .customer(let postID), .followUp(let postID), .external(let postID):
            guard let origin = item.posts.first(where: { $0.id == postID }) else {
                throw Problem("The original message is missing.")
            }
            draft.to = recipients.to.joined(separator: ", ")
            draft.cc = recipients.cc.joined(separator: ", ")
            blindCopies = recipients.bcc.isEmpty ? nil : recipients.bcc
            try replying(to: origin, in: item, draft: &draft)
        case .team:
            let chosen = Set(recipients.to)
            guard !chosen.isEmpty, chosen.isSubset(of: teamAddresses), !chosen.contains(account) else {
                throw Problem("Select current team members before posting.")
            }
            draft.to = recipients.to.joined(separator: ", ")
            if internalOnly {
                guard let last = item.posts.last else { throw Problem("Open the latest message.") }
                try replying(to: last, in: item, draft: &draft)
                tag = item.posts.compactMap { $0.mail?.teamReference }.first
            } else {
                guard item.posts.allSatisfy({ $0.mail?.teamReference == nil }),
                    let anchor = item.posts.first(where: { !internalPost($0) && $0.mail != nil })?.mail,
                    let hash = Envelope.reference(anchor.messageID)
                else {
                    throw Problem("Can’t identify the original email. Check People and the original in Gmail.")
                }
                tag = hash
                // A change of participants starts fresh. No mail history or
                // attachment from either audience is copied into this body.
                if let thread = linked.filter({ thread in
                    guard let last = thread.posts.last?.mail else { return false }
                    return last.participants.subtracting([account]) == chosen
                        && thread.posts.allSatisfy(internalPost)
                }).max(by: { $0.date < $1.date }), let last = thread.posts.last {
                    try replying(to: last, in: thread, draft: &draft)
                } else {
                    draft.subject = "Team · " + item.title + " [" + String(hash.prefix(8)) + "]"
                }
            }
        }
        draft.intent = MailIntent(
            root: item.id, revision: item.revision, audience: audience, teamReference: tag,
            linkedRevisions: linked.isEmpty
                ? nil : Dictionary(uniqueKeysWithValues: linked.map { ($0.id, $0.revision) }),
            blindCopies: blindCopies, reviewedRecipients: draft.files.isEmpty ? nil : recipients)
        return try draft.prepared(people: [], account: account)
    }
}
