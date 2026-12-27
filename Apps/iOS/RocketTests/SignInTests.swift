import CryptoKit
import Foundation
import RocketCore
import Security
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
        #expect(GoogleClients(info: info).primary?.id == nil)
        info["CFBundleURLTypes"] = [["CFBundleURLSchemes": ["com.googleusercontent.apps.123-other"]]]
        #expect(GoogleClients(info: info).primary?.id == nil)
        info["CFBundleURLTypes"] = [
            ["CFBundleURLSchemes": ["unrelated"]],
            ["CFBundleURLSchemes": ["com.googleusercontent.apps.123-example"]],
        ]
        #expect(GoogleClients(info: info).primary?.id == Self.id)
        info["GoogleClientID"] = "unconfigured.apps.googleusercontent.com"
        info["CFBundleURLTypes"] = [["CFBundleURLSchemes": ["com.googleusercontent.apps.unconfigured"]]]
        #expect(GoogleClients(info: info).primary?.id == nil)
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

    @MainActor @Test func failedInboxSaveCannotStartBackgroundAccess() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try LocalPaths.prepare(folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let vault = TestVault()
        let access = AccountAccess(
            read: { _, _ in throw Problem("Unexpected credential read") },
            save: { key, value in vault.saved.withLock { $0[key] = value } },
            remove: { key in vault.saved.withLock { $0[key] = nil } },
            transport: Transport { request in
                try #require(request.url?.lastPathComponent == "profile")
                return Data(#"{"emailAddress":"one@example.org","historyId":"1"}"#.utf8)
            },
            setLockedAccess: { _, _ in Issue.record("Granted access before saving the mailbox") })
        let model = Model(folder: folder, contactPermission: nil, access: access)
        defer { model.stop() }
        let fm = FileManager.default
        try fm.createDirectory(at: model.store.url, withIntermediateDirectories: true)
        await #expect(throws: Problem.self) { try await model.connect(credential: Credential(token: "first")) }
        #expect(vault.saved.withLock { $0.isEmpty })
        #expect(model.db.mailboxes.isEmpty && model.lockedMail.accounts.isEmpty && model.syncing.isEmpty)
        let box = Mailbox(email: "one@example.org", cursor: "1")
        model.db.mailboxes = [box]
        model.db.setPaused(true, for: box.id)
        model.toggleSync(box.id)
        #expect(model.paused(box.id) && model.lockedMail.accounts.isEmpty && model.syncing.isEmpty)
        try fm.removeItem(at: model.store.url)
    }

    @MainActor
    @Test(.timeLimit(.minutes(1)), arguments: [Data?.none, Data(#"{"token":"previous"}"#.utf8), Data("broken".utf8)])
    func failedReconnectRestoresThePreviousKeychainState(previous: Data?) async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try LocalPaths.prepare(folder)
        let box = Mailbox(email: "one@example.org", cursor: "1")
        defer {
            try? Vault.remove(box.id.key)
            try? FileManager.default.removeItem(at: folder)
        }
        if let previous {
            var query = Vault.query(box.id.key)
            query[kSecValueData as String] = previous
            query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            try #require(SecItemAdd(query as CFDictionary, nil) == errSecSuccess)
        }
        let access = AccountAccess(
            transport: Transport { request in
                switch request.url?.lastPathComponent {
                case "profile": Data(#"{"emailAddress":"one@example.org","historyId":"1"}"#.utf8)
                case "history": Data(#"{"historyId":"1"}"#.utf8)
                case "labels", "threads": Data("{}".utf8)
                default: throw Problem("Unexpected request")
                }
            })
        let model = Model(folder: folder, contactPermission: nil, access: access)
        defer { model.stop() }
        model.db.mailboxes = [box]
        model.db.setPaused(true, for: box.id)
        let fm = FileManager.default
        try fm.createDirectory(at: model.store.url, withIntermediateDirectories: true)
        let replacement = Credential(token: "replacement", scopes: [GoogleAccess.mail])
        await #expect(throws: Problem.self) {
            try await model.connect(credential: replacement, reconnecting: box.id)
        }
        #expect(model.paused(box.id) && model.lockedMail.accounts.isEmpty)
        var query = Vault.query(box.id.key)
        query[kSecReturnData as String] = true
        var data: CFTypeRef?
        #expect(
            SecItemCopyMatching(query as CFDictionary, &data) == (previous == nil ? errSecItemNotFound : errSecSuccess))
        #expect(data as? Data == previous)
        try fm.removeItem(at: model.store.url)
        try await model.connect(credential: replacement, reconnecting: box.id)
        try await waitForMailSync(model)
        #expect(try Vault.get(box.id.key, interactive: false).token == replacement.token)
        #expect(!model.paused(box.id) && model.lockedMail.accounts == [box.id])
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
            case "labels": return Data("{}".utf8)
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
            transport: transport, setLockedAccess: { _, _ in })
        let model = Model(folder: folder, contactPermission: nil, access: access)
        defer { model.stop() }
        model.finishWelcome(samples: true)
        model.appActive = true
        let attempt = try #require(GoogleSignIn(clientID: Self.id))
        let response = try #require(URL(string: attempt.redirect + "?code=example&state=" + attempt.state))
        let grant = try await attempt.exchange(response, using: transport)
        try await model.connect(credential: grant)
        let mailbox = try #require(model.db.mailboxes.first)
        #expect(mailbox.email == "one@example.org")
        #expect(model.lockedMail.accounts == [mailbox.id])
        #expect(!model.db.preferences.showSample)
        #expect(model.photos.google.isEmpty)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !model.syncing.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(model.syncing.isEmpty && model.issues.isEmpty)
        // The first lock can precede the scene's background callback.
        defer { mailbox.id.lastBackgroundCheck = nil }
        try #require(model.db.mailbox(for: mailbox.id)?.readyToPrefetch == true)
        #expect(await model.lockedMail.refresh { true })
        #expect(mailbox.id.lastBackgroundCheck?.locked == true)
        await #expect(throws: Problem.self) {
            try await model.connect(credential: Credential(token: "other"), reconnecting: mailbox.id)
        }
        let stored = try #require(vault.saved.withLock { $0[mailbox.id.key] })
        #expect(stored.clientID == Self.id)
        #expect(stored.refresh == "refresh")
        #expect(stored.secret == nil)
        model.disconnect(mailbox.id)
        #expect(vault.saved.withLock { $0.isEmpty })
        #expect(model.lockedMail.accounts.isEmpty)
        #expect(model.db.mailboxes.isEmpty)
    }
}

extension SignInTests {
    private var personalInfo: [String: Any] {
        let personal = [
            "name": "Personal", "clientID": Self.id, "match": GoogleClients.Client.fingerprint("one@example.org"),
        ]
        let work = [
            "name": "Work", "clientID": "456-work.apps.googleusercontent.com",
            "match": GoogleClients.Client.fingerprint("one@example.net"),
        ]
        return [
            "GoogleClientID": Self.id, "GooglePersonalClients": [personal, work],
            "CFBundleURLTypes": [
                [
                    "CFBundleURLSchemes": [
                        "com.googleusercontent.apps.123-example", "com.googleusercontent.apps.456-work",
                    ]
                ]
            ],
        ]
    }

    @Test func privateClientFollowsMailboxAcrossAddsAndReconnects() async throws {
        let directory = GoogleClients(info: personalInfo)
        let first = Mailbox(email: "one@example.org", cursor: "1")
        let second = Mailbox(email: "one@example.net", cursor: "2")
        let other = Mailbox(email: "other@example.net", cursor: "3")
        #expect(directory.personal)
        #expect(directory.available(for: []).map(\.name) == ["Personal", "Work"])
        #expect(directory.primary?.accepts(" ONE@example.org ") == true)
        #expect(directory.available(for: [first]).map(\.name) == ["Work"])
        #expect(directory.available(for: [second]).map(\.name) == ["Personal"])
        #expect(directory.available(for: [first, second]).isEmpty)
        #expect(directory.available(for: [other], reconnecting: other.id).isEmpty)
        #expect(directory.available(for: [first], reconnecting: second.id).isEmpty)
        let client = try #require(directory.available(for: [first, second], reconnecting: second.id).first)
        #expect(client.name == "Work")
        #expect(!client.accepts(first.email))
        #expect(directory.needsReconnect(second, currentID: "previous-client"))
        #expect(!directory.needsReconnect(second, currentID: nil))
        #expect(!directory.needsReconnect(second, currentID: client.id))
        let attempt = try #require(GoogleSignIn(clientID: client.id, loginHint: second.email))
        let url = try #require(URLComponents(url: attempt.authorization, resolvingAgainstBaseURL: false))
        let fields = Dictionary(uniqueKeysWithValues: (url.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(fields["client_id"] == client.id)
        #expect(fields["redirect_uri"] == "com.googleusercontent.apps.456-work:/oauth2redirect")
        #expect(fields["login_hint"] == second.email)
        #expect(fields["prompt"] == "consent")
        let wrong = try #require(
            URL(
                string: "com.googleusercontent.apps.123-example:/oauth2redirect?state=" + attempt.state
                    + "&code=example"))
        await #expect(throws: Problem.self) {
            try await attempt.exchange(
                wrong,
                using: Transport { _ in
                    Issue.record("A callback from the other account must not reach the network.")
                    return Data()
                })
        }
    }

    @Test func privateConfigurationCannotSilentlyFallBackToSharedSignIn() throws {
        let source = personalInfo
        let entries = try #require(source["GooglePersonalClients"] as? [[String: String]])
        for key in ["clientID", "match", "name"] {
            var info = source
            var duplicate = entries
            duplicate[1][key] = duplicate[0][key]
            info["GooglePersonalClients"] = duplicate
            #expect(GoogleClients(info: info).clients.isEmpty)
        }
        var bad = source
        bad["GooglePersonalClients"] = []
        #expect(GoogleClients(info: bad).primary == nil)
        bad["GooglePersonalClients"] = [["clientID": Self.id, "name": "Private", "match": "invalid"]]
        #expect(GoogleClients(info: bad).primary == nil)
        var missingCallback = source
        missingCallback["CFBundleURLTypes"] = [["CFBundleURLSchemes": ["com.googleusercontent.apps.123-example"]]]
        #expect(GoogleClients(info: missingCallback).clients.isEmpty)
        var shared = source
        shared["GooglePersonalClients"] = nil
        let directory = GoogleClients(info: shared)
        #expect(!directory.personal)
        #expect(directory.available(for: [Mailbox(email: "one@example.org", cursor: "3")]).count == 1)
        #expect(directory.primary?.accepts("any@example.net") == true)
    }

    @MainActor @Test(.timeLimit(.minutes(1))) func replacingATestingGrantPreservesBothMailboxes() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try LocalPaths.prepare(folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let directory = GoogleClients(info: personalInfo)
        let personal = try #require(directory.primary)
        let work = try #require(directory.clients.last)
        let vault = TestVault()
        let prepared = Mutex<[Connection]>([])
        let transport = Transport { request in
            let url = try #require(request.url)
            try #require(url.host == "gmail.googleapis.com")
            let token = request.value(forHTTPHeaderField: "Authorization")
            switch url.lastPathComponent {
            case "profile":
                let email = token == "Bearer work" ? "one@example.net" : "one@example.org"
                return Data(#"{"emailAddress":"\#(email)","historyId":"101"}"#.utf8)
            case "threads", "labels": return Data("{}".utf8)
            case "history": return Data(#"{"historyId":"101"}"#.utf8)
            default: throw Problem("Unexpected Gmail request")
            }
        }
        let access = AccountAccess(
            read: { connection, _ in try #require(vault.saved.withLock { $0[connection.key] }) },
            save: { key, value in vault.saved.withLock { $0[key] = value } },
            backup: { key in
                let original = vault.saved.withLock { $0[key] }
                return { vault.saved.withLock { $0[key] = original } }
            },
            remove: { key in vault.saved.withLock { $0[key] = nil } }, transport: transport,
            setLockedAccess: { id, enabled in
                #expect(enabled && vault.saved.withLock { $0[id.key] != nil })
                prepared.withLock { $0.append(id) }
            })
        let model = Model(folder: folder, contactPermission: nil, access: access)
        defer { model.stop() }
        try await model.connect(credential: Credential(token: "old", clientID: "old-client"))
        try await waitForMailSync(model)
        let first = try #require(model.db.mailbox(for: "one@example.org"))
        #expect(directory.needsReconnect(first, currentID: model.gmailClientIDs[first.id]))
        let secondGrant = Credential(
            token: "work", clientID: work.id, refresh: "B", scopes: [GoogleAccess.mail], expiresAt: .distantFuture)
        await #expect(throws: Problem.self) {
            try await model.connect(credential: secondGrant, matchesAccount: personal.accepts)
        }
        #expect(vault.saved.withLock { $0.count == 1 })
        try await model.connect(credential: secondGrant, matchesAccount: work.accepts)
        try await waitForMailSync(model)
        let second = try #require(model.db.mailbox(for: "one@example.net"))
        await #expect(throws: Problem.self) {
            try await model.connect(credential: secondGrant, reconnecting: first.id, matchesAccount: personal.accepts)
        }
        #expect(vault.saved.withLock { $0[first.id.key]?.token == "old" })
        let migrated = Credential(
            token: "new", clientID: personal.id, refresh: "A", scopes: [GoogleAccess.mail], expiresAt: .distantFuture)
        try await model.connect(credential: migrated, reconnecting: first.id, matchesAccount: personal.accepts)
        try await waitForMailSync(model)
        #expect(!directory.needsReconnect(first, currentID: model.gmailClientIDs[first.id]))
        #expect(model.db.connections == [first.id, second.id])
        model.receiveLockedMail()
        #expect(prepared.withLock { $0 } == [first.id, second.id, first.id])
        #expect(model.lockedMail.accounts == [first.id, second.id])
        #expect(first.threadID("shared") != second.threadID("shared"))
        #expect(vault.saved.withLock { $0[first.id.key]?.refresh == "A" && $0[second.id.key]?.refresh == "B" })
        model.disconnect(second.id)
        #expect(model.lockedMail.accounts == [first.id])
        #expect(model.gmailClientIDs[second.id] == nil)
        #expect(vault.saved.withLock { $0.count == 1 && $0[first.id.key]?.refresh == "A" })
    }
}
