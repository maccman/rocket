import CryptoKit
import Foundation
import RocketCore
import Synchronization
import Testing

@testable import Rocket

struct SignInTests {
    static let id = "123-example.apps.googleusercontent.com"

    @Test func iOSClientOnly() {
        #expect(GoogleSignIn(clientID: "unconfigured.apps.googleusercontent.com") == nil)
        #expect(GoogleSignIn(clientID: "https://wrong.example") == nil)
        #expect(GoogleSignIn(clientID: "") == nil)
        #expect(GoogleSignIn(clientID: Self.id)?.scheme == "com.googleusercontent.apps.123-example")
    }

    @Test func signInRequiresMatchingBundleConfiguration() {
        var info: [String: Any] = ["GoogleClientID": Self.id]
        #expect(GoogleSignIn.clientID(in: info) == nil)
        info["CFBundleURLTypes"] = [["CFBundleURLSchemes": ["com.googleusercontent.apps.123-other"]]]
        #expect(GoogleSignIn.clientID(in: info) == nil)
        info["CFBundleURLTypes"] = [
            ["CFBundleURLSchemes": ["unrelated"]],
            ["CFBundleURLSchemes": ["com.googleusercontent.apps.123-example"]],
        ]
        #expect(GoogleSignIn.clientID(in: info) == Self.id)
        info["GoogleClientID"] = "unconfigured.apps.googleusercontent.com"
        info["CFBundleURLTypes"] = [["CFBundleURLSchemes": ["com.googleusercontent.apps.unconfigured"]]]
        #expect(GoogleSignIn.clientID(in: info) == nil)
    }

    @Test func bindsTheCodeToTheCurrentAttempt() async throws {
        let attempt = try #require(GoogleSignIn(clientID: Self.id))
        let other = try #require(GoogleSignIn(clientID: Self.id))
        #expect(other.state != attempt.state)
        let url = try attempt.authorization
        let fields = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let values = Dictionary(uniqueKeysWithValues: fields.map { ($0.name, $0.value ?? "") })
        #expect(url.host == "accounts.google.com")
        #expect(values["scope"] == GoogleAccess.requestedScopes)
        #expect(values["state"] == attempt.state)
        #expect(values["redirect_uri"] == "com.googleusercontent.apps.123-example:/oauth2redirect")
        #expect(values["code_challenge_method"] == "S256")
        #expect(values["client_secret"] == nil)
        let response = try #require(URL(string: attempt.redirect + "?code=test%2Bcode&state=" + attempt.state))
        let grant = try await attempt.exchange(
            response,
            using: Transport { request in
                #expect(request.url?.absoluteString == "https://oauth2.googleapis.com/token")
                #expect(request.httpMethod == "POST")
                let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
                let params = try #require(URLComponents(string: "?" + body)?.queryItems)
                let fields = Dictionary(uniqueKeysWithValues: params.map { ($0.name, $0.value ?? "") })
                #expect(fields["client_secret"] == nil)
                #expect(fields["code"] == "test+code")
                #expect(fields["redirect_uri"] == attempt.redirect)
                let verifier = try #require(fields["code_verifier"])
                let hash = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
                    .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                    .replacingOccurrences(of: "=", with: "")
                #expect(hash == values["code_challenge"])
                return Data(
                    """
                    {"access_token":"example","scope":"\(GoogleAccess.mail)","refresh_token":"refresh"}
                    """.utf8)
            })
        #expect(grant.clientID == Self.id)
        #expect(grant.refresh == "refresh")
        #expect(grant.secret == nil)
        let renewed = try await grant.refreshed(
            using: Transport { request in
                let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
                #expect(!body.contains("client_secret"))
                #expect(body.contains("grant_type=refresh_token"))
                return Data(#"{"access_token":"renewed"}"#.utf8)
            })
        #expect(renewed.token == "renewed")
    }

    @Test func rejectsInvalidCallbacksBeforeTokenExchange() async throws {
        let attempt = try #require(GoogleSignIn(clientID: Self.id))
        let redirect = attempt.redirect
        let query = "?state=\(attempt.state)&code=example"
        let mock = Transport { _ in
            Issue.record("An untrusted callback reached the token endpoint.")
            return Data()
        }
        for url in [
            "other:/oauth2redirect" + query,
            "\(attempt.scheme)://host/oauth2redirect" + query,
            "\(attempt.scheme):/wrong" + query,
            redirect + query + "#fragment",
            redirect + "?state=wrong&code=example",
            redirect + query + "&state=" + attempt.state,
            redirect + query + "&code=other",
            redirect + query + "&error=access_denied",
            redirect + "?state=" + attempt.state,
        ] {
            let response = try #require(URL(string: url))
            await #expect(throws: Problem.self) { try await attempt.exchange(response, using: mock) }
        }
    }

    @Test func incompleteGrantsAreRejected() async throws {
        let attempt = try #require(GoogleSignIn(clientID: Self.id))
        let response = try #require(URL(string: attempt.redirect + "?code=example&state=" + attempt.state))
        for grant in [
            #"{"access_token":"test","scope":"profile","refresh_token":"refresh"}"#,
            #"{"access_token":"test","scope":"https://www.googleapis.com/auth/gmail.modify"}"#,
        ] {
            await #expect(throws: Problem.self) {
                try await attempt.exchange(response, using: Transport { _ in Data(grant.utf8) })
            }
        }
    }

    private final class TestVault: Sendable {
        let saved = Mutex<[String: Credential]>([:])
    }

    @MainActor @Test func gmailOnlyGrantConnectsAndRejectsADifferentMailboxOnReconnect() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try LocalPaths.prepare(folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let vault = TestVault()
        let transport = Transport { request in
            let url = try #require(request.url)
            if url.host == "oauth2.googleapis.com" {
                return Data(
                    """
                    {"access_token":"first","expires_in":3600,"scope":"\(GoogleAccess.mail)","refresh_token":"refresh"}
                    """.utf8)
            }
            // No People API requests should run when Google only grants Gmail.
            try #require(url.host == "gmail.googleapis.com")
            let auth = request.value(forHTTPHeaderField: "Authorization")
            switch url.lastPathComponent {
            case "profile":
                let email = auth == "Bearer first" ? "one@example.org" : "two@example.org"
                return Data(#"{"emailAddress":"\#(email)","historyId":"101"}"#.utf8)
            case "threads":
                #expect(auth == "Bearer first")
                return Data("{}".utf8)
            case "history":
                return Data(#"{"historyId":"101"}"#.utf8)
            default: throw Problem("Unexpected Gmail request")
            }
        }
        let access = AccountAccess(
            read: { connection, _ in try #require(vault.saved.withLock { $0[connection.key] }) },
            save: { key, value in vault.saved.withLock { $0[key] = value } },
            remove: { key in vault.saved.withLock { $0[key] = nil } },
            transport: transport)
        let model = Model(folder: folder, contactPermission: nil, access: access)
        defer { model.stop() }
        model.finishWelcome(samples: true)
        let attempt = try #require(GoogleSignIn(clientID: Self.id))
        let response = try #require(URL(string: attempt.redirect + "?code=example&state=" + attempt.state))
        let grant = try await attempt.exchange(response, using: transport)
        try await model.connect(credential: grant)
        let mailbox = try #require(model.db.mailboxes.first)
        #expect(mailbox.email == "one@example.org")
        #expect(!model.db.preferences.showSample)
        #expect(model.photos.google.isEmpty)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !model.syncing.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(model.syncing.isEmpty && model.issues.isEmpty)
        await #expect(throws: Problem.self) {
            try await model.connect(credential: Credential(token: "other"), reconnecting: mailbox.id)
        }
        let stored = try #require(vault.saved.withLock { $0[mailbox.id.key] })
        #expect(stored.clientID == Self.id)
        #expect(stored.refresh == "refresh")
        #expect(stored.secret == nil)
        model.disconnect(mailbox.id)
        #expect(vault.saved.withLock { $0.isEmpty })
        #expect(model.db.mailboxes.isEmpty)
    }
}
