import Foundation

extension Data {
    package var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
    init?(urlEncoded value: String) {
        var text = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        self.init(base64Encoded: text)
    }
}

enum MailError: LocalizedError {
    case missing
    var errorDescription: String? { "This Gmail item is no longer available." }
}

/// Only the IDs of cached conversations cross into search. Uncached rows are
/// header previews for display, never input to inbox merging or delivery.
package struct GmailSearchPage: Sendable {
    package let ids: [String]
    package let previews: [String: Item]
    package let next: String?
}

extension Service {
    static let google = "https://gmail.googleapis.com/gmail/v1/users/me"

    static let initialInboxSize = 20

    func mailProfile(checking previous: Mailbox?) async throws -> Mailbox {
        let profile = try await request(Self.google + "/profile")
        let email = try Address.email(profile.required("emailAddress"))
        if let previous, previous.email != email {
            throw Problem(
                "Sign in with the Gmail account you’re reconnecting. To use a different address, choose Add Gmail Account."
            )
        }
        return try Mailbox(
            email: email, cursor: profile.required("historyId"), connectionID: previous?.connectionID ?? UUID())
    }

    /// Verify the account before saving credentials. Listing and downloading mail
    /// can then retry without sending the user through OAuth again.
    package func verifiedMailbox(previous: Mailbox?) async throws -> Mailbox {
        var verified = try await mailProfile(checking: previous)
        if let previous { return previous }
        verified.needsInitialPage = true
        return verified
    }

    package func searchGmail(
        _ query: String, mailbox: Mailbox, known: Set<String>, pageToken: String? = nil
    ) async throws -> GmailSearchPage {
        guard !query.trimmed.isEmpty else { throw Problem("Enter a Gmail search.") }
        try Task.checkCancellation()
        // Check the credential belongs to this mailbox before disclosing the query.
        _ = try await mailProfile(checking: mailbox)
        try Task.checkCancellation()
        let limit = Self.continuationSize
        var params = ["q": query.trimmed, "maxResults": String(limit), "fields": "threads(id),nextPageToken"]
        params["pageToken"] = pageToken
        let page = try await request(Self.google + "/threads", parameters: params)
        var seen = Set<String>()
        let ids = try page["threads"].items.prefix(limit).map { try $0.required("id") }
            .filter { seen.insert($0).inserted }
        let previews = try await fetchThreads(ids: seen.subtracting(known), mailbox: mailbox, headersOnly: true)
        let next = page["nextPageToken"].text
        return GmailSearchPage(
            ids: ids.map(mailbox.threadID), previews: Dictionary(uniqueKeysWithValues: previews.map { ($0.id, $0) }),
            next: next.isEmpty || next == pageToken ? nil : next)
    }

    func fetchThreads(ids: Set<String>, mailbox: Mailbox, headersOnly: Bool = false) async throws -> [Item] {
        let threads = try await downloadThreads(ids: ids, account: mailbox.email, headersOnly: headersOnly)
        return threads.map(mailbox.localItem)
    }

    /// Resolve labels before scoping these IDs to a local mailbox. Only
    /// Mailbox.localItem results belong in a batch or a protected download.
    func downloadThreads(ids: Set<String>, account: String, headersOnly: Bool = false) async throws -> [Item] {
        try await withThrowingTaskGroup(of: Item?.self) { group in
            var items = [Item]()
            for (i, id) in ids.enumerated() {
                try Task.checkCancellation()
                if i >= 4, let next = try await group.next(), let item = next { items.append(item) }
                group.addTask {
                    do {
                        guard var item = try await thread(id, account: account, headersOnly: headersOnly) else {
                            return nil
                        }
                        if headersOnly { item.historyOnly = true }
                        return item
                    } catch MailError.missing { return nil }
                }
            }
            for try await item in group { if let item { items.append(item) } }
            return items
        }
    }

    package func thread(_ id: String, account: String, headersOnly: Bool = false) async throws -> Item? {
        guard id.matches(#"^[a-zA-Z0-9_-]+$"#) else { throw Problem("Invalid thread ID.") }
        try Task.checkCancellation()
        let headers = headersOnly ? ["From", "To", "Subject"] : []
        let data = try await request(
            Self.google + "/threads/" + id, parameters: headersOnly ? ["format": "metadata"] : [:],
            additionalQuery: headers.map { URLQueryItem(name: "metadataHeaders", value: $0) })
        // A malformed or mismatched response must not withdraw an existing
        // conversation as if Gmail had explicitly returned 404.
        guard data["id"].text.isEmpty || data["id"].text == id,
            data["messages"].value is [Any], data["messages"].items.allSatisfy({ !$0["id"].text.isEmpty })
        else { throw Problem("Invalid Gmail conversation.") }
        return Self.parseThread(data, id: id, account: account)
    }

    // Rocket sends from the connected primary address, even when another alias is the Gmail default.
    package func mailSender(account: String?, profile: PhotoContact? = nil) async throws -> (
        email: String, name: String?
    ) {
        let settings = try? await request(
            Self.google + "/settings/sendAs", parameters: ["fields": "sendAs(sendAsEmail,isPrimary,displayName)"])
        try Task.checkCancellation()
        let primary = settings?["sendAs"].items.first(where: { $0["isPrimary"].bool })
        // Missing settings shouldn't block a draft from an already verified mailbox.
        let email = try Address.email(primary?["sendAsEmail"].text ?? account ?? "")
        if let account, !account.isEmpty, account != email {
            throw Problem("This draft belongs to another account.")
        }
        if let name = MailDraft.displayName(primary?["displayName"].text, for: email) {
            return (email, name)
        }
        // The primary displayName can be blank. Use only the account owner's profile.
        if let profile, profile.email == email, let name = MailDraft.displayName(profile.name, for: email) {
            return (email, name)
        }
        guard primary != nil else { return (email, nil) }
        let owner = try? await ownProfile(account: email)
        try Task.checkCancellation()
        return (email, MailDraft.displayName(owner?.name, for: email))
    }

    package func deliver(_ draft: MailDraft, senderName: String?, toNames: [String: String] = [:]) async throws
        -> (id: String, thread: String)
    {
        var body = ["raw": try draft.raw(senderName: senderName, toNames: toNames)]
        if let thread = draft.thread { body["threadId"] = thread }
        let response = try await request(Self.google + "/messages/send", body: body)
        return (try response.required("id"), try response.required("threadId"))
    }

    package func lookup(_ draft: MailDraft) async throws -> Item? {
        let result = try await request(
            Self.google + "/messages", parameters: ["q": "in:sent rfc822msgid:\(draft.messageID)"])
        for entry in result["messages"].items {
            if let item = try await thread(entry.required("threadId"), account: draft.from),
                item.posts.contains(where: { draft.matches($0) })
            {
                return item
            }
        }
        return nil
    }

    package func download(_ attachment: MailPart, post: String) async throws -> Data {
        if let bytes = attachment.bytes { return bytes }
        guard [post, attachment.id].allSatisfy({ $0.matches(#"^[a-zA-Z0-9_-]+$"#) }) else {
            throw Problem("Invalid attachment.")
        }
        let response = try await request(Self.google + "/messages/\(post)/attachments/\(attachment.id)")
        guard let bytes = Data(urlEncoded: try response.required("data")) else { throw Problem("Invalid file data.") }
        return bytes
    }

    static func gmailLink(thread: String, account: String) -> URL? {
        guard thread.matches(#"^[a-zA-Z0-9_-]+$"#) else { return nil }
        var url = URLComponents(string: "https://mail.google.com/mail/")
        if !account.isEmpty {
            url?.queryItems = [URLQueryItem(name: "authuser", value: account)]
            if let query = url?.percentEncodedQuery {
                url?.percentEncodedQuery = query.replacingOccurrences(of: "+", with: "%2B")
            }
        }
        url?.fragment = "all/" + thread
        return url?.url
    }
}
