import Foundation
import RocketCore
import SwiftUI

/// Only the reading copy is styled. Never interpret arbitrary Markdown, link
/// labels or HTML from the sender as a trusted link destination.
enum MailTypography {
    static let stylingLimit = 120_000
    private static let emphasis = try! NSRegularExpression(
        pattern:
            #"(?<![\p{L}\p{N}*])(\*{1,2})(?![\s*])([^*\n]{1,400}?)(?:(?<!\s)\1(?![\p{L}\p{N}*])|(?<= )\1(?=[\p{L}\p{N}]))"#
    )
    private static let links = try! NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    private static let listMarker = try! NSRegularExpression(
        pattern: #"^(?:•[ \t]{0,4}|\d{1,3}[.)][ \t]{1,4})"#, options: .anchorsMatchLines)

    /// Most replies can stay in a lightweight SwiftUI Text. Use TextKit only for
    /// hanging indents, paragraph gaps and links with a destination tooltip.
    static func needsTextKit(_ content: AttributedString) -> Bool {
        if content.runs.contains(where: { $0.link != nil }) { return true }
        let text = String(content.characters)
        guard text.utf8.count <= stylingLimit else { return false }
        return text.contains("\n\n") || markerLength(in: text) != nil
    }

    static func markerLength(in line: String) -> Int? {
        listMarker.firstMatch(in: line, range: NSRange(line.startIndex..., in: line))?.range.length
    }

    /// The search index includes folded quotes and signatures. Reveal a hidden match once,
    /// keeping Rocket's request metadata out of the displayed text on both platforms.
    static func readingCopy(
        _ compact: String, of post: Post, mentions: Set<String>, bubble: Bool, search: SearchPhrase?
    ) -> AttributedString {
        let displayed = message(compact, mentions: mentions, bubble: bubble, search: search)
        guard let search else { return displayed }
        let text = String(displayed.characters)
        if search.range(in: text, from: text.startIndex) == nil {
            let full = post.messageText
            if search.range(in: full, from: full.startIndex) != nil {
                return search.highlighted(AttributedString(full))
            }
        }
        return search.highlighted(displayed)
    }

    /// Match against the final display string because mail reflow and emphasis
    /// can move a handle. Chat bubbles keep the original text and line breaks.
    static func message(_ body: String, mentions: Set<String>, bubble: Bool = false, search: SearchPhrase? = nil)
        -> AttributedString
    {
        var result = bubble ? AttributedString(body) : styled(body, search: search)
        guard !mentions.isEmpty else { return result }
        let text = String(result.characters)
        for range in Mention.ranges(in: text, handles: mentions) {
            guard let span = Range(range, in: text),
                let start = AttributedString.Index(span.lowerBound, within: result),
                let end = AttributedString.Index(span.upperBound, within: result)
            else { continue }
            if bubble {
                // Outgoing bubbles already have a saturated blue background.
                result[start..<end].foregroundColor = Color(red: 0.02, green: 0.23, blue: 0.58)
                result[start..<end].backgroundColor = Color(red: 0.87, green: 0.94, blue: 1)
            } else {
                result[start..<end].foregroundColor = Color.letterBlue
            }
        }
        return result
    }

    static func styled(_ body: String, search: SearchPhrase? = nil) -> AttributedString {
        let text = reflow(body)
        guard text.utf8.count <= stylingLimit else { return AttributedString(text) }
        let range = NSRange(text.startIndex..., in: text)
        var result = AttributedString()
        var start = text.startIndex
        for match in emphasis.matches(in: text, range: range) {
            guard let span = Range(match.range, in: text), let inner = Range(match.range(at: 2), in: text) else {
                continue
            }
            result += AttributedString(String(text[start..<span.lowerBound]))
            var strong = AttributedString(String(text[inner]))
            strong.inlinePresentationIntent = .stronglyEmphasized
            result += strong
            start = span.upperBound
        }
        result += AttributedString(String(text[start...]))
        if text.localizedCaseInsensitiveContains("http") {
            linkWebAddresses(in: &result, search: search)
        }
        return result
    }

    private static func linkWebAddresses(in result: inout AttributedString, search: SearchPhrase?) {
        let plain = String(result.characters)
        // Work backwards so replacing a long URL leaves earlier ranges intact.
        for match in links.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)).reversed() {
            guard let span = Range(match.range, in: plain), let url = match.url,
                let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                plain[span].lowercased().hasPrefix(scheme + "://"),
                let lower = AttributedString.Index(span.lowerBound, within: result),
                let upper = AttributedString.Index(span.upperBound, within: result)
            else { continue }
            let before = plain[..<span.lowerBound]
            let bracketed = before.last == "<" && plain[span.upperBound...].first == ">"
            // Only shorten links with surrounding context. Leave standalone URLs,
            // nonstandard authorities and matching search text in full.
            let literal = String(plain[span])
            guard literal.count > 48, let host = url.host,
                literal.lowercased().hasPrefix("https://" + host.lowercased() + "/"),
                bracketed ? before.dropLast().last?.isNewline == false : before.hasSuffix(": "),
                search?.range(in: literal, from: literal.startIndex) == nil
            else {
                result[lower..<upper].link = url
                continue
            }
            var label = AttributedString(host)
            label.link = url
            if bracketed {
                let start = result.characters.index(before: lower)
                let end = result.characters.index(after: upper)
                result.replaceSubrange(start..<end, with: AttributedString("(") + label + AttributedString(")"))
            } else {
                result.replaceSubrange(lower..<upper, with: label)
            }
        }
    }

    static func reflow(_ text: String) -> String {
        guard text.utf8.count <= stylingLimit else { return text }
        var output = ""
        var blank = false
        var wrapped = false
        var inList = false
        var verbatim = false
        var previous = ""
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else {
                blank = true
                wrapped = false
                previous = ""
                continue
            }
            let fence = line.hasPrefix("~~~") || line.hasPrefix("```")
            let pre = verbatim || fence || raw.hasPrefix("    ") || raw.hasPrefix("\t") || line.hasPrefix(">")
            if fence { verbatim.toggle() }
            let bullet = !pre && isBullet(line)
            let list = bullet || markerLength(in: line) != nil
            // Gmail puts long URLs on their own lines even in the middle of a sentence.
            let inlineLink =
                (line.hasPrefix("<https://") && !previous.isEmpty && !previous.contains("://"))
                || (previous.hasSuffix(":") && line.hasPrefix("https://"))
                || (previous.contains("<https://") && (previous.hasSuffix(">") || previous.contains("> "))
                    && line.first?.isLowercase == true)
            let join = (wrapped || inlineLink) && !list && !pre && !line.hasPrefix("--")
            if !output.isEmpty {
                if join { output += " " } else { output += blank && !(inList && list) ? "\n\n" : "\n" }
            }
            if bullet {
                output += "•  " + line.dropFirst().trimmingCharacters(in: .whitespaces)
            } else {
                output += pre ? String(raw) : line
            }
            blank = false
            if !join { inList = list }
            previous = pre ? "" : line
            wrapped =
                !pre && (55...84).contains(line.count) && !line.hasSuffix(":")
                && !line.contains("\t") && !line.contains("://") && !line.hasPrefix("--")
        }
        return output
    }

    private static func isBullet(_ line: String) -> Bool {
        guard let marker = line.first, let next = line.dropFirst().first else { return false }
        return (marker == "-" && (next.isWhitespace || next.isUppercase)) || (marker == "*" && next.isWhitespace)
    }
}
