import Foundation
import SwiftUI
import Synchronization
import Testing

@testable import Rocket
@testable import RocketCore

@Test @MainActor func searchingKeepsTheSavedSidebarMode() async throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(SidebarMode.icons.rawValue, forKey: SidebarMode.preference)
    try await withInbox { model in
        model.db = Inbox()
        let window = ComposerWindow(
            hosting: RootView(model: model).environment(model.photos).defaultAppStorage(defaults)
                .onAppear { model.startSearch() })
        defer { window.close() }
        _ = try await window.focusedEditor()
        #expect(defaults.string(forKey: SidebarMode.preference) == SidebarMode.icons.rawValue)
        model.closeSearch()
        #expect(model.route.page == .inbox)
    }
}

@Test @MainActor func sidebarTintRoundTripsPickerColorsAsOpaqueSRGB() {
    var tint = SidebarTint(rawValue: 0)
    tint.color = Color(.sRGB, red: 1, green: 0.5, blue: 0)
    #expect(tint.rawValue == 0xff8000)

    for rgb in [0x000000, 0xffffff, 0x8068ff, 0x10ae85] {
        tint.color = SidebarTint(rawValue: rgb).color
        #expect(tint.rawValue == rgb)
    }
}

/// Deliberately returns a result even when the caller cancels the task.
@MainActor private final class Pause {
    private var pending: CheckedContinuation<Void, Never>?

    func suspend() async {
        await withCheckedContinuation { pending = $0 }
    }

    func waitUntilSuspended() async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while pending == nil && ContinuousClock.now < deadline { await Task.yield() }
        try #require(pending != nil)
    }

    func resume() {
        pending?.resume()
        pending = nil
    }
}

private func desktopClient() throws -> DesktopClient {
    try DesktopClient.read(
        Data(
            """
            {"installed":{"client_id":"test.apps.googleusercontent.com","client_secret":"fixture","project_id":"fixture-id"}}
            """.utf8))
}

@MainActor private final class Login: GoogleSigningIn {
    var pause: Pause?
    var failure: (any Error)?
    var purpose: GoogleAccess.Purpose?
    var cancelled = false

    func signIn(id: String, secret: String, purpose: GoogleAccess.Purpose) async throws -> Credential {
        #expect(id == "test.apps.googleusercontent.com" && secret == "fixture")
        self.purpose = purpose
        await pause?.suspend()
        if let failure { throw failure }
        return Credential(
            token: "grant", clientID: id, secret: secret, refresh: "refresh",
            scopes: [purpose == .gmail ? GoogleAccess.mail : GoogleAccess.cloud], expiresAt: .distantFuture)
    }

    func cancel() { cancelled = true }
}

@MainActor private final class TriageFixture {
    var credentials: [DecisionAPI: Credential] = [:]
    var reads: [DecisionAPI] = []
    var saves: [DecisionAPI] = []
    var verified: [DecisionCredential] = []
    var verificationFailure: DecisionError?
    var locked = false
    var pause: Pause?
    let login = Login()

    var access: TriageAccess {
        TriageAccess(
            contains: { self.credentials[$0] != nil },
            read: { api in
                self.reads.append(api)
                return try #require(self.credentials[api])
            },
            save: { api, entry in
                self.saves.append(api)
                if self.locked { throw Problem("Can't save fixture") }
                self.credentials[api] = entry
            },
            remove: { api in
                if self.locked { throw Problem("Can't remove fixture") }
                self.credentials[api] = nil
            },
            desktopClient: { nil },
            makeLogin: { self.login },
            session: GeminiSession(transport: Transport { _ in throw DecisionError.offline }),
            verify: { _, credential in
                self.verified.append(credential)
                await self.pause?.suspend()
                if let failure = self.verificationFailure { throw failure }
                return InboxDecision(attention: .action, category: .task, confidence: 1, categoryConfidence: 1)
            })
    }
}

@MainActor struct TriageSettingsTests {
    @Test func checkingSavedKeyReadsOnlyOnRequestAndKeepsConsent() async throws {
        try await withInbox { model in
            let fixture = TriageFixture()
            fixture.credentials[.jev] = Credential(token: "previous")
            let setup = TriageSetup(model: model, access: fixture.access)
            setup.select(.jev)
            setup.setEnabled(true, for: .gmail)
            setup.setEnabled(true, for: .local)
            setup.load()
            #expect(setup.saved && fixture.reads.isEmpty)

            setup.check(save: false)
            await setup.test?.value
            #expect(fixture.reads == [.jev] && fixture.verified == [.key("previous")])
            #expect(fixture.saves.isEmpty && setup.enabled == [.gmail, .local])
            #expect(setup.testResult?.hasPrefix("Sample · Task · Action needed · ") == true)

            setup.replacing = true
            setup.key = "  replacement\n"
            setup.check(save: true)
            await setup.test?.value
            #expect(fixture.credentials[.jev]?.token == "replacement")
            #expect(setup.saved && setup.key.isEmpty && !setup.replacing)
            #expect(setup.enabled.isEmpty)
            let persisted = try model.store.load()
            #expect(persisted.preferences.triageSources == [])
        }
    }

    @Test func closingSettingsWhileVerifyingDiscardsDraftAndKeepsConsent() async throws {
        try await withInbox { model in
            let fixture = TriageFixture()
            fixture.credentials[.jev] = Credential(token: "previous")
            let pause = Pause()
            fixture.pause = pause
            let setup = TriageSetup(model: model, access: fixture.access)
            setup.select(.jev)
            setup.setEnabled(true, for: .gmail)
            setup.replacing = true
            setup.key = "replacement"
            setup.check(save: true)
            let check = try #require(setup.test)
            try await pause.waitUntilSuspended()
            setup.close()
            setup.load()
            pause.resume()
            await check.value
            #expect(fixture.saves.isEmpty && setup.saved && setup.enabled == [.gmail])
            #expect(!setup.testing && setup.key.isEmpty && !setup.replacing)
            #expect(setup.failure == nil && setup.testResult == nil)
        }
    }

    @Test func failedVerificationAndSavePreserveCredentialAndConsent() async {
        await withInbox { model in
            let fixture = TriageFixture()
            fixture.credentials[.openAI] = Credential(token: "original")
            let setup = TriageSetup(model: model, access: fixture.access)
            setup.select(.api)
            model.db.preferences.triageSources = [.gmail]
            setup.replacing = true
            setup.key = "new"
            fixture.verificationFailure = .noKey
            setup.check(save: true)
            await setup.test?.value
            #expect(setup.failure == "Enter an API key without spaces or line breaks.")
            #expect(setup.testResult == nil && fixture.saves.isEmpty)
            #expect(setup.enabled == [.gmail] && setup.saved && setup.replacing)

            fixture.verificationFailure = nil
            fixture.locked = true
            setup.check(save: true)
            await setup.test?.value
            #expect(setup.failure == "Can't save fixture" && setup.testResult == nil)
            #expect(fixture.saves == [.openAI] && fixture.credentials[.openAI]?.token == "original")
            #expect(setup.enabled == [.gmail] && setup.saved && setup.replacing && setup.key == "new")
            setup.cancelReplacement()
            #expect(setup.key.isEmpty && !setup.replacing && setup.failure == nil)
            #expect(setup.enabled == [.gmail])
        }
    }

    @Test(arguments: [false, true])
    func providerSwitchIgnoresLateCheckEvenAfterSwitchingBack(fail: Bool) async throws {
        try await withInbox { model in
            let fixture = TriageFixture()
            let first = Pause()
            fixture.pause = first
            let setup = TriageSetup(model: model, access: fixture.access)
            setup.select(.gemini)
            model.db.preferences.triageSources = [.gmail]
            setup.key = "old"
            setup.check(save: true)
            let old = try #require(setup.test)
            try await first.waitUntilSuspended()

            setup.select(.geminiOAuth)
            #expect(setup.enabled.isEmpty && setup.key.isEmpty && !setup.testing)
            setup.select(.gemini)
            let second = Pause()
            fixture.pause = second
            setup.key = "new"
            setup.check(save: true)
            try await second.waitUntilSuspended()
            fixture.verificationFailure = fail ? .offline : nil
            first.resume()
            await old.value
            #expect(fixture.saves.isEmpty && setup.failure == nil && setup.testResult == nil)
            #expect(setup.testing && setup.key == "new")

            fixture.verificationFailure = nil
            second.resume()
            await setup.test?.value
            #expect(fixture.saves == [.gemini] && fixture.credentials[.gemini]?.token == "new")
            #expect(!setup.testing && setup.testResult != nil)
        }
    }

    @Test func googleProjectAndGrantChangeOnlyAfterSuccessfulSaveAndRemoval() async throws {
        try await withInbox { model in
            let fixture = TriageFixture()
            fixture.credentials[.geminiOAuth] = Credential(token: "old", projectID: "original-id")
            let setup = TriageSetup(model: model, access: fixture.access)
            setup.select(.geminiOAuth)
            #expect(!setup.saved)
            model.db.preferences.geminiProject = "original-id"
            model.db.preferences.triageSources = [.gmail]
            setup.load()
            #expect(setup.saved && fixture.reads.isEmpty)
            setup.replacing = true
            setup.project = ""
            setup.importClient { try desktopClient() }
            #expect(setup.project == "fixture-id")
            setup.project = "  new-project "
            fixture.locked = true
            setup.check(save: true)
            await setup.test?.value
            #expect(fixture.login.purpose == .gemini)
            #expect(fixture.verified == [.google(accessToken: "grant", project: "new-project")])
            #expect(setup.failure == "Can't save fixture")
            #expect(model.db.preferences.geminiProject == "original-id" && setup.enabled == [.gmail])
            #expect(fixture.credentials[.geminiOAuth]?.token == "old")
            setup.cancelReplacement()
            #expect(setup.project == "original-id" && setup.desktop == nil)

            fixture.locked = false
            setup.replacing = true
            setup.importClient { try desktopClient() }
            #expect(setup.project == "original-id")
            setup.project = "new-project"
            setup.check(save: true)
            await setup.test?.value
            #expect(setup.saved && setup.enabled.isEmpty && !setup.replacing)
            #expect(fixture.credentials[.geminiOAuth]?.projectID == "new-project")
            let persisted = try model.store.load()
            #expect(persisted.preferences.geminiProject == "new-project")

            model.db.preferences.triageSources = [.local]
            fixture.locked = true
            setup.remove()
            #expect(setup.failure == "Can't remove fixture" && setup.saved)
            #expect(model.db.preferences.geminiProject == "new-project" && setup.enabled == [.local])
            fixture.locked = false
            setup.remove()
            #expect(fixture.credentials[.geminiOAuth] == nil && !setup.saved)
            #expect(model.db.preferences.geminiProject == nil && setup.enabled.isEmpty)
            #expect(setup.testResult == nil && setup.failure == nil && setup.project.isEmpty)
        }
    }

    @Test func mismatchedGoogleGrantAndCancelledLoginNeverReachVerification() async throws {
        try await withInbox { model in
            let fixture = TriageFixture()
            fixture.credentials[.geminiOAuth] = Credential(
                token: "old", clientID: "fixture", secret: "secret", refresh: "refresh", scopes: [GoogleAccess.cloud],
                expiresAt: .distantFuture, projectID: "another-id")
            model.db.preferences.geminiProject = "original-id"
            let setup = TriageSetup(model: model, access: fixture.access)
            setup.select(.geminiOAuth)
            model.db.preferences.triageSources = [.gmail]
            setup.check(save: false)
            await setup.test?.value
            #expect(setup.failure == DecisionError.noKey.message(for: .geminiOAuth))

            setup.replacing = true
            setup.importClient { try desktopClient() }
            fixture.login.failure = SyncFailure.signIn
            setup.check(save: true)
            await setup.test?.value
            #expect(setup.failure == "Google couldn’t complete sign-in. Check your desktop client and try again.")
            fixture.login.failure = nil
            let pause = Pause()
            fixture.login.pause = pause
            setup.check(save: true)
            let task = try #require(setup.test)
            try await pause.waitUntilSuspended()
            #expect(setup.signingIn)
            setup.cancelTest()
            pause.resume()
            await task.value
            #expect(fixture.login.cancelled && !setup.signingIn && !setup.testing)
            #expect(setup.failure == nil && setup.testResult == nil && setup.enabled == [.gmail])
            #expect(fixture.verified.isEmpty && fixture.saves.isEmpty)
        }
    }
}

private final class AccountFixture: Sendable {
    let mailbox = Mailbox(email: "home@example.org", cursor: "101")
    let tokens = Mutex<[String: String]>([:])
    let grants = Mutex<[String: Credential]>([:])
    let requests = Mutex(0)

    var access: AccountAccess {
        AccountAccess(
            read: { [self] connection, _ in
                if let credential = grants.withLock({ $0[connection.key] }) { return credential }
                let token = tokens.withLock { $0[connection.key] }
                return Credential(token: try #require(token))
            },
            save: { [self] key, credential in
                if credential.token == "locked" { throw Problem("Can't save account") }
                grants.withLock { $0[key] = credential }
                tokens.withLock { $0[key] = credential.token }
            },
            backup: { [self] key in
                let grant = grants.withLock { $0[key] }
                let token = tokens.withLock { $0[key] }
                return { [self] in
                    grants.withLock { $0[key] = grant }
                    tokens.withLock { $0[key] = token }
                }
            },
            remove: { _ in throw Problem("Can't remove account") },
            transport: Transport { [self] request in
                requests.withLock { $0 += 1 }
                switch request.url?.lastPathComponent {
                case "profile":
                    let header = request.value(forHTTPHeaderField: "Authorization")
                    if header == "Bearer disabled" { throw SyncFailure.gmailAPIDisabled(project: 123) }
                    let email = header == "Bearer wrong" ? "other@example.org" : mailbox.email
                    return Data(#"{"emailAddress":"\#(email)","historyId":"101"}"#.utf8)
                case "history": return Data(#"{"historyId":"101"}"#.utf8)
                case "threads", "labels": return Data("{}".utf8)
                default: throw Problem("Unexpected request")
                }
            })
    }
}

@MainActor struct AccountSettingsTests {
    private func withAccount(_ run: (Model, AccountFixture) async throws -> Void) async rethrows {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fixture = AccountFixture()
        let model = Model(folder: folder, contactPermission: nil, access: fixture.access)
        defer {
            model.stop()
            try? FileManager.default.removeItem(at: folder)
        }
        model.db = Inbox()
        try await run(model, fixture)
    }

    @Test func reconnectChecksIdentityAndKeepsTheOriginalAccountOnFailure() async throws {
        try await withAccount { model, fixture in
            let mailbox = fixture.mailbox
            let work = Mailbox(email: "work@example.org", cursor: "202")
            model.db.mailboxes = [mailbox, work]
            model.db.setPaused(true, for: mailbox.id)
            model.db.preferences.selectTriage(.api)
            model.db.preferences.triageSources = [.gmail]
            let original = [mailbox.id.key: "original", work.id.key: "work"]
            fixture.tokens.withLock { $0 = original }
            let setup = AccountSetup(reconnecting: mailbox.id, desktop: nil)
            setup.oauth = false
            var connected = false
            for token in ["wrong", "disabled", "locked"] {
                setup.secret = token
                setup.connect(to: model) { connected = true }
                await setup.task?.value
                #expect(!connected && setup.canConnect && setup.issue != nil)
                if token == "disabled" {
                    #expect((setup.issue as? SyncFailure)?.gmailSetupURL?.query == "project=123")
                } else if token == "locked" {
                    #expect(setup.issue?.localizedDescription == "Can't save account")
                }
                #expect(fixture.tokens.withLock { $0 } == original)
                #expect(model.db.mailboxes == [mailbox, work] && model.paused(mailbox.id))
                #expect(model.db.preferences.triageSources == [.gmail] && model.syncing.isEmpty)
            }

            setup.secret = "  updated\n"
            setup.connect(to: model) { connected = true }
            await setup.task?.value
            try await waitForSync(model)
            #expect(connected && setup.issue == nil && model.issues.isEmpty)
            #expect(model.db.connections == [mailbox.id, work.id] && !model.paused(mailbox.id))
            #expect(fixture.tokens.withLock { $0 } == [mailbox.id.key: "updated", work.id.key: "work"])
            #expect(model.db.preferences.triageSources == [.gmail])

            model.disconnect(mailbox.id)
            #expect(model.error == "Can't remove account")
            #expect(model.db.connections == [mailbox.id, work.id] && model.db.preferences.triageSources == [.gmail])
        }
    }

    @Test func cancellingBrowserSignInDiscardsALateGrant() async throws {
        try await withAccount { model, fixture in
            let pause = Pause()
            let login = Login()
            login.pause = pause
            let setup = AccountSetup(desktop: try desktopClient(), makeLogin: { login })
            #expect(setup.builtIn && setup.canConnect)
            setup.toggleAdvanced()
            #expect(!setup.canConnect)
            setup.importClient { try desktopClient() }
            #expect(setup.canConnect && setup.secret == "fixture")
            setup.oauth = false
            #expect(setup.secret.isEmpty && !setup.canConnect)
            setup.secret = "private"
            setup.toggleAdvanced()
            #expect(setup.secret.isEmpty && setup.oauth && setup.builtIn)
            setup.connect(to: model) { Issue.record("Canceled sign-in dismissed the sheet as connected") }
            let task = try #require(setup.task)
            try await pause.waitUntilSuspended()
            #expect(!setup.canConnect && login.purpose == .gmail)
            setup.cancel()
            pause.resume()
            await task.value
            #expect(login.cancelled && setup.issue == nil && setup.task == nil)
            #expect(fixture.requests.withLock { $0 } == 0 && fixture.tokens.withLock { $0.isEmpty })
            #expect(model.db.connections.isEmpty)
        }
    }

    @Test func addingAnotherMailboxUsesTheImportedClientWithoutChangingTheFirst() async throws {
        try await withAccount { model, fixture in
            let existing = Mailbox(email: "work@example.org", cursor: "203")
            model.db.mailboxes = [existing]
            model.db.preferences.showSample = false
            model.db.preferences.mcpAccess = [existing.id.key: .read]
            fixture.tokens.withLock { $0[existing.id.key] = "original" }
            let configured = try DesktopClient.read(
                Data(
                    #"{"installed":{"client_id":"configured.apps.googleusercontent.com","client_secret":"local"}}"#.utf8
                ))
            let login = Login()
            let setup = AccountSetup(desktop: configured, makeLogin: { login })
            #expect(setup.builtIn)
            #expect(setup.importClient { try desktopClient() })
            #expect(!setup.builtIn && setup.projectID == "fixture-id")
            #expect(!setup.importClient { nil })
            #expect(!setup.importClient { throw Problem("Invalid JSON") })
            #expect(setup.projectID == "fixture-id" && setup.client == "test.apps.googleusercontent.com")
            var connected = false
            setup.connect(to: model) { connected = true }
            await setup.task?.value
            try await waitForSync(model)
            #expect(login.purpose == .gmail && connected && setup.issue == nil)
            let added = try #require(model.db.mailbox(for: fixture.mailbox.email))
            #expect(model.db.mailbox(for: existing.id) == existing && model.db.mailboxes.count == 2)
            #expect(fixture.tokens.withLock { $0 } == [existing.id.key: "original", added.id.key: "grant"])
            #expect(model.db.mcpAccounts == [existing.id.key: .read])
            #expect(model.db.preferences.onboarding == nil)
            setup.cancel()
            #expect(setup.projectID == nil && setup.secret.isEmpty && setup.client.isEmpty)

            // A later reconnect should recover only the client for this mailbox, without a new sign-in.
            let reconnect = AccountSetup(reconnecting: added.id, desktop: configured)
            var ready = false
            reconnect.reuseClient(from: model) { ready = true }
            await reconnect.task?.value
            #expect(ready && !reconnect.builtIn && reconnect.canConnect)
            #expect(reconnect.client == "test.apps.googleusercontent.com" && reconnect.secret == "fixture")
            #expect(reconnect.projectID == "fixture-id")
            reconnect.cancel()
            #expect(reconnect.secret.isEmpty && reconnect.projectID == nil)

            let other = AccountSetup(reconnecting: existing.id, desktop: nil)
            other.reuseClient(from: model) { Issue.record("A temporary token cannot supply a client") }
            await other.task?.value
            #expect(!other.canConnect && other.issue != nil && other.secret.isEmpty)
            #expect(fixture.tokens.withLock { $0 } == [existing.id.key: "original", added.id.key: "grant"])
        }
    }

    @Test func addingTheSameGoogleAccountTwiceKeepsTheExistingMailboxAndGrant() async throws {
        try await withAccount { model, fixture in
            let existing = fixture.mailbox
            model.db.mailboxes = [existing]
            model.db.setPaused(true, for: existing.id)
            fixture.tokens.withLock { $0[existing.id.key] = "original" }
            let login = Login()
            let setup = AccountSetup(desktop: nil, makeLogin: { login })
            try #require(setup.importClient { try desktopClient() })
            setup.connect(to: model) { Issue.record("Connected an existing mailbox twice") }
            let task = try #require(setup.task)
            await task.value
            #expect(setup.issue?.localizedDescription.contains("Manage → Reconnect") == true)
            #expect(setup.canConnect && model.db.mailboxes == [existing] && model.paused(existing.id))
            #expect(fixture.tokens.withLock { $0 } == [existing.id.key: "original"])
            #expect(fixture.grants.withLock { $0.isEmpty })
        }
    }

    @Test func addingAnAccountCannotReadKeychainAndCancellingReconnectDiscardsALateRead() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pause = Pause()
        let box = Mailbox(email: "jamie@example.org", cursor: "123")
        var access = AccountFixture().access
        access.read = { connection, interactive in
            #expect(connection == box.id && interactive)
            await pause.suspend()
            return Credential(token: "unused", clientID: "test.apps.googleusercontent.com", secret: "fixture")
        }
        let model = Model(folder: folder, contactPermission: nil, access: access)
        defer {
            model.stop()
            try? FileManager.default.removeItem(at: folder)
        }
        model.db.mailboxes = [box]
        let adding = AccountSetup(desktop: nil)
        adding.reuseClient(from: model) { Issue.record("New account used another client") }
        #expect(adding.task == nil && !adding.canConnect)
        let reconnect = AccountSetup(reconnecting: box.id, desktop: nil)
        reconnect.reuseClient(from: model) { Issue.record("Cancelled Keychain read completed") }
        let task = try #require(reconnect.task)
        try await pause.waitUntilSuspended()
        reconnect.cancel()
        pause.resume()
        await task.value
        #expect(!reconnect.canConnect && reconnect.secret.isEmpty && reconnect.issue == nil)
    }

    @Test func cancelledSignInCanRetryWithTheSameJSONWithoutSavingAPartialAccount() async throws {
        try await withAccount { model, fixture in
            model.db.preferences.onboarding = .init(.gmail, deferred: true)
            let login = Login()
            let pause = Pause()
            login.pause = pause
            let setup = AccountSetup(desktop: nil, makeLogin: { login })
            setup.importClient { try desktopClient() }
            setup.connect(to: model) { Issue.record("A cancelled sign-in finished") }
            let first = try #require(setup.task)
            try await pause.waitUntilSuspended()
            setup.cancelSignIn()
            pause.resume()
            await first.value
            #expect(login.cancelled && setup.canConnect && setup.projectID == "fixture-id")
            #expect(fixture.tokens.withLock { $0.isEmpty } && model.db.mailboxes.isEmpty)
            login.pause = nil
            setup.connect(to: model) {}
            await setup.task?.value
            try await waitForSync(model)
            #expect(model.db.preferences.onboarding == .init(.priority, deferred: true))
            #expect(!model.db.preferences.showSample && model.db.mailboxes.count == 1)
            model.resumeSetup()
            #expect(model.setupStep == .priority)
        }
    }

    @Test func firstMailboxConnectionClearsHiddenConsentOnlyAfterSave() async throws {
        try await withAccount { model, fixture in
            model.db.preferences.selectTriage(.api)
            model.db.preferences.triageSources = [.gmail, .local]
            let setup = AccountSetup(desktop: nil)
            setup.oauth = false
            setup.secret = "locked"
            setup.connect(to: model) { Issue.record("Failed save dismissed the sheet") }
            await setup.task?.value
            #expect(setup.issue?.localizedDescription == "Can't save account")
            #expect(model.db.connections.isEmpty && model.db.preferences.triageSources == [.gmail, .local])
            setup.secret = "new"
            setup.connect(to: model) {}
            await setup.task?.value
            let mailbox = try #require(model.db.mailboxes.first)
            #expect(mailbox.email == fixture.mailbox.email && model.db.preferences.triageSources == [.local])
            #expect(fixture.tokens.withLock { $0 } == [mailbox.id.key: "new"])
        }
    }
}
