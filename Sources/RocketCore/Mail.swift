import Foundation

package struct Identity: Codable, Equatable, Identifiable, Sendable {
    package enum Kind: String, CaseIterable, Codable, Sendable {
        case human = "Human"
        case agent = "Agent"
        case role = "Role"
        case group = "Group"
    }
    package var name: String
    package var handle: String
    package var email: String
    package var kind: Kind
    package var id: String { handle }
    package init(name: String = "", handle: String = "", email: String = "", kind: Kind = .human) {
        self.name = name
        self.handle = handle
        self.email = email
        self.kind = kind
    }
    static func normalizedHandle(_ raw: String) throws -> String {
        var handle = raw.trimmed.lowercased()
        if handle.first == "@" { handle.removeFirst() }
        guard handle.matches(#"^[a-z0-9][a-z0-9_.-]{0,47}$"#) else {
            throw Problem("Use a short handle containing letters, numbers, dots, dashes or underscores.")
        }
        return handle
    }

    package func isOnTeam(_ teammates: Set<String>?) -> Bool {
        kind != .group && teammates?.contains(email) == true
    }

    package func matches(_ query: String) -> Bool {
        query.isEmpty
            || [name, email, "@" + handle, kind.rawValue].joined(separator: " ")
                .localizedCaseInsensitiveContains(query)
    }

    package static func validated(_ contacts: [Self]) throws -> [Self] {
        var handles = Set<String>()
        return try contacts.map { contact in
            var result = contact
            result.name = contact.name.trimmed
            result.handle = try normalizedHandle(contact.handle)
            guard !result.name.isEmpty, result.name.count <= 120, !result.name.contains(where: \.isNewline)
            else {
                throw Problem("Use a single-line name of up to 120 characters.")
            }
            guard handles.insert(result.handle).inserted else {
                throw Problem("The handle @\(result.handle) is already in use.")
            }
            result.email = try Address.email(contact.email)
            return result
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

extension Inbox {
    // Membership is shared by all non-group handles for the same email address.
    package func removingContact(_ contact: Identity) -> (people: [Identity], teammates: Set<String>?) {
        let remaining = people.filter { $0 != contact }
        var members = teammates
        if !remaining.contains(where: { $0.email == contact.email && $0.kind != .group }) {
            members?.remove(contact.email)
        }
        return (remaining, members)
    }

    package func savingContact(_ contact: Identity, replacing original: Identity?, onTeam: Bool?) throws
        -> (contact: Identity, people: [Identity], teammates: Set<String>?)
    {
        let remaining = original.map(removingContact) ?? (people: people, teammates: teammates)
        let updated = try Identity.validated(remaining.people + [contact])
        let handle = try Identity.normalizedHandle(contact.handle)
        guard let saved = updated.first(where: { $0.handle == handle }) else { throw Problem("Invalid handle.") }
        var members = remaining.teammates
        if saved.kind == .group {
            if onTeam == true { throw Problem("Group contacts cannot join the team.") }
        } else if onTeam ?? saved.isOnTeam(teammates) {
            // If omitted, keep the saved address’s membership, never transfer it from the old address.
            members = (members ?? []).union([saved.email])
        } else {
            members?.remove(saved.email)
        }
        return (saved, updated, members)
    }
}

package enum Address {
    package static func email(_ raw: String) throws -> String {
        let value = raw.trimmed
        guard !raw.contains(where: \.isNewline), value.utf8.count <= 254,
            value.matches(
                #"^[A-Za-z0-9!#$%&'*+/=?^_{|}~-]+(?:\.[A-Za-z0-9!#$%&'*+/=?^_{|}~-]+)*@[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+$"#
            )
        else { throw Problem("Check the email address \(String(value.prefix(80))).") }
        return value.lowercased()
    }
    static func tokens(_ field: String) -> [Substring] {
        field.split { $0 == "," || $0 == ";" || $0.isWhitespace }
    }
    package static func resolve(_ field: String, people: [Identity]) throws -> [String] {
        guard !field.contains(where: \.isNewline) else { throw Problem("Use commas between recipients.") }
        var seen = Set<String>()
        return try tokens(field).compactMap { token in
            var address = String(token)
            if token.first == "@" {
                guard let found = people.first(where: { $0.handle == token.dropFirst().lowercased() }) else {
                    throw Problem("Unknown handle \(token). Add it in People or enter the email address.")
                }
                address = found.email
            }
            let value = try email(address)
            return seen.insert(value).inserted ? value : nil
        }
    }

    package static func contactName(_ raw: String, for email: String) -> String? {
        var name = raw.trimmed
        if name.count >= 2, name.first == "\"", name.last == "\"" {
            name = String(name.dropFirst().dropLast()).trimmed
        }
        guard name.count <= 120, !name.contains("@"), !name.contains("=?"),
            !name.unicodeScalars.contains(where: { $0.properties.isBidiControl })
        else { return nil }
        return MailDraft.displayName(name, for: email)
    }

    static func parse(_ field: String, strict: Bool = false, collectName: ((String, String) -> Void)? = nil) -> [String]
    {
        var parts = [""]
        var quoted = false
        var escaped = false
        for c in field {
            if c == "\"" && !escaped { quoted.toggle() }
            if c == "," && !quoted { parts.append("") } else { parts[parts.count - 1].append(c) }
            escaped = c == "\\" && !escaped
        }
        guard !quoted else { return [] }
        let result: [String] = parts.compactMap { raw in
            let value = raw.trimmed
            guard let start = value.lastIndex(of: "<"), value.last == ">" else { return try? email(value) }
            guard !value[..<start].contains("<"),
                let address = try? email(String(value[value.index(after: start)...].dropLast()))
            else { return nil }
            if let collectName, let name = contactName(String(value[..<start]), for: address) {
                collectName(address, name)
            }
            return address
        }
        return strict && parts.count != result.count ? [] : result
    }
}

package struct Mailbox: Codable, Equatable, Sendable {
    package var email: String
    package var cursor: String
    // Persist the sign-in cursor even if the first page fails or the app quits.
    var needsInitialPage: Bool?
    // Absent on existing connections. Commit the first star listing together
    // with its downloaded threads and any remaining work.
    var starredInboxListed: Bool?
    var rocketLabels: GmailLabels?
    package var syncedAt: Date
    // The lower bound is independent of the incremental history cursor.
    package var historyStart: Date?
    // While recovering an expired cursor, a cached conversation may have
    // replies we missed. Refresh it only if the user requests that window.
    var recoveryStart: Date?
    let connectionID: UUID
    // Older builds require this key. Persistence migrates any restrictions on load.
    var localAutomationOnly = false

    struct Pending: Codable, Equatable, Sendable {
        let ids: [String]
        let initial: Bool
        var arrivals: [String: Set<String>] = [:]
        var sent: [String: Set<String>]?
        // Keep the original key for checkpoints from older versions. IDs
        // found solely by a star or Rocket marker need their labels rechecked.
        var starredOnly: Set<String>?
        var restoredOnly: Set<String>?
        var needsListing = false
        var older = false
        let processed: Int
        let nextBatch: Date
    }
    var pending: Pending?

    // A separate checkpoint keeps older mail out of the live delivery queue.
    // nil IDs are awaiting the listing. An empty array means the pass finished.
    struct RecentHistory: Codable, Equatable, Sendable {
        let window: DateInterval
        var ids: [String]?
        var processed = 0
        var nextBatch: Date
    }
    var recentHistory: RecentHistory?
    package var loadingRecent: Bool {
        pending == nil && recentHistory != nil && recentHistory?.ids?.isEmpty != true
    }
    package var processed: Int? { pending?.processed ?? (loadingRecent ? recentHistory?.processed : nil) }
    package var nextBatch: Date? { pending?.nextBatch ?? (loadingRecent ? recentHistory?.nextBatch : nil) }
    package var remaining: Int { pending?.ids.count ?? recentHistory?.ids?.count ?? 0 }
    package var preparing: Bool { cursor.isEmpty || needsInitialPage == true }
    package var loadingOlder: Bool { pending?.older == true }
    package var importing: Bool { preparing || pending != nil || loadingRecent }

    var hasAutomaticHistory: Bool { pending?.initial == true && !loadingOlder }

    // Older releases mixed new deliveries and changes to cached threads into
    // automatic history queues. Keep those updates without resuming the import.
    func withoutAutomaticHistory(known: Set<String>) -> Self {
        guard hasAutomaticHistory, let pending else { return self }
        var box = self
        box.historyStart = syncedAt
        let live = pending.ids.filter { known.contains($0) || pending.arrivals[$0]?.isEmpty == false }
        box.pending =
            live.isEmpty
            ? nil
            : Pending(
                ids: live, initial: false, arrivals: pending.arrivals, processed: 0, nextBatch: pending.nextBatch)
        return box
    }

    package var earliest: Date { historyStart ?? syncedAt }
    package var earlierWindow: DateInterval {
        DateInterval(start: earliest.addingTimeInterval(-30 * 86400), end: earliest)
    }

    package init(email: String, cursor: String, syncedAt: Date = .now, connectionID: UUID = UUID()) {
        self.connectionID = connectionID
        self.email = email
        self.cursor = cursor
        self.syncedAt = syncedAt
    }
}

package struct MailPart: Codable, Identifiable, Equatable, Sendable {
    package var id: String
    package var name: String
    package var size: Int
    package var bytes: Data?
    package var contentType: String?
    package var decoration: Bool?
}

package struct Envelope: Codable, Equatable, Sendable {
    package let from: String
    package let to: [String]
    package let cc: [String]
    package let replyTo: [String]
    package let messageID: String
    package let references: [String]
    package let attachments: [MailPart]
    // Display labels from visible recipients on sent messages only.
    var recipientNames: [String: String]?
    package var deliveryID: UUID?
    package var record: RequestRecord?
    package var authenticated: Bool?
    // Older inboxes discarded the selector. Wait for Gmail to refresh those headers.
    var allowsDefaultBrand: Bool?
    // Store presence only. The header itself can contain a login secret.
    var hasPasscodeHeader: Bool?
    var hints: MailHints?
    var unquotedHTMLText: String?
    package var teamReference: String?
    package var uncertainAudience: Bool?
}

package struct MailFile: Identifiable, Codable, Equatable, Sendable {
    package let id: UUID
    package var name: String
    package var data: Data
    package init(name: String, data: Data) {
        self.id = UUID()
        self.name = name
        self.data = data
    }
}

package struct MailDraft: Identifiable, Codable, Equatable, Sendable {
    package var id = UUID()
    package var from = ""
    package var to = ""
    package var cc = ""
    package var subject = "" {
        didSet { if !subject.isEmpty { suggestedSubject = nil } }
    }
    package var text = "" {
        didSet { if text != oldValue { suggestedSubject = nil } }
    }
    // Keep the preview editable across Save & Close without treating it as a manual subject.
    package internal(set) var suggestedSubject: String?
    package var intent: MailIntent?
    /// New mail can have unfinished input. Replies always get blind copies from their reviewed intent.
    package var newMessageBcc: String?
    package var bcc: [String] {
        if let intent { return intent.blindCopies ?? [] }
        guard thread == nil, let newMessageBcc else { return [] }
        return (try? Address.resolve(newMessageBcc, people: [])) ?? []
    }
    package var requestRecord: RequestRecord?
    package var files: [MailFile] = []
    package var thread: String?
    package var revision: String?
    package var parent: String?
    package var references: [String] = []
    package var attempted: Date?
    // The sent copy can arrive on a later sync. This belongs only to a delivery attempt.
    package var archiveAfterSend: Bool?
    package var missingFromSentAt: Date?

    package var accepted: String?
    package var messageID: String { "<\(id.uuidString.lowercased())@rocket.app>" }
    package var hasContent: Bool { !text.trimmed.isEmpty || !files.isEmpty }
    package var isEmpty: Bool {
        to.isEmpty && cc.isEmpty && newMessageBcc?.isEmpty != false
            && subject.isEmpty && text.isEmpty && files.isEmpty && record.empty
    }
    package init() {}

    /// A full reply starts with addresses and a subject. Preserve even a recipient-only
    /// edit, and keep the draft if we can't reconstruct the original defaults.
    package func isBlankReply(to item: Item?) -> Bool {
        guard var item, item.mailAccount == from,
            intent == nil, newMessageBcc == nil, attempted == nil, accepted == nil, missingFromSentAt == nil,
            text.trimmed.isEmpty, files.isEmpty, record.empty
        else { return false }
        // If a reply arrived before the upgrade, compare against the message
        // that originally supplied the addresses, never the newer sender.
        if item.revision != revision {
            guard case .gmail(let id, _, _, let subject) = item.destination,
                let original = item.posts.last(where: { $0.id == revision }), let mail = original.mail
            else { return false }
            item.posts = [original]
            item.destination = .gmail(thread: id, to: "", messageID: mail.messageID, subject: subject)
        }
        guard let initial = try? MailDraft(reply: item, from: from, all: true) else { return false }
        return thread == initial.thread && parent == initial.parent && references == initial.references
            && to == initial.to && cc == initial.cc && subject == initial.subject
    }

    /// A local rendering of a prepared message. Blind copies stay on the sender's draft.
    package func outgoingPost() throws -> Post {
        var post = Post("You", body, mine: true, id: id.uuidString)
        post.mail = Envelope(
            from: from, to: try Address.resolve(to, people: []), cc: try Address.resolve(cc, people: []),
            replyTo: [from], messageID: messageID, references: references, attachments: files.map(\.part),
            record: requestRecord, authenticated: true)
        return post
    }

    package init(reply item: Item, from: String, all: Bool) throws {
        guard case .gmail(let thread, let to, let messageID, let subject) = item.destination,
            let latest = item.posts.last, Self.validID(messageID)
        else {
            throw Problem("Can’t verify the original Message-ID. Open this thread in Gmail.")
        }
        self.from = from
        self.thread = thread
        self.revision = item.revision
        self.parent = messageID
        self.references = (latest.mail?.references ?? []).filter(Self.validID)
        if !references.contains(messageID) { references.append(messageID) }
        self.subject = subject.lowercased().hasPrefix("re:") ? subject : "Re: " + subject
        self.text = item.draft
        if let mail = latest.mail {
            let targets = latest.mine ? mail.to : mail.replyTo
            guard !targets.isEmpty else { throw Problem("No verified reply address. Open the message in Gmail.") }
            self.to = targets.filter { $0 != from }.joined(separator: ", ")
            if all {
                var seen = Set(targets + [from])
                self.cc = (mail.to + mail.cc).filter { seen.insert($0).inserted }.joined(separator: ", ")
            }
        } else {
            self.to = try Address.email(to)
        }
    }

    static func validID(_ id: String) -> Bool {
        id.matches(#"^<[!-~]+>$"#) && !id.contains(where: \.isNewline) && id.utf8.count < 900
            && !id.dropFirst().dropLast().contains { $0 == ">" || $0 == "<" }
    }

    /// Only new conversations use an implicit subject. Show this same value before Send.
    package var conversationSubject: String {
        guard thread == nil, subject.isEmpty else { return subject }
        if let suggestedSubject { return suggestedSubject }
        let line = String(text.trimmed.prefix(while: { !$0.isNewline })).singleLine
        if line.isEmpty, let first = files.first {
            return files.count == 1 ? first.name : "\(first.name) and \(files.count - 1) more"
        }
        return line.count > 68 ? String(line.prefix(67)) + "…" : line
    }

    package func prepared(people: [Identity], account: String) throws -> Self {
        var copy = self
        copy.from = try Address.email(account)
        guard from.isEmpty || from == copy.from else { throw Problem("This draft belongs to another account.") }
        let targets = try Address.resolve(to, people: people)
        let copies = try Address.resolve(cc, people: people).filter { !targets.contains($0) }
        if let newMessageBcc {
            guard thread == nil, intent == nil, parent == nil, references.isEmpty, record.update == nil else {
                throw Problem("Review blind copies in the original conversation.")
            }
            let addresses = try Address.resolve(newMessageBcc, people: people)
            copy.newMessageBcc = addresses.isEmpty ? nil : addresses.joined(separator: ", ")
        }
        let blind = copy.bcc
        if !blind.isEmpty {
            guard intent?.audience != .team, intent?.teamReference == nil,
                Set(blind).count == blind.count, Set(blind).isDisjoint(with: targets + copies + [copy.from]),
                try blind.allSatisfy({ try Address.email($0) == $0 })
            else { throw Problem("Check the blind copy recipients.") }
        }
        guard !targets.isEmpty, targets.count + copies.count + blind.count <= 100 else {
            throw Problem("Choose at least one To recipient and at most 100 recipients.")
        }
        copy.to = targets.joined(separator: ", ")
        copy.cc = copies.joined(separator: ", ")
        try copy.normalizeRequests(people, targets: targets)
        try MailFile.validate(files)
        if subject.isEmpty && (suggestedSubject != nil || !files.isEmpty) {
            copy.subject = conversationSubject.trimmed
        } else {
            copy.subject = subject.trimmed
        }
        guard !copy.subject.isEmpty, !copy.subject.contains(where: \.isNewline), !subject.contains(where: \.isNewline),
            hasContent
        else {
            throw Problem("Enter a single-line subject and add a message or attachment.")
        }
        guard text.utf8.count <= 1_000_000 else { throw Problem("Keep message text under 1 MB.") }
        if let thread {
            guard thread.matches(#"^[A-Za-z0-9_-]+$"#), let parent, Self.validID(parent),
                references.allSatisfy(Self.validID)
            else { throw Problem("Invalid reply reference.") }
        }
        return copy
    }

    static func encoded(_ s: String) -> String {
        var chunks = [String]()
        var current = ""
        for scalar in s.unicodeScalars {
            if current.utf8.count + scalar.utf8.count > 42 {
                chunks.append(current)
                current = ""
            }
            current.unicodeScalars.append(scalar)
        }
        chunks.append(current)
        return chunks.map { "=?UTF-8?B?\(Data($0.utf8).base64EncodedString())?=" }.joined(separator: "\r\n ")
    }

    static func displayName(_ value: String?, for address: String) -> String? {
        guard let value, value.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else { return nil }
        let name = value.trimmed
        return name.isEmpty || name.lowercased() == address ? nil : name
    }

    private static func mailboxHeader(_ address: String, name: String?) -> String {
        guard let name = displayName(name, for: address) else { return address }
        // Keep ordinary names readable. Encoded words protect punctuation and fold long names safely.
        let simple = name.utf8.count <= 60 && name.matches(#"^[a-zA-Z0-9 -]+$"#)
        return "\(simple ? name : encoded(name)) <\(address)>"
    }

    // Preflight without base64 encoding the entire message on the main thread during Send.
    package func validateForSending() throws {
        guard try prepared(people: [], account: from) == self else { throw Problem("Review the updated draft.") }
        if let tag = intent?.teamReference, !tag.matches("^[0-9a-f]{64}$") { throw Problem("Invalid team reference.") }
    }

    package func raw(senderName: String? = nil, toNames: [String: String] = [:]) throws -> String {
        try validateForSending()
        func wrap(_ field: String) -> String { field.replacingOccurrences(of: ", ", with: ",\r\n ") }
        // Only decorate the prepared addresses, in their reviewed order. Never parse names as recipients.
        let recipients = to.components(separatedBy: ", ").map { email in
            let name = toNames[email].flatMap { Address.contactName($0, for: email) }
            return Self.mailboxHeader(email, name: name)
        }.joined(separator: ",\r\n ")
        var headers = ["From: \(Self.mailboxHeader(from, name: senderName))", "To: \(recipients)"]
        if !cc.isEmpty { headers.append("Cc: \(wrap(cc))") }
        if !bcc.isEmpty { headers.append("Bcc: " + wrap(bcc.joined(separator: ", "))) }
        headers += [
            "Subject: \(Self.encoded(subject))", "Message-ID: \(messageID)", "X-Rocket-Delivery: \(id.uuidString)",
        ]
        if let parent {
            headers += ["In-Reply-To: \(parent)", "References: " + references.suffix(32).joined(separator: "\r\n ")]
        }
        if let tag = intent?.teamReference {
            headers.append("X-Rocket-Team-V1: " + tag)
        }
        if !record.empty { headers.append(try record.header()) }
        headers.append("MIME-Version: 1.0")
        func encodedBody(_ data: Data) -> String {
            data.base64EncodedString(options: [
                .lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed,
            ])
        }
        let plain = [
            "Content-Type: text/plain; charset=UTF-8", "Content-Transfer-Encoding: base64", "",
            encodedBody(Data(body.utf8)),
        ]
        if files.isEmpty {
            headers += plain
        } else {
            let boundary = "Rocket-" + id.uuidString
            headers += ["Content-Type: multipart/mixed; boundary=\"\(boundary)\"", "", "--\(boundary)"] + plain
            for file in files {
                let name = try file.encodedName()
                headers += [
                    "--\(boundary)", "Content-Type: \(file.contentType)",
                    "Content-Disposition: attachment; filename*=UTF-8''\(name)", "Content-Transfer-Encoding: base64",
                    "", encodedBody(file.data),
                ]
            }
            headers.append("--\(boundary)--")
        }
        return Data(headers.joined(separator: "\r\n").utf8).base64URL
    }
}
