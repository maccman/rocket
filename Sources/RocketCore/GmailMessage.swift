import Foundation

extension Service {
    static func parseThread(_ thread: JSON, id: String, account: String = "") -> Item? {
        var posts = [Post]()
        var firstUnread: String?
        var subject = ""
        for message in thread["messages"].items {
            guard let parsed = GmailMessage(message) else { continue }
            let post = parsed.post
            if firstUnread == nil && !post.mine && post.mail?.hints?.unread == true { firstUnread = post.id }
            posts.append(post)
            subject = parsed.subject
        }
        guard let last = posts.last, let mail = last.mail else { return nil }
        let recipient = (last.mine ? mail.to : mail.replyTo).first ?? ""
        let sender = last.mine ? mail.to.joined(separator: ", ") : last.author
        var item = Item(
            id: "gmail:\(id)", source: .gmail, sender: sender.fallback("Unknown sender"),
            title: subject.fallback("(No subject)"),
            posts: posts, destination: .gmail(thread: id, to: recipient, messageID: mail.messageID, subject: subject),
            link: gmailLink(thread: id, account: account), revision: last.id)
        item.mailAccount = account
        item.initialUnreadPostID = firstUnread
        item.unread = firstUnread != nil
        return item
    }
}

private struct GmailMessage {
    let post: Post
    let subject: String

    init?(_ message: JSON) {
        let id = message["id"].text
        let labels = Set(message["labelIds"].items.map(\.text))
        guard !id.isEmpty, labels.isDisjoint(with: ["DRAFT", "SPAM", "TRASH"]) else { return nil }

        let payload = message["payload"]
        let headers = GmailHeaders(payload["headers"].items)
        let content = GmailContent(payload: payload, snippet: message["snippet"].text)
        let mine = labels.contains("SENT")
        let mail = headers.envelope(labels: labels, content: content)
        let name = headers["from"].components(separatedBy: "<").first?.replacingOccurrences(of: "\"", with: "").trimmed
        let sender = (name ?? "").fallback(mail.from).fallback("Unknown sender")
        let date = Date(timeIntervalSince1970: (Double(message["internalDate"].text) ?? 0) / 1000)
        var post = Post(mine ? "You" : sender, content.body, at: date, mine: mine, id: id)
        post.mail = mail
        self.post = post
        subject = headers["subject"]
    }
}

/// Preserve header order and duplicates. Address lists combine fields, authentication
/// uses the first result, and a repeated brand selector disables the default logo.
private struct GmailHeaders {
    private var values = [String: [String]]()
    private var hasPasscode = false

    init(_ fields: [JSON]) {
        for field in fields {
            let name = field["name"].text.lowercased()
            if name == "otp-token" || name == "one-time-code" {
                // Even an empty or malformed header is enough to withhold the excerpt.
                hasPasscode = true
            } else {
                values[name, default: []].append(field["value"].text)
            }
        }
    }

    subscript(_ name: String) -> String {
        values[name]?.map(\.trimmed).joined(separator: ", ") ?? ""
    }

    func envelope(labels: Set<String>, content: GmailContent) -> Envelope {
        let from = self["from"]
        let addresses = Address.parse(from, strict: true)
        let email = addresses.count == 1 ? addresses[0] : ""
        var names = [String: String]()
        func recipients(_ field: String) -> [String] {
            guard labels.contains("SENT") else { return Address.parse(self[field]) }
            return Address.parse(self[field]) { names[$0] = $1 }
        }
        let to = recipients("to")
        let cc = recipients("cc")
        let reply = Address.parse(self["reply-to"].fallback(from), strict: true)
        let references = (self["references"] + " " + self["in-reply-to"]).split(whereSeparator: \.isWhitespace)
        var mail = Envelope(
            from: email, to: to, cc: cc, replyTo: reply, messageID: self["message-id"],
            references: references.map(String.init), attachments: content.files,
            deliveryID: UUID(uuidString: self["x-rocket-delivery"]))
        if hasPasscode { mail.hasPasscodeHeader = true }
        mail.unquotedHTMLText = content.unquoted
        mail.hints = hints(labels: labels, unsubscribe: content.unsubscribe)
        let tag = self["x-rocket-team-v1"]
        if !tag.isEmpty { mail.teamReference = tag }
        mail.uncertainAudience = ["from", "to", "cc", "bcc", "reply-to"].contains { name in
            let field = self[name]
            return !field.isEmpty && (name == "bcc" || Address.parse(field, strict: true).isEmpty)
        }
        if mail.uncertainAudience == false && !names.isEmpty { mail.recipientNames = names }
        mail.record = RequestRecord.read(self["x-rocket-requests-v1"], body: content.body, recipients: to)
        mail.authenticated = authenticated(email)
        mail.allowsDefaultBrand = allowsDefaultBrand
        return mail
    }

    private func hints(labels: Set<String>, unsubscribe: Bool) -> MailHints {
        let custom = labels.filter(GmailLabels.isCustom)
        return MailHints(
            promoted: labels.contains("CATEGORY_PROMOTIONS"),
            list: !self["list-unsubscribe"].isEmpty || !self["list-id"].isEmpty
                || ["bulk", "list"].contains(self["precedence"].lowercased()),
            automated: ["auto-generated", "auto-replied"].contains(self["auto-submitted"].lowercased())
                || labels.contains("CATEGORY_UPDATES") || labels.contains("CATEGORY_SOCIAL"),
            important: labels.contains("STARRED") || labels.contains("IMPORTANT"),
            starred: labels.contains("STARRED"), inbox: labels.contains("INBOX"), unread: labels.contains("UNREAD"),
            unsubscribe: unsubscribe, labelIDs: custom.isEmpty ? nil : custom)
    }

    private func authenticated(_ email: String) -> Bool {
        let auth = values["authentication-results"]?.first?.lowercased() ?? ""
        let domain = NSRegularExpression.escapedPattern(for: String(email.split(separator: "@").last ?? ""))
        return auth.hasPrefix("mx.google.com;")
            && auth.matches(#"(?s)\bdmarc=pass\b[^;]*\bheader\.from="# + domain + #"(?=[;\s]|$)"#)
    }

    private var allowsDefaultBrand: Bool {
        guard let selectors = values["bimi-selector"] else { return true }
        return selectors.count == 1 && selectors[0].trimmed.matches(#"(?i)^v=BIMI1;\s*s=default\s*;?$"#)
    }
}
