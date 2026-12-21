import Foundation

extension Post {
    /// Display and classification only. Search, copying, and request parsing use the original.
    package var readableText: String {
        readableText(includingForward: false)
    }

    package func readableText(includingForward: Bool) -> String {
        guard mail != nil else { return text }
        let source = mail?.record == nil ? mail?.unquotedHTMLText ?? messageText : messageText
        return MailBody.visible(source, includingForward: includingForward)
    }
}

enum MailBody {
    private static let attribution = regex(
        #"^(?:On .{1,550} wrote\s*:|Le .{1,550} a écrit\s*:|Am .{1,550} schrieb .{1,150}:|El .{1,550} escribió\s*:)$"#)
    private static let original = regex(#"^-{2,}\s*Original Message\s*-{2,}$"#)
    private static let device = regex(
        #"^(?:sent from my (?:iPhone|iPad|Android|Galaxy|mobile|phone|Mac)\b.*|sent from (?:Mail|Outlook) for .+|get outlook for (?:ios|android)|sent (?:with|via) (?:superhuman|spark|shortwave).*)$"#
    )
    private static let legal = regex(
        #"^(?:confidentiality (?:notice|disclaimer)|this (?:e-?mail|message)(?: and (?:any|its) attachments)? (?:is intended (?:only |solely )?for|may contain confidential|is confidential))\b"#
    )
    private static let signOff = regex(
        #"^(?:best(?: regards| wishes)?|kind regards|warm regards|regards|sincerely|cheers|thanks(?: again| so much)?|thank you|all the best)[,!.\s]*$"#
    )
    private static let name = try! NSRegularExpression(
        pattern: #"^(?:[-–—]\s*)?[\p{Lu}\p{Lo}][\p{L}.'’\-]*(?: [\p{Lu}\p{Lo}][\p{L}.'’\-]*){0,3}$"#)
    private static let contact = regex(#"@|https?://|www\.|\+?\d[\d() .-]{6,}\d|[|•]|^(?:tel|mobile|phone|email):"#)
    private static let footerMarker = regex(#"^(?:--|__{4,}|–|—)$"#)
    private static let postscript = regex(#"^p\.?s(?:\.|:|\s|$)"#)
    private static let promotion = regex(
        #"^[^?]{1,48}\?\s+(?:check out|learn more|sign up|subscribe|visit|explore|join)\b[^?]*$"#)
    private static let webLink = regex(#"\b(?:https?://|www\.)"#)

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
    }

    private static func matches(_ pattern: NSRegularExpression, _ line: String) -> Bool {
        pattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
    }

    static func htmlText(_ html: String) -> String {
        guard !html.isEmpty else { return "" }
        var result = html.replacingOccurrences(
            of: #"(?is)<(script|style|head)\b[^>]*>.*?</\1\s*>"#, with: "", options: .regularExpression
        )
        .replacingOccurrences(of: #"(?i)<(?:br\b[^>]*|/p|/div|/li)>"#, with: "\n", options: .regularExpression)
        .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (key, value) in [
            ("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&"),
        ] {
            result = result.replacingOccurrences(of: key, with: value)
        }
        return result.trimmed
    }

    private static let tags = regex(
        #"(?s)<!--.*?-->|<(?:script|style)\b[^>]*>.*?</(?:script|style)\s*>|<(/?)(div|span|blockquote|pre|p|table|section)\b(?:[^<>"']|"[^"]*"|'[^']*')*>"#
    )
    private static let attributes = regex(#"\s([\w:-]+)\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)"#)
    private static let quotes: Set<String> = ["gmail_quote", "yahoo_quoted", "protonmail_quote"]
    private static let signatures: Set<String> = [
        "gmail_signature", "moz-signature", "protonmail_signature", "applemailsignature",
    ]

    private static func htmlAttributes(in tag: String) -> [(key: String, value: String)] {
        let text = tag as NSString
        return attributes.matches(in: tag, range: NSRange(location: 0, length: text.length)).map { attribute in
            let key = text.substring(with: attribute.range(at: 1)).lowercased()
            let value = text.substring(with: attribute.range(at: 2)).trimmingCharacters(in: .init(charactersIn: "\"'"))
            return (key, value)
        }
    }

    /// Remove only balanced quote and signature containers from a display copy.
    /// Nested divs must not swallow a new reply after a quote.
    static func htmlParts(_ html: String) -> (unquoted: String, signature: String?)? {
        let source = html as NSString
        var tag = ""
        var isSignature = false
        var signatureBlocks = [NSRange]()
        var depth = 0
        var start = 0
        var cursor = 0
        var result = ""
        for match in tags.matches(in: html, range: NSRange(location: 0, length: source.length)) {
            guard match.range(at: 2).location != NSNotFound else { continue }
            let name = source.substring(with: match.range(at: 2)).lowercased()
            let closing = match.range(at: 1).length != 0
            if depth == 0 {
                guard !closing else { continue }
                let opening = source.substring(with: match.range).lowercased()
                guard name == "blockquote" || opening.contains("quote") || opening.contains("signature") else {
                    continue
                }
                let labels = htmlAttributes(in: opening).filter { ["class", "id", "data-smartmail"].contains($0.key) }
                let outlook = labels.contains { $0.key == "id" && $0.value == "signature" }
                let tokens = labels.flatMap { $0.value.split(whereSeparator: \.isWhitespace).map(String.init) }
                let quote = name == "blockquote" || !quotes.isDisjoint(with: tokens)
                isSignature = !quote && (outlook || !signatures.isDisjoint(with: tokens))
                guard quote || isSignature else { continue }
                start = match.range.location
                tag = name
                depth = 1
            } else if name == tag {
                depth += closing ? -1 : 1
                if depth == 0 {
                    if isSignature {
                        signatureBlocks.append(NSRange(location: start, length: NSMaxRange(match.range) - start))
                    }
                    result += source.substring(with: NSRange(location: cursor, length: start - cursor)) + "\n"
                    cursor = NSMaxRange(match.range)
                }
            }
        }
        guard depth == 0, cursor > 0 else { return nil }
        let signature = signatureBlocks.count == 1 ? source.substring(with: signatureBlocks[0]) : nil
        return (result + source.substring(from: cursor), signature)
    }

    // For multipart mail use HTML only as evidence about the original plain text.
    // Match a unique block of complete lines, allowing for hard wrapping and the
    // link destinations Gmail adds in plain text. Never copy HTML-only text into the message.
    static func removingHTMLSignature(_ markup: String, from text: String) -> String? {
        let signature = htmlText(markup)
        let key = signature.singleLine
        guard !key.isEmpty else { return nil }
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let links = Set(htmlAttributes(in: markup).filter { $0.key == "href" }.map { htmlText($0.value) })
        let normalized = lines.map { String($0).singleLine }
        let comparable = links.isEmpty ? normalized : normalized.map { withoutLinkAnnotations($0, links: links) }
        let starts = normalized.indices.filter { i in
            let line = comparable[i]
            return !line.isEmpty && (key == line || key.hasPrefix(line + " "))
        }
        guard starts.count == 1, var start = starts.first, start > 0 else { return nil }
        var end = start
        var candidate = ""
        while end < lines.count && candidate.utf8.count < key.utf8.count {
            let line = comparable[end]
            if !line.isEmpty { candidate += (candidate.isEmpty ? "" : " ") + line }
            end += 1
        }
        guard candidate == key, !normalized[start..<end].contains(where: { matches(postscript, $0) }) else {
            return nil
        }
        // A destination for the last linked word may occupy its own line.
        if end < lines.count, !normalized[end].isEmpty, comparable[end].isEmpty { end += 1 }

        // Gmail may place the separator just outside the marked container.
        if let prior = normalized[..<start].lastIndex(where: { !$0.isEmpty }), normalized[prior] == "--" {
            start = prior
        }
        let names = signature.split(whereSeparator: \.isNewline).map { String($0).trimmed }
        if let first = names.first(where: { !$0.isEmpty && $0 != "--" }),
            let signed = signOffIndex(in: normalized[..<start], matching: first)
        {
            start = signed
        }
        if let prior = normalized[..<start].lastIndex(where: { !$0.isEmpty }), prior > 0,
            matches(signOff, normalized[prior])
        {
            start = prior
        }
        let before = String(text[..<lines[start].startIndex]).trimmed
        guard !before.isEmpty, ForwardedEmail.dividerRange(in: before) == nil else { return nil }
        let after = String(text[lines[end - 1].endIndex...]).trimmed
        return after.isEmpty ? before : before + "\n\n" + after
    }

    private static let annotation = regex(#" ?(?:<(https?://[^<>\s]+)>|\(\s*(https?://[^()\s]+)\s*\))"#)

    private static func withoutLinkAnnotations(_ line: String, links: Set<String>) -> String {
        guard matches(webLink, line) else { return line }
        let result = NSMutableString(string: line)
        for match in annotation.matches(in: line, range: NSRange(line.startIndex..., in: line)).reversed() {
            let group = match.range(at: 1).location == NSNotFound ? 2 : 1
            if links.contains(result.substring(with: match.range(at: group))) {
                result.deleteCharacters(in: match.range)
            }
        }
        return (result as String).singleLine
    }

    static func visible(_ text: String, includingForward: Bool = false) -> String {
        if let forward = ForwardedEmail(text) {
            if includingForward || forward.introduction.isEmpty { return text }
            return removingQuotesAndSignature(forward.introduction).text
        }
        return removingQuotesAndSignature(text).text
    }

    /// Keep the original from the first folded reply. A signature alone never starts a reply.
    static func removingQuotesAndSignature(_ originalText: String) -> (text: String, quoted: Substring?) {
        guard originalText.contains(where: \.isNewline) else { return (originalText, nil) }
        let lines = originalText.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let trimmed = lines.map { String($0).trimmed }
        var kept = [String]()
        var i = 0
        var quoted: Substring?
        func skipQuote(until end: Int) {
            if quoted == nil { quoted = originalText[lines[i].startIndex...] }
            i = end
        }
        while i < lines.count {
            let line = trimmed[i]
            if line.hasPrefix(">") {
                skipQuote(until: i + 1)
                continue
            }
            if let end = attributionEnd(trimmed, start: i) {
                let next = trimmed[end...].first { !$0.isEmpty }
                if next?.hasPrefix(">") == true {
                    // Skip only the attribution. Keep interleaved answers, including bottom posts.
                    skipQuote(until: end)
                    continue
                }
                if !kept.isEmpty && !trimmed[end...].contains(where: { $0.hasPrefix(">") }) {
                    skipQuote(until: lines.count)
                    break
                }
            }
            if !kept.isEmpty && (matches(original, line) || outlookHeaders(trimmed, at: i)) {
                skipQuote(until: lines.count)
                break
            }
            if !line.isEmpty || kept.last?.trimmed.isEmpty == false { kept.append(String(lines[i])) }
            i += 1
        }
        if let boundary = signature(in: kept) {
            kept.removeSubrange(boundary...)
            // Gmail often separates the sign-off from the signature with "-- ".
            if let last = kept.lastIndex(where: { !$0.trimmed.isEmpty }), last > 0,
                matches(signOff, kept[last].trimmed), kept[..<last].contains(where: { !$0.trimmed.isEmpty })
            {
                kept.removeSubrange(last...)
            }
        } else if quoted == nil {
            return (originalText, nil)
        }
        let body = kept.joined(separator: "\n").trimmed
        return body.isEmpty ? (originalText, nil) : (body, quoted)
    }

    // A translated attribution can contain an address followed by an unfamiliar verb.
    // Treat it as ambiguous for the forward reader without folding ordinary mail on this evidence.
    private static let possibleAttribution = regex(
        #"(?:^Il .{1,550} ha scritto\s*|<[^<>\s@]+@[^<>\s@]+>[^<>:：]{0,60})[:：]$"#)

    static func replyBoundary(in lines: [String]) -> Int? {
        lines.indices.first { i in
            let line = lines[i]
            if line.hasPrefix(">") || attributionEnd(lines, start: i) != nil || matches(original, line)
                || outlookHeaders(lines, at: i) || matches(possibleAttribution, line)
            {
                return true
            }
            // Gmail sometimes puts just the attribution verb on the following line.
            guard line.hasSuffix(">"), i + 1 < lines.count, lines[i + 1].count <= 60 else { return false }
            return matches(possibleAttribution, line + " " + lines[i + 1])
        }
    }

    private static func attributionEnd(_ lines: [String], start: Int) -> Int? {
        let first = lines[start].prefix(3).lowercased()
        guard ["on ", "le ", "am ", "el "].contains(first) else { return nil }
        var text = ""
        for i in start..<min(lines.count, start + 4) {
            guard !lines[i].isEmpty, lines[i].count <= 600 else { break }
            text += (i == start ? "" : " ") + lines[i]
            if matches(attribution, text) { return i + 1 }
        }
        return nil
    }

    private static func outlookHeaders(_ lines: [String], at i: Int) -> Bool {
        guard lines[i].lowercased().hasPrefix("from:") else { return false }
        let headers = lines[i..<min(lines.count, i + 8)].map { $0.lowercased() }
        return ["sent:", "to:", "subject:"].allSatisfy { prefix in headers.contains { $0.hasPrefix(prefix) } }
    }

    private static func signature(in lines: [String]) -> Int? {
        guard lines.count > 1 else { return nil }
        let start = max(1, lines.count - 24)
        for i in start..<lines.count {
            let line = lines[i].trimmed
            guard !line.isEmpty else { continue }
            if matches(legal, line) { return i }
            if matches(device, line), lines[(i + 1)...].allSatisfy({ $0.trimmed.isEmpty }) { return i }
            let divider = matches(footerMarker, line)
            guard divider || matches(signOff, line) else { continue }
            let tail = lines[(i + 1)...].map(\.trimmed).filter { !$0.isEmpty }
            let footer = tail.prefix { !matches(legal, $0) && !matches(device, $0) }
            guard let first = footer.first, footer.count <= 9, matches(name, first),
                !containsReply(footer, divider: divider)
            else { continue }
            if footer.count == 1 || footer.contains(where: { matches(contact, $0) })
                || (divider && footer.allSatisfy({ matches(name, $0) }))
            {
                if divider, let signed = signOffIndex(in: lines[..<i], matching: first) { return signed }
                return i
            }
        }
        return nil
    }

    // Fold "- Sam" above a signature for Sam Jones. Keep names in a list,
    // even when the sender left blank lines between items.
    private static func signOffIndex(in lines: ArraySlice<String>, matching name: String) -> Int? {
        let markers = "-–—•*"
        guard let last = lines.lastIndex(where: { !$0.trimmed.isEmpty }) else { return nil }
        let line = lines[last].trimmed
        guard let marker = line.first, markers.contains(marker) else { return nil }
        let signed = String(line.dropFirst()).trimmed
        guard signed == name || name.hasPrefix(signed + " "),
            let prior = lines[..<last].last(where: { !$0.trimmed.isEmpty })?.trimmed,
            !prior.hasSuffix(":"), let first = prior.first, !markers.contains(first)
        else { return nil }
        return last
    }

    private static func containsReply(_ footer: ArraySlice<String>, divider: Bool) -> Bool {
        for i in footer.indices {
            let line = footer[i]
            if matches(postscript, line) || line.hasSuffix("?") { return true }
            guard line.contains("?") else { continue }
            let prose = MailRoute.cleaned(line)
            guard prose.contains("?") else { continue }  // URL query string
            // Only allow a promotional question below a divider with a link on
            // the same line or wrapped onto the next one by the mail client.
            guard divider, matches(promotion, prose),
                footer[i...].prefix(2).contains(where: { matches(webLink, $0) })
            else { return true }
        }
        return false
    }
}
