import Foundation

/// Only an explicit completion addresses a message. Pasted text, suggestions and
/// restored drafts can all contain literal @handles.
package struct MentionQuery: Equatable {
    private let text: String
    private let range: Range<String.Index>
    package let query: String

    package init?(_ text: String, selection: NSRange) {
        guard selection.length == 0, let caret = Range(selection, in: text)?.lowerBound else { return nil }
        func part(_ c: Character) -> Bool { c.isLetter || c.isNumber || "._-".contains(c) }
        var start = caret
        while start > text.startIndex, part(text[text.index(before: start)]) {
            start = text.index(before: start)
        }
        guard start > text.startIndex else { return nil }
        let at = text.index(before: start)
        guard text[at] == "@" else { return nil }
        if at > text.startIndex {
            let before = text[text.index(before: at)]
            guard before.isWhitespace || "([{‘“\"".contains(before) else { return nil }
        }
        query = String(text[start..<caret])
        var end = caret
        while end < text.endIndex, part(text[end]) { end = text.index(after: end) }
        // A sentence-ending period isn't part of the handle.
        while end > caret, text[text.index(before: end)] == "." { end = text.index(before: end) }
        guard end == text.endIndex || text[end] != "@" else { return nil }
        self.text = text
        range = at..<end
    }

    package func completing(_ person: Mention) -> MentionCompletion {
        var result = String(text[..<range.lowerBound]) + "@" + person.handle
        if range.upperBound == text.endIndex { result.append(" ") }
        let caret = result.endIndex
        result += text[range.upperBound...]
        return MentionCompletion(person: person, original: text, text: result, caret: caret)
    }
}

/// The selected address, replacement and caret belong to a single edit.
package struct MentionCompletion {
    package let person: Mention
    package let original: String
    package let text: String
    package let caret: String.Index
}

package struct Mention: Identifiable, Equatable {
    package let email: String
    package let name: String
    package let handle: String
    package let team: Bool
    package let agent: Bool
    package var id: String { email }

    private static func fallbackHandle(_ email: String) -> String {
        String(email.prefix { $0.isLetter || $0.isNumber || "._-".contains($0) })
    }

    private static func handles(for recipients: [String], people: [Identity]) -> Set<String> {
        Set(
            recipients.map { email in
                people.first(where: { $0.email == email })?.handle ?? fallbackHandle(email)
            })
    }

    /// Only style the sender's reading copy. Private copies never go in the public envelope.
    package static func sentHandles(in post: Post, people: [Identity], teamCopies: [String] = []) -> Set<String> {
        guard post.mine, let mail = post.mail, post.text.contains("@") else { return [] }
        return handles(for: mail.to + mail.cc + teamCopies, people: people)
    }

    /// Highlight only whole handles that belong to the current recipients. This
    /// also restores the styling of a saved plain-text draft without addressing it.
    package static func ranges(in text: String, recipients: [String], people: [Identity]) -> [NSRange] {
        guard text.contains("@") else { return [] }
        return ranges(in: text, handles: handles(for: recipients, people: people))
    }

    package static func ranges(in text: String, handles: Set<String>) -> [NSRange] {
        guard !handles.isEmpty else { return [] }
        return text.matches(of: /(?:^|[\s(\[{‘“"])(@[a-zA-Z0-9_.-]+)/).compactMap { match in
            var token = match.1
            if token.endIndex < text.endIndex, text[token.endIndex] == "@" { return nil }
            if !handles.contains(String(token.dropFirst()).lowercased()) {
                while token.last == "." { token = token.dropLast() }
            }
            guard handles.contains(String(token.dropFirst()).lowercased()) else { return nil }
            return NSRange(token.startIndex..<token.endIndex, in: text)
        }
    }

    /// Rank the visible audience and thread first, then recent correspondents.
    /// A display name is never used to resolve the selected address.
    package static func matches(
        _ query: String, account: String, recipients: [String], posts: [Post], recent: [PhotoContact],
        people: [Identity], contacts: [PhotoContact], team: [Identity]
    ) -> [Self] {
        let directory = Dictionary(people.map { ($0.email, $0) }, uniquingKeysWith: { first, _ in first })
        let members = Set(team.map(\.email))
        var names = Dictionary(contacts.map { ($0.email, $0.name) }, uniquingKeysWith: { first, _ in first })
        var addresses = recipients
        for post in posts.reversed() {
            guard let mail = post.mail, mail.uncertainAudience != true else { continue }
            if names[mail.from] == nil { names[mail.from] = post.author.singleLine }
            addresses += [mail.from] + mail.to + mail.cc
        }
        for person in recent {
            addresses.append(person.email)
            if names[person.email] == nil { names[person.email] = person.name }
        }
        addresses += people.map(\.email) + contacts.map(\.email)
        if !query.isEmpty, let exact = people.first(where: { $0.handle == query.lowercased() }) {
            addresses.insert(exact.email, at: 0)
        }
        var seen: Set<String> = [account]
        var result: [Self] = []
        for email in addresses where seen.insert(email).inserted {
            let identity = directory[email]
            let name = identity?.name ?? names[email] ?? email
            let handle = identity?.handle ?? fallbackHandle(email)
            let local = email.prefix { $0 != "@" }
            guard !handle.isEmpty,
                query.isEmpty || handle.localizedStandardContains(query)
                    || (name != email && name.localizedStandardContains(query))
                    || local.localizedStandardContains(query),
                (try? Address.email(email)) == email
            else { continue }
            result.append(
                Self(
                    email: email, name: name, handle: handle, team: members.contains(email),
                    agent: identity?.kind == .agent))
            if result.count == 5 { break }
        }
        return result
    }
}

extension MailDraft {
    package mutating func apply(_ completion: MentionCompletion, people: [Identity]) throws {
        guard completion.original == text else { throw Problem("The message changed. Try mentioning again.") }
        try addMention(completion.person, people: people)
        text = completion.text
    }

    package mutating func addMention(_ person: Mention, people: [Identity]) throws {
        guard record.update == nil, person.email != from, try Address.email(person.email) == person.email else {
            throw Problem("Check the recipients before adding someone.")
        }
        let targets = try Address.resolve(to, people: people)
        let copies = try Address.resolve(cc, people: people)
        if let newMessageBcc, try Address.resolve(newMessageBcc, people: people).contains(person.email) {
            throw Problem("That address is on Bcc. Move it to a visible field before mentioning it.")
        }
        guard !targets.contains(person.email), !copies.contains(person.email) else { return }
        if thread == nil || targets.isEmpty {
            to = (targets + [person.email]).joined(separator: ", ")
        } else {
            cc = (copies + [person.email]).joined(separator: ", ")
        }
    }
}

extension Conversation {
    /// Apply the chosen address and completed text together. Rebuild the whole copy
    /// plan because even one new external recipient can move a teammate to Bcc.
    package func mentioning(_ person: Mention, in mode: Audience, text: String) throws -> (item: Item, mode: Audience) {
        guard let current = displayedRecipients(for: mode), !recipientsChanged(for: mode),
            person.email != account, teamAddresses.contains(person.email) == person.team,
            try Address.email(person.email) == person.email
        else { throw Problem("Recipients changed. Check the addresses before mentioning someone.") }
        var updated = item
        if current.original != nil {
            var fields = current.fields
            if !fields.all.contains(person.email) {
                try fields.add([person.email], to: .cc)
            }
            let list = try editedReply(fields, for: mode)
            updated.setRecipients(list, for: mode)
            updated.write(text, for: mode, recipients: list)
            return (updated, mode)
        }
        var target = mode
        var added = current.added ?? []
        if !(current.to + current.cc + current.bcc).contains(person.email) {
            guard !current.senderOnly else { throw Problem("Choose Reply All before adding someone to this reply.") }
            if person.team {
                let existing = mode == .team ? current.to : current.cc + current.bcc
                updated.teamTo = Set(existing).intersection(teamAddresses).union([person.email]).sorted()
            } else {
                if case .external = mode {
                    added = current.to
                } else if mode == .team {
                    guard item.files(for: mode).isEmpty else {
                        throw Problem("Remove Team attachments before adding an external recipient.")
                    }
                    guard externalDraft == nil else {
                        throw Problem("An external draft is already open. Finish it before moving this team message.")
                    }
                    let anchor = item.posts.last(where: { !internalPost($0) }) ?? item.posts.last
                    guard let anchor else { throw Problem("Check the original email before adding someone.") }
                    target = .external(postID: anchor.id)
                    if internalOnly { updated.teamTo = current.to }
                    updated.write("", for: .team)
                }
                added.append(person.email)
            }
        }
        let live = Conversation(item: updated, linked: linked, team: members)
        guard let list = live.recipients(for: target, senderOnly: current.senderOnly, adding: added) else {
            throw Problem("Couldn’t verify these recipients. Check the original email.")
        }
        updated.setRecipients(list, for: target)
        updated.write(text, for: target, recipients: list)
        return (updated, target)
    }

    package func removing(_ email: String, from mode: Audience) throws -> (item: Item, mode: Audience) {
        guard let added = displayedRecipients(for: mode)?.added, added.contains(email),
            !recipientsChanged(for: mode)
        else { throw Problem("Check the recipients before removing someone.") }
        var updated = item
        let remaining = added.filter { $0 != email }
        if case .external = mode, remaining.isEmpty {
            guard !item.hasDraft(for: .team) else {
                throw Problem("Finish the existing team draft before returning this message to Team.")
            }
            updated.write("", for: mode, files: [])
            updated.write(
                item.text(for: mode), for: .team, recipients: recipients(for: .team), files: item.files(for: mode))
            return (updated, .team)
        }
        guard let list = recipients(for: mode, adding: remaining) else { throw Problem("Check the recipients.") }
        updated.setRecipients(list, for: mode)
        return (updated, mode)
    }
}
