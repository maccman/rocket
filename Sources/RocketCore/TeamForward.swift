import Foundation

/// Text quoted inside a teammate's email. These are never posts, contacts, or reply targets.
package enum TeamForward: Equatable {
    case exchange([Message])  // Oldest first, as in the reader.
    case original(Substring)

    package struct Message: Equatable {
        package let author: String
        package let address: String
        package let date: Date
        package let text: String

        package var preview: String {
            let body = MailBody.visible(text)
            // Skip a standalone salutation only in the excerpt. Expansion retains every line.
            let lines = body.split(maxSplits: 1, whereSeparator: \.isNewline)
            if lines.count == 2, lines[0].wholeMatch(of: /(?:Hi|Hello|Hey|Dear) [\p{L}.'’-]{1,40},/) != nil {
                return String(lines[1]).singleLine
            }
            return body.singleLine
        }
    }

    package init?(_ post: Post, search: SearchPhrase? = nil) {
        guard let mail = post.mail, mail.record == nil else { return nil }
        let raw = post.messageText
        guard let divider = ForwardedEmail.dividerRange(in: raw) else { return nil }
        // MessageBody already reveals the full original for a hit in folded text.
        if let search, search.range(in: raw, from: raw.startIndex) != nil {
            let note = post.readableText
            if search.range(in: note, from: note.startIndex) == nil { return nil }
        }
        let introduction = raw[..<divider.lowerBound]
        guard introduction.contains(where: { !$0.isWhitespace }),
            raw[divider.upperBound...].contains(where: { !$0.isWhitespace })
        else { return nil }
        // A forward inside an older reply may not be from the teammate who wrote the note.
        let earlier = Self.replyStart(in: introduction)
        guard earlier == nil, let forward = ForwardedEmail(raw, marker: divider) else {
            let note = post.readableText
            if let shown = ForwardedEmail.dividerRange(in: note) {
                // Incomplete headers can leave the first part visible but fold a nested reply.
                let visible = note[shown.lowerBound...]
                guard visible != raw[divider.lowerBound...],
                    let hidden = Self.replyStart(in: raw[divider.upperBound...]),
                    !String(visible).singleLine.contains(String(raw[hidden...]).singleLine)
                else { return nil }
                self = .original(raw[hidden...])
            } else {
                self = .original(raw[(earlier ?? divider.lowerBound)...])
            }
            return
        }
        // A reply below an HTML quote belongs in the note. Never attribute it to the quoted sender.
        if let cleaned = mail.unquotedHTMLText, !forward.introduction.contains(cleaned),
            ForwardedEmail(cleaned)?.quotedText != forward.quotedText
        {
            self = .original(forward.quotedText)
        } else if let messages = Self.messages(in: forward) {
            self = .exchange(messages)
        } else {
            self = .original(forward.quotedText)
        }
    }

    private static func replyStart(in text: Substring) -> String.Index? {
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard let i = MailBody.replyBoundary(in: lines.map { String($0).trimmed }) else { return nil }
        return lines[i].startIndex
    }

    /// Keep the calendar day as written. Gmail's quoted dates have no reliable time zone.
    private static let day = Date.ParseStrategy(
        format: "\(month: .abbreviated) \(day: .defaultDigits), \(year: .defaultDigits)",
        locale: Locale(identifier: "en_US_POSIX"), timeZone: .gmt, isLenient: false)

    private struct Header {
        let name: String
        let address: String
        let date: Date

        init?(name: String?, address: String, date: String) {
            let parts = date.singleLine.components(separatedBy: " at ")
            if parts.count > 1 {
                guard parts.count == 2,
                    parts[1].wholeMatch(of: /(?:0?[1-9]|1[0-2]):[0-5][0-9] [AP]M|(?:[01]?[0-9]|2[0-3]):[0-5][0-9]/)
                        != nil
                else { return nil }
            }
            guard
                let stamp = parts[0].wholeMatch(
                    of: /(?:(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun), )?([A-Za-z]{3} [0-9]{1,2}, [0-9]{4})/
                ), let parsed = try? day.parse(String(stamp.1))
            else { return nil }
            self.name = name ?? address
            self.address = address
            self.date = parsed
        }

        // Gmail hard-wraps the attribution, sometimes putting just "wrote:" on the final line.
        static func pop(from lines: inout [String]) -> Self? {
            while lines.last == "" { lines.removeLast() }
            guard lines.last?.trimmed.hasSuffix("wrote:") == true else { return nil }
            for start in lines.indices.suffix(4).reversed() {
                guard !lines[start].isEmpty, lines[start].utf8.count <= 600 else { break }
                guard lines[start].trimmed.hasPrefix("On ") else { continue }
                let header = lines[start...].joined(separator: " ").singleLine
                guard
                    let match = header.wholeMatch(
                        of: /On (.+? at [0-9]{1,2}:[0-5][0-9](?: [AP]M)?) (.+) wrote:/
                    )
                else { return nil }
                var name: String?
                let senders = Address.parse(String(match.2), strict: true) { _, value in name = value }
                guard senders.count == 1 else { return nil }
                lines.removeSubrange(start...)
                return Header(name: name, address: senders[0], date: String(match.1))
            }
            return nil
        }
    }

    /// Each nonempty line must belong to the current speaker or start exactly one deeper quote
    /// after a complete attribution. Never infer speakers from alternating names or the subject.
    private static func messages(in forward: ForwardedEmail) -> [Message]? {
        guard forward.body.utf8.count <= 128_000, let date = forward.date,
            var header = Header(name: forward.senderName, address: forward.sender, date: date)
        else { return nil }
        var messages = [Message]()
        var lines = [String]()
        func finish() -> Bool {
            let text = lines.joined(separator: "\n").trimmed
            guard !text.isEmpty, ForwardedEmail.dividerRange(in: text) == nil,
                MailBody.replyBoundary(in: lines.map(\.trimmed)) == nil
            else { return false }
            messages.append(Message(author: header.name, address: header.address, date: header.date, text: text))
            lines.removeAll(keepingCapacity: true)
            return true
        }
        for line in forward.body.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var content = line
            var depth = 0
            while let marker = content.firstIndex(where: { !$0.isWhitespace }), content[marker] == ">" {
                depth += 1
                content = content[marker...].dropFirst()
                if content.first == " " { content = content.dropFirst() }
            }
            if content.allSatisfy(\.isWhitespace) {
                if !lines.isEmpty { lines.append("") }
                continue
            }
            if depth != messages.count {
                guard depth == messages.count + 1, depth < 50, let earlier = Header.pop(from: &lines), finish()
                else { return nil }
                header = earlier
            }
            lines.append(String(content))
        }
        guard finish() else { return nil }
        return messages.reversed()
    }
}
