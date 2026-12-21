import CryptoKit
import Foundation
import RocketCore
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
}
