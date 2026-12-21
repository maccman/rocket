import Foundation

/// Keep private notes and pending sends out of the mail history used for replies.
package struct ReaderEntry: Identifiable {
    package enum Kind: Equatable {
        case message(Int)  // Index in Conversation.posts for audience and forward checks.
        case note
        case outgoing
    }

    package let post: Post
    package let kind: Kind

    package var id: MessageMatch.ID {
        kind == .note ? .note(post.id) : .post(post.id)
    }

    package var messageIndex: Int? {
        guard case .message(let index) = kind else { return nil }
        return index
    }
}

extension Conversation {
    package func readerEntries(outgoing: Post? = nil) -> [ReaderEntry] {
        var entries = posts.enumerated().map { ReaderEntry(post: $1, kind: .message($0)) }
        guard !item.notes.isEmpty || outgoing != nil else { return entries }
        entries += item.notes.map { ReaderEntry(post: $0, kind: .note) }
        if let outgoing { entries.append(ReaderEntry(post: outgoing, kind: .outgoing)) }
        entries.sort { $0.post.date < $1.post.date }
        return entries
    }
}

extension Item {
    /// Only actual replies after the reader's last position can clear the local dot.
    /// A private note, a sent copy or manually marking the same message unread cannot.
    package func unreadReply(in posts: [Post]) -> String? {
        guard unread, let lastReadPostID, let read = posts.lastIndex(where: { $0.id == lastReadPostID }) else {
            return nil
        }
        return posts[(read + 1)...].last(where: { !$0.mine })?.id
    }
}

/// Capture the unread range before opening marks the thread read. The divider
/// and history disclosure use its start independently of the scroll position.
package struct UnreadRange {
    package let thread: String
    package let first: String
    package let latest: String

    package init?(item: Item, posts: [Post]) {
        guard item.unread, posts.count > 1 else { return nil }
        let lastRead = item.lastReadPostID.flatMap { id in posts.firstIndex { $0.id == id } }
        let incoming = posts.dropFirst(lastRead.map { $0 + 1 } ?? 0).lazy.filter {
            !$0.mine && $0.mail?.hints?.unread != false
        }
        guard let earliest = incoming.first, let newest = incoming.last else { return nil }
        thread = item.id
        latest = newest.id
        if lastRead != nil || earliest.mail?.hints?.unread == true {
            first = earliest.id
        } else if let initial = item.initialUnreadPostID, incoming.contains(where: { $0.id == initial }) {
            // Older Gmail imports stored just the first unread ID.
            first = initial
        } else {
            first = latest
        }
    }
}

/// Pin the first visible message by ID for the lifetime of an open conversation.
/// New arrivals and syncs must never push a message the user was reading behind the disclosure.
package struct ReaderHistory {
    package static let threshold = 6
    private let first: String?

    package init(posts: [Post], unread: String?, showAll: Bool) {
        guard !showAll, posts.count >= Self.threshold else {
            first = nil
            return
        }
        let recent = posts.count - 3
        let boundary = unread.map { id in posts.firstIndex { $0.id == id } ?? 0 } ?? recent
        first = posts[min(recent, boundary)].id
    }

    package func earlier(in posts: [Post]) -> Int {
        guard let first else { return 0 }
        return posts.firstIndex { $0.id == first } ?? 0
    }

    package func earlier(in entries: [ReaderEntry]) -> Int {
        guard let first else { return 0 }
        return entries.firstIndex { $0.id == .post(first) } ?? 0
    }
}

/// A reversible display hint. The original post, recipients and file references stay intact.
package struct ForwardDisclosure: Equatable {
    package let introduction: String
    package let quotedText: Substring
    package let repeatedParts: Set<String>

    init(_ forward: ForwardedEmail, forwarded: Envelope, original: Envelope?) {
        introduction = forward.introduction
        quotedText = forward.quotedText
        var remaining = original?.attachments ?? []
        var matches = Set<String>()
        for part in forwarded.attachments {
            // Gmail gives every forwarded attachment a fresh ID. Match one-to-one,
            // without downloading files. Always show the full set on disclosure.
            guard
                let index = remaining.firstIndex(where: {
                    $0.name == part.name && $0.contentType == part.contentType && $0.size == part.size
                        && part.size > 0 && $0.bytes == part.bytes && $0.decoration == part.decoration
                })
            else { continue }
            remaining.remove(at: index)
            matches.insert(part.id)
        }
        repeatedParts = matches
    }
}

extension Conversation {
    /// A reader hint for a colleague writing directly after a wider exchange.
    /// A domain match never establishes team membership or changes reply routing.
    package var directWorkNoteIDs: Set<String> {
        guard case .gmail = item.destination, let address = try? Address.email(account),
            let domain = address.split(separator: "@").last, domain != "gmail.com", domain != "googlemail.com"
        else { return [] }
        var participants = Set<String>()
        var notes = Set<String>()
        for post in posts {
            guard let mail = post.mail, mail.teamReference == nil, mail.uncertainAudience == false,
                post.mine ? mail.from == account : mail.authenticated == true
            else { continue }
            let audience = mail.participants
            if audience.count > 2, audience.contains(account) {
                participants.formUnion(audience)
                continue
            }
            guard !post.mine, mail.from != account, participants.contains(mail.from),
                mail.from.hasSuffix("@" + domain), !teamAddresses.contains(mail.from),
                mail.to == [account], mail.cc.isEmpty, mail.replyTo == [mail.from],
                mail.hints?.list != true, mail.hints?.automated != true, mail.hints?.promoted != true
            else { continue }
            notes.insert(post.id)
        }
        return notes
    }

    /// The note can stand alone even if the original is outside this thread.
    /// Only a complete match against visible external mail can group attachments.
    package func forwardDisclosure(at index: Int, startingAt start: Int) -> ForwardDisclosure? {
        let post = posts[index]
        guard index >= start, let mail = post.mail, !internalPost(post), mail.record == nil,
            var forward = ForwardedEmail(post.messageText)
        else { return nil }
        if let cleaned = mail.unquotedHTMLText, !forward.introduction.contains(cleaned) {
            // A reply below an HTML quote must stay visible. Only use a cleaned
            // introduction when the entire forwarded section is unchanged.
            guard let copy = ForwardedEmail(cleaned) else { return nil }
            if copy.quotedText == forward.quotedText { forward = copy }
        }
        var edited = false
        for earlier in posts[start..<index].reversed() {
            guard let original = earlier.mail, original.from == forward.sender, !internalPost(earlier),
                forward.matchesSubject(earlier.subject ?? item.title)
            else { continue }
            if forward.matchesBody(earlier.messageText) {
                return ForwardDisclosure(forward, forwarded: mail, original: original)
            }
            // A postscript or inline edit to a known message could be part of the reply.
            edited = true
        }
        guard !edited, !forward.introduction.isEmpty else { return nil }
        return ForwardDisclosure(forward, forwarded: mail, original: nil)
    }

    package func audienceChanged(at index: Int) -> Bool {
        guard index > 0, let current = posts[index].mail, let prior = posts[index - 1].mail else { return false }
        return current.participants != prior.participants
            || internalPost(posts[index - 1]) != internalPost(posts[index])
    }
}

struct ForwardedEmail {
    let introduction: String
    let quotedText: Substring
    let sender: String
    let senderName: String?
    let date: String?
    private let subject: String
    let body: Substring
    private lazy var canonicalBody = Self.canonical(String(body))

    private static let divider = try! NSRegularExpression(
        pattern: #"(?im)^\h*(?:-{2,}\h*forwarded\h+message\h*-{2,}|begin forwarded message:)\h*$"#)

    static func dividerRange(in raw: String) -> Range<String.Index>? {
        guard let match = divider.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)) else { return nil }
        return Range(match.range, in: raw)
    }

    init?(_ raw: String) {
        guard let marker = Self.dividerRange(in: raw) else { return nil }
        self.init(raw, marker: marker)
    }

    init?(_ raw: String, marker: Range<String.Index>) {
        // Bound header parsing even for very long forwarded conversations.
        let lines = raw[marker.upperBound...].split(
            maxSplits: 40, omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard let start = lines.firstIndex(where: { !$0.allSatisfy(\.isWhitespace) }),
            let end = lines[start...].firstIndex(where: { $0.allSatisfy(\.isWhitespace) }),
            let firstBody = lines[(end + 1)...].first(where: { !$0.allSatisfy(\.isWhitespace) })
        else { return nil }
        var headers: [String: String] = [:]
        var previous: String?
        for line in lines[start..<end] {
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            let key = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
            if parts.count == 2, ["from", "date", "sent", "to", "cc", "subject", "reply-to"].contains(key) {
                guard headers[key] == nil else { return nil }
                headers[key] = String(parts[1]).trimmed
                previous = key
            } else if let previous {
                // Gmail can hard-wrap long subjects and recipient lists in text/plain.
                headers[previous, default: ""] += " " + line.trimmingCharacters(in: .whitespaces)
            } else {
                return nil
            }
        }
        guard let from = headers["from"], let subject = headers["subject"], !subject.isEmpty else { return nil }
        var name: String?
        let senders = Address.parse(from, strict: true) { _, value in name = value }
        guard senders.count == 1 else { return nil }
        introduction = String(raw[..<marker.lowerBound]).replacingOccurrences(of: "\r\n", with: "\n").trimmed
        sender = senders[0]
        senderName = name
        date = headers["date"] ?? headers["sent"]
        self.subject = Self.baseSubject(subject)
        quotedText = raw[marker.lowerBound...]
        body = raw[firstBody.startIndex...]
    }

    func matchesSubject(_ original: String) -> Bool {
        Self.baseSubject(original) == subject
    }

    mutating func matchesBody(_ original: String) -> Bool {
        Self.canonical(original) == canonicalBody
    }

    private static func baseSubject(_ raw: String) -> String {
        raw.lowercased().replacingOccurrences(of: #"^(?:(?:re|fwd|fw):\s*)+"#, with: "", options: .regularExpression)
            .trimmed
    }

    private static func canonical(_ text: String) -> String {
        // Gmail inserts a Maps link next to an existing address. Ignore only that
        // annotation. Comparing the entire text keeps inline edits and postscripts visible.
        text.replacingOccurrences(
            of: #"\s*<https://www\.google\.com/maps/search/[^<>\s]*\?entry=gmail&source=g>"#,
            with: "", options: .regularExpression
        ).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
