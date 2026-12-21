import Foundation
import RocketCore
import Testing

@testable import Rocket

@MainActor struct TriageTests {
    private let client = "123-example.apps.googleusercontent.com"

    @Test func sortingAlwaysHasOneActiveChoice() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try LocalPaths.prepare(folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let m = Model(folder: folder, contactPermission: nil)
        defer { m.stop() }
        var access = TriageAccess()
        access.contains = { _ in true }
        #expect(m.activeSorting == .local)
        m.enableSorting(.api, consent: .openAI, access: access)
        #expect(m.activeSorting == .local)

        _ = try m.db.addMailbox(Mailbox(email: "hello@studio.example", cursor: "1"))
        m.enableSorting(.api, consent: .openAI, access: access)
        #expect(m.activeSorting == .api)
        m.enableSorting(.jev, consent: .openAI, access: access)
        m.enableSorting(.geminiOAuth, consent: .geminiOAuth, access: access)
        #expect(m.activeSorting == .api)
        access.contains = { $0 != .jev }
        m.enableSorting(.jev, consent: .jev, access: access)
        #expect(m.activeSorting == .api)

        m.enableSorting(.gemini, consent: .gemini, access: access)
        #expect(m.activeSorting == .gemini)
        #expect(m.activeSorting.phoneName == TriageEngine.geminiOAuth.phoneName)
        m.disableSorting()
        #expect(m.activeSorting == .local)
        m.enableSorting(.gemini, access: access)
        #expect(m.activeSorting == .local)
        m.enableSorting(.api, consent: .openAI, access: access)
        m.chooseSorting(.local)
        #expect(m.activeSorting == .local && !m.sortsNewGmail)
    }

    @Test func geminiUsesAnIndependentGrantAndRefreshesWithoutASecret() async throws {
        let attempt = try #require(GoogleSignIn(clientID: client, purpose: .gemini))
        let request = try #require(URLComponents(url: attempt.authorization, resolvingAgainstBaseURL: false))
        let fields = Dictionary(uniqueKeysWithValues: (request.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(fields["scope"] == GoogleAccess.cloud)
        #expect(fields["code_challenge_method"] == "S256")
        let response = try #require(URL(string: attempt.redirect + "?code=example&state=" + attempt.state))
        await #expect(throws: Problem.self) {
            try await attempt.exchange(
                response,
                using: Transport { _ in
                    Data(
                        """
                        {"access_token":"gmail","refresh_token":"first","scope":"\(GoogleAccess.mail)"}
                        """.utf8)
                })
        }
        let transport = Transport { request in
            let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
            #expect(request.url?.host == "oauth2.googleapis.com")
            #expect(!body.contains("client_secret"))
            if body.contains("grant_type=authorization_code") {
                #expect(body.contains("code_verifier="))
                return Data(
                    """
                    {"access_token":"old","scope":"\(GoogleAccess.cloud)","refresh_token":"second","expires_in":1}
                    """.utf8)
            }
            #expect(body.contains("refresh_token=second") && body.contains("grant_type=refresh_token"))
            return Data(#"{"access_token":"new","expires_in":3600}"#.utf8)
        }
        var grant = try await attempt.exchange(response, using: transport)
        #expect(grant.clientID == client && grant.secret == nil)
        grant.projectID = "example-cloud"
        let session = GeminiSession(transport: transport)
        #expect(try await session.access(grant) == .google(accessToken: "new", project: "example-cloud"))
        grant.scopes = [GoogleAccess.mail]
        await #expect(throws: DecisionError.noKey) { try await session.access(grant) }
    }

    @Test func geminiTestsOnlyASampleThenRequiresProviderConsent() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try LocalPaths.prepare(folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let m = Model(folder: folder, contactPermission: nil)
        m.finishWelcome(samples: true)
        _ = try m.db.addMailbox(Mailbox(email: "hello@studio.example", cursor: "1"))
        var vault: [DecisionAPI: Credential] = [:]
        var access = TriageAccess()
        access.contains = { vault[$0] != nil }
        access.save = { vault[$0] = $1 }
        access.read = { try #require(vault[$0]) }
        access.remove = { vault[$0] = nil }
        access.session = GeminiSession(transport: Transport { _ in throw DecisionError.offline })
        let grant = Credential(
            token: "mock", clientID: client, refresh: "refresh", scopes: [GoogleAccess.cloud],
            expiresAt: .distantFuture, projectID: "example-cloud")
        let fixture = Decisions(
            transport: Transport { request in
                #expect(request.url?.host == "aiplatform.googleapis.com")
                #expect(request.url?.path == "/v1beta1/projects/example-cloud/locations/global/decisions")
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer mock")
                #expect(request.value(forHTTPHeaderField: "X-Goog-User-Project") == "example-cloud")
                let payload = try JSONSerialization.jsonObject(with: #require(request.httpBody)) as? [String: Any]
                #expect(payload?["model"] as? String == "gemini-decision-2")
                let input = try #require(payload?["input"] as? String)
                #expect(input.contains("Release approval needed") && !input.contains("studio.example"))
                return Data(
                    """
                    {"answers":{"category":{"type":"choice","choice":"Decision","confidence":0.9},
                    "attention":{"type":"choice","choice":"action","confidence":0.96}}}
                    """.utf8)
            })
        access.verify = { try await fixture.test(api: $0, credential: $1) }
        let sample = try await m.saveProvider(.geminiOAuth, credential: grant, access: access)
        #expect(sample.category == .decision)
        #expect(vault[.geminiOAuth]?.token == "mock" && vault[.gemini] == nil)
        #expect(m.db.preferences.geminiProject == "example-cloud" && !m.sortsNewGmail)
        await #expect(throws: DecisionError.noKey) {
            try await access.test(.geminiOAuth, replacement: nil, project: "wrong-project")
        }
        m.enableSorting(.geminiOAuth, consent: .gemini, access: access)
        #expect(!m.sortsNewGmail)
        m.enableSorting(.geminiOAuth, consent: .geminiOAuth, access: access)
        #expect(m.sortsNewGmail)
        m.stop()
        let restored = Model(folder: folder, contactPermission: nil)
        defer { restored.stop() }
        #expect(restored.db.preferences.triage == .geminiOAuth && restored.sortsNewGmail)
        var failing = access
        failing.verify = { _, _ in throw DecisionError.http(403) }
        var replacement = grant
        replacement.projectID = "other-project"
        await #expect(throws: DecisionError.http(403)) {
            try await restored.saveProvider(.geminiOAuth, credential: replacement, access: failing)
        }
        #expect(restored.sortsNewGmail && vault[.geminiOAuth]?.projectID == "example-cloud")
        _ = try await restored.saveProvider(.geminiOAuth, credential: grant, access: access)
        #expect(!restored.sortsNewGmail)
        restored.enableSorting(.geminiOAuth, consent: .geminiOAuth, access: access)
        try restored.removeProvider(.geminiOAuth, access: access)
        #expect(restored.db.preferences.triage == .local && !restored.sortsNewGmail)
        #expect(vault.isEmpty && restored.db.preferences.geminiProject == nil)
        #expect(restored.db.mailboxes.count == 1)
    }
}
