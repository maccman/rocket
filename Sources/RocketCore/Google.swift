import Foundation

/// Desktop clients are public clients. No user credentials belong in this file.
package struct DesktopClient: Decodable, Sendable {
    package let id: String
    package let secret: String
    package let projectID: String?
    private enum CodingKeys: String, CodingKey {
        case id = "client_id"
        case secret = "client_secret"
        case projectID = "project_id"
    }

    package static func read(_ data: Data) throws -> DesktopClient {
        struct Download: Decodable { let installed: DesktopClient }
        let client = try? JSONDecoder().decode(Download.self, from: data).installed
        return try validated(id: client?.id, secret: client?.secret, projectID: client?.projectID)
    }

    package static func validated(id: String?, secret: String?, projectID: String?) throws -> DesktopClient {
        guard let id, let secret, id.wholeMatch(of: /[a-zA-Z0-9_-]+\.apps\.googleusercontent\.com/) != nil,
            !secret.trimmed.isEmpty
        else {
            throw Problem("Choose credentials for a Desktop app. A web client, API key or service account won’t work.")
        }
        return DesktopClient(id: id, secret: secret, projectID: projectID)
    }
}

package enum GoogleAccess {
    static func gmailForbidden(_ data: Data) -> SyncFailure {
        guard let error = try? JSON(data: data)["error"] else { return .signIn }
        // Only use structured reasons and the numeric consumer. Never display Google's
        // raw message or open a URL supplied in an error response.
        for detail in error["details"].items where detail["reason"].text == "SERVICE_DISABLED" {
            let metadata = detail["metadata"]
            guard metadata["service"].text == "gmail.googleapis.com" else { continue }
            let consumer = metadata["consumer"].text
            let number = consumer.wholeMatch(of: /projects\/([0-9]+)/).flatMap { UInt64($0.1) }
            return .gmailAPIDisabled(project: number)
        }
        if error["errors"].items.contains(where: { $0["reason"].text == "accessNotConfigured" }) {
            return .gmailAPIDisabled(project: nil)
        }
        return .signIn
    }

    package enum Purpose: Sendable {
        case gmail, gemini

        package var scopes: String {
            switch self {
            case .gmail: GoogleAccess.requestedScopes
            case .gemini: GoogleAccess.cloud
            }
        }

        package func validate(_ granted: Set<String>?) throws {
            switch self {
            case .gmail:
                guard granted?.contains(GoogleAccess.mail) == true else {
                    throw Problem("Gmail access was declined. Sign in again and allow reading and sending mail.")
                }
            case .gemini:
                guard granted?.contains(GoogleAccess.cloud) == true else {
                    throw Problem("Google Cloud access was declined. Sign in again to use Gemini.")
                }
            }
        }
    }

    package static let cloud = "https://www.googleapis.com/auth/cloud-platform"
    package static func validProject(_ id: String) -> Bool {
        (6...30).contains(id.utf8.count) && id.wholeMatch(of: /[a-z][a-z0-9-]*[a-z0-9]/) != nil
    }
    package static let mail = "https://www.googleapis.com/auth/gmail.modify"
    package static let contacts = "https://www.googleapis.com/auth/contacts.readonly"
    package static let otherContacts = "https://www.googleapis.com/auth/contacts.other.readonly"
    package static let profile = "https://www.googleapis.com/auth/userinfo.profile"
    package static func authorization(
        clientID: String, port: UInt16, state: String, challenge: String, purpose: Purpose = .gmail
    )
        throws -> URL
    {
        guard port != 0 else { throw Problem("Can’t start Google sign-in.") }
        return try authorization(
            clientID: clientID, redirect: "http://127.0.0.1:\(port)/", state: state, challenge: challenge,
            purpose: purpose)
    }

    package static func authorization(
        clientID: String, redirect: String, state: String, challenge: String, purpose: Purpose = .gmail,
        loginHint: String? = nil
    ) throws -> URL {
        guard !clientID.isEmpty, !state.isEmpty, !challenge.isEmpty, !redirect.isEmpty,
            var url = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")
        else {
            throw Problem("Can’t start Google sign-in.")
        }
        var parameters = [
            "client_id": clientID, "redirect_uri": redirect, "response_type": "code",
            "scope": purpose.scopes, "code_challenge_method": "S256",
            "code_challenge": challenge, "state": state, "access_type": "offline",
            "prompt": purpose == .gmail ? "select_account consent" : "consent",
        ]
        if purpose == .gmail, let loginHint, !loginHint.isEmpty {
            parameters["login_hint"] = loginHint
            parameters["prompt"] = "consent"
        }
        url.queryItems = parameters.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let result = url.url else { throw Problem("Invalid sign-in URL.") }
        return result
    }

    package enum Callback: Equatable, Sendable {
        case denied
        case wrongAccount
        case restricted
        case granted(String)
    }

    package static func callback(_ line: String, state: String) -> Callback? {
        let parts = line.split(separator: " ")
        guard parts.count == 3, parts[0] == "GET", parts[1].hasPrefix("/?"), parts[2].hasPrefix("HTTP/"),
            let fields = URLComponents(string: String(parts[1]))?.queryItems
        else { return nil }
        return callback(fields, state: state)
    }

    package static func callback(_ fields: [URLQueryItem], state: String) -> Callback? {
        guard !state.isEmpty,
            fields.filter({ $0.name == "state" }).map(\.value) == [state]
        else { return nil }
        if let error = fields.first(where: { $0.name == "error" }) {
            switch error.value {
            case "client_user_mismatch": return .wrongAccount
            case "admin_policy_enforced", "org_internal": return .restricted
            default: return .denied
            }
        }
        let codes = fields.filter({ $0.name == "code" })
        guard codes.count == 1, let value = codes.first?.value, !value.isEmpty else { return nil }
        return .granted(value)
    }

    package static let requestedScopes = [mail, profile, contacts, otherContacts].joined(separator: " ")
}

package struct PhotoContact: Codable, Equatable, Sendable, Identifiable {
    package let email: String
    package let name: String
    package let photo: URL?
    package var id: String { email }
    package init(email: String, name: String, photo: URL? = nil) {
        self.email = email
        self.name = name
        self.photo = photo
    }

    /// Never fetch images supplied in mail or in a directory import.
    package static func trustedPhoto(_ url: URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil,
            let host = url.host?.lowercased()
        else { return false }
        return host.hasSuffix(".googleusercontent.com") || host == "lh3.google.com"
            || host == "www.gstatic.com"
    }

    static func parse(_ person: JSON, account: String? = nil) -> [PhotoContact] {
        func primary(_ field: String) -> JSON? {
            let entries = person[field].items
            return entries.first { $0["metadata"]["primary"].bool } ?? entries.first
        }
        let name = primary("names")?["displayName"].text.trimmed ?? ""
        func usablePhoto(_ value: JSON) -> URL? {
            guard !value["default"].bool, let url = URL(string: value["url"].text), trustedPhoto(url) else {
                return nil
            }
            return url
        }
        let photo = primary("photos").flatMap(usablePhoto) ?? person["photos"].items.lazy.compactMap(usablePhoto).first
        let addresses = account.map { [$0] } ?? person["emailAddresses"].items.map { $0["value"].text }
        return addresses.compactMap {
            guard let email = try? Address.email($0) else { return nil }
            return PhotoContact(email: email, name: name.isEmpty ? email : name, photo: photo)
        }
    }
}

extension Service {
    package func ownProfile(account: String) async throws -> PhotoContact {
        let result = try await request(
            "https://people.googleapis.com/v1/people/me",
            parameters: ["personFields": "names,photos", "sources": "READ_SOURCE_TYPE_PROFILE"])
        guard let profile = PhotoContact.parse(result, account: account).first else {
            throw Problem("Google returned an invalid profile.")
        }
        return profile
    }

    package func googleContacts(other: Bool = false) async throws -> [PhotoContact] {
        let path = other ? "otherContacts" : "people/me/connections"
        let field = other ? "otherContacts" : "connections"
        var parameters = ["pageSize": "1000"]
        parameters[other ? "readMask" : "personFields"] =
            other ? "emailAddresses,photos" : "names,emailAddresses,photos"
        // Other contacts default to CONTACT alone. Ask for the associated profile too.
        let sources = other ? ["READ_SOURCE_TYPE_CONTACT", "READ_SOURCE_TYPE_PROFILE"] : []
        var people: [String: PhotoContact] = [:]
        var ambiguous = Set<String>()
        var seen = Set<String>()
        while true {
            try Task.checkCancellation()
            let result = try await request(
                "https://people.googleapis.com/v1/" + path, parameters: parameters,
                additionalQuery: sources.map { URLQueryItem(name: "sources", value: $0) })
            for person in result[field].items {
                for entry in PhotoContact.parse(person) {
                    if let old = people[entry.email], old != entry { ambiguous.insert(entry.email) }
                    people[entry.email] = entry
                }
            }
            let next = result["nextPageToken"].text
            if next.isEmpty { break }
            guard seen.insert(next).inserted else { throw Problem("Google repeated a page of contacts. Try again.") }
            parameters["pageToken"] = next
        }
        let unique = people.values.filter { !ambiguous.contains($0.email) }
        if other { return unique.filter { $0.photo != nil } }
        return unique.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    func validateGmailIDs(_ messages: [String]) throws {
        guard !messages.isEmpty, messages.count <= 1000,
            messages.allSatisfy({ $0.wholeMatch(of: /[a-zA-Z0-9_-]+/) != nil })
        else { throw Problem("Invalid Gmail message IDs.") }
    }

    /// Only touch messages present when the user acted. A thread-wide modify on
    /// retry could also archive a reply that arrived while Rocket was offline.
    @discardableResult
    func modifyLabels(
        messages: [String], add: [String], remove: [String], allowFallback: @Sendable () async -> Bool = { true }
    ) async throws -> Set<String> {
        try validateGmailIDs(messages)
        var body = [String: [String]]()
        if !add.isEmpty { body["addLabelIds"] = add }
        if !remove.isEmpty { body["removeLabelIds"] = remove }
        guard !body.isEmpty else { return [] }
        if messages.count > 1 {
            do {
                var batch = body
                batch["ids"] = messages
                _ = try await fetch(Self.google + "/messages/batchModify", body: batch)
                return []
            } catch MailError.missing {
                // A deletion while offline must not strand the rest of the batch.
            }
        }
        // A single-message update costs less quota than a batch.
        var missing = Set<String>()
        for id in messages {
            try Task.checkCancellation()
            if messages.count > 1, !(await allowFallback()) { throw CancellationError() }
            do {
                _ = try await fetch(
                    Self.google + "/messages/" + id + "/modify", parameters: ["fields": "id"],
                    body: body)
            } catch MailError.missing {
                missing.insert(id)
            }
        }
        return missing
    }
}
