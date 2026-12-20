import Foundation

package enum ReplyField: String, CaseIterable, Sendable {
    case to = "To"
    case cc = "Cc"
    case bcc = "Bcc"
}

package struct ReplyFields: Codable, Equatable, Sendable {
    var to: [String]
    var cc: [String]
    var bcc: [String]

    package var all: [String] { to + cc + bcc }

    package subscript(field: ReplyField) -> [String] {
        get {
            switch field {
            case .to: to
            case .cc: cc
            case .bcc: bcc
            }
        }
        set {
            switch field {
            case .to: to = newValue
            case .cc: cc = newValue
            case .bcc: bcc = newValue
            }
        }
    }

    package func field(of email: String) -> ReplyField? {
        ReplyField.allCases.first { self[$0].contains(email) }
    }

    package mutating func remove(_ email: String) {
        if let source = field(of: email) { self[source].removeAll { $0 == email } }
    }

    package mutating func move(_ email: String, to destination: ReplyField) {
        guard let source = field(of: email), source != destination else { return }
        remove(email)
        self[destination].append(email)
    }

    /// Pasting a list must never silently promote a blind copy to a visible field.
    package mutating func add(_ emails: [String], to destination: ReplyField, replacing old: String? = nil) throws {
        if let old {
            guard emails.count == 1, field(of: old) == destination else { throw Problem("Enter one address.") }
            if emails == [old] { return }
        }
        var additions: [String] = []
        for email in emails {
            if let source = field(of: email) {
                if source == destination, old == nil { continue }
                throw Problem("\(email) is already in \(source.rawValue). Move it instead.")
            }
            if !additions.contains(email) { additions.append(email) }
        }
        if let old, let index = self[destination].firstIndex(of: old) {
            self[destination][index] = additions[0]
        } else {
            self[destination] += additions
        }
    }

    package static func resolve(_ input: String, people: [Identity]) throws -> [String] {
        let text = input.split(whereSeparator: \.isNewline).joined(separator: ", ")
        if text.contains("<") {
            let separated = text.replacingOccurrences(of: ";", with: ",")
                .trimmingCharacters(in: CharacterSet(charactersIn: ", \t"))
            let parsed = Address.parse(separated, strict: true)
            // Don't swallow a bare address as part of the next display name.
            guard !parsed.isEmpty, parsed.count == separated.count(where: { $0 == "@" }) else {
                throw Problem("Separate the pasted addresses with commas.")
            }
            return parsed
        }
        return try Address.resolve(text, people: people)
    }
}

extension Conversation {
    /// Recompute both the source envelope and visibility at send time. An old
    /// edit cannot approve a changed parent, a new team list or a public Bcc.
    package func editedReply(_ fields: ReplyFields, for mode: Audience) throws -> ConversationRecipients {
        guard mode != .team, let original = recipients(for: mode) else {
            throw Problem("Check the original email before editing recipients.")
        }
        let all = fields.all
        guard all.count <= 100, Set(all).count == all.count, !all.contains(account),
            try all.allSatisfy({ try Address.email($0) == $0 })
        else { throw Problem("Choose up to 100 unique recipients and exclude the sending address.") }

        let teammates = teamAddresses.intersection(fields.to + fields.cc)
        let external = all.filter { !teamAddresses.contains($0) }
        let visible = external.isEmpty ? [] : visibleTeammates(teammates, to: external)
        let hidden = teammates.subtracting(visible)
        return ConversationRecipients(
            to: fields.to.filter { !hidden.contains($0) }, cc: fields.cc.filter { !hidden.contains($0) },
            bcc: fields.bcc + hidden.sorted(), senderOnly: false, added: original.added, original: original.fields)
    }
}
