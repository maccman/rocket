import Foundation
import Testing

@testable import Rocket
@testable import RocketCore

@MainActor struct OnboardingTests {
    @Test func onlyNewInboxesStartAtWelcomeAndSamplesCanResumeAfterRelaunch() async throws {
        try await withInbox { m in
            #expect(m.setupStep == .welcome && m.db.mailboxes.isEmpty)
            #expect(m.db.preferences.triageSources?.isEmpty != false && !m.db.mcpEnabled)
            m.deferSetup()
            #expect(m.setupStep == nil && m.item?.sample == true && m.canResumeSetup)
            let deferred = try m.store.load()
            #expect(deferred.preferences.onboarding == .init(.gmail, deferred: true, firstRun: true))
            m.resumeSetup()
            #expect(m.setupStep == .gmail && !m.canResumeSetup)
            let resumed = try m.store.load()
            #expect(resumed.preferences.onboarding == .init(.gmail, firstRun: true))
            m.showSetup(.assistant)
            #expect(m.setupStep == .gmail)
            m.finishSetup(scope: .all)
            #expect(m.setupStep == .gmail)
            m.db = Inbox()  // A database written before setup existed has no progress key.
            m.save()
            let restored = Model(folder: m.store.url.deletingLastPathComponent(), contactPermission: nil)
            defer { restored.stop() }
            #expect(restored.setupStep == nil && restored.db.preferences.onboarding == nil)
            #expect(restored.canResumeSetup)
        }
    }

    @Test func returningFromHelpDoesNotRevealHiddenSamplesUnlessRequested() async throws {
        try await withInbox { m in
            m.db.preferences.onboarding = nil
            m.db.preferences.showSample = false
            m.resumeSetup()
            #expect(m.setupStep == .gmail)
            m.deferSetup()
            #expect(!m.db.preferences.showSample && m.item == nil && m.rows.isEmpty)
            let stored = try m.store.load()
            #expect(!stored.preferences.showSample)
            m.resumeSetup()
            m.showSetup(.welcome)
            m.deferSetup()
            #expect(m.db.preferences.showSample && m.item?.sample == true)
        }
    }

    @Test func unavailableSummariesPreserveThePreviousChoice() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let m = Model(folder: folder, contactPermission: nil, summaries: SummaryQueue(available: { false }))
        defer {
            m.stop()
            try? FileManager.default.removeItem(at: folder)
        }
        m.db.mailboxes = [Mailbox(email: "jamie@example.org", cursor: "1")]
        m.showSetup(.priority)
        m.setupPriority(.local, summaries: nil)
        #expect(m.db.preferences.automaticSummaries == false)
        m.db.preferences.onboarding = .init(.priority)
        for value in [true, false, nil] as [Bool?] {
            m.db.preferences.automaticSummaries = value
            m.setupPriority(.local, summaries: nil)
            #expect(m.db.preferences.automaticSummaries == value)
            // Availability can change between drawing the toggle and pressing Continue.
            m.setupPriority(.local, summaries: false)
            #expect(m.db.preferences.automaticSummaries == value)
        }
    }

    @Test func finderOpensGiveGuidanceDuringSetupAndAttachNormallyAfterwards() async throws {
        try await withInbox { m in
            let folder = m.store.url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("example.txt")
            let json = folder.appendingPathComponent("credentials.json")
            try Data("notes".utf8).write(to: file)
            try Data("fixture".utf8).write(to: json)
            m.handleOpenURL(file)
            #expect(m.error?.contains("Open your inbox") == true && !m.composeImport.busy)
            m.error = nil
            m.showSetup(.gmail)
            m.handleOpenURL(json)
            #expect(m.error?.contains("OAuth") == true && m.composing == nil)
            m.error = nil
            m.deferSetup()
            let sheet = AccountSetup(desktop: nil)
            m.gmailSheet = sheet
            m.handleOpenURL(json)
            #expect(m.error?.contains("OAuth") == true && m.db.drafts.isEmpty && !m.composeImport.busy)
            m.gmailSheet = nil
            m.error = nil
            m.handleOpenURL(file)
            await m.composeImport.job?.value
            #expect(m.error == nil && m.newMessage?.files.map(\.name) == ["example.txt"])
        }
    }

    @Test func connectedProgressAndCompletionPersistWithoutShowingSampleMail() async throws {
        try await withInbox { m in
            m.db.mailboxes = [Mailbox(email: "person@example.org", cursor: "1")]
            m.db.preferences.showSample = false
            m.showSetup(.priority)
            m.setupPriority(.api, summaries: false)
            #expect(m.db.preferences.triage != .api && m.db.preferences.triageSources?.isEmpty != false)
            m.setupPriority(.local, summaries: false)
            #expect(m.db.preferences.triage == .local && !m.automaticSummaries)
            #expect(m.db.preferences.triageSources?.isEmpty != false)
            m.showSetup(.assistant)
            m.deferSetup()
            let deferred = try m.store.load()
            #expect(deferred.preferences.onboarding == .init(.assistant, deferred: true, firstRun: true))
            #expect(!m.db.preferences.showSample && m.rows.isEmpty)
            m.resumeSetup()
            #expect(m.setupStep == .assistant)
            m.showSetup(.inbox)
            #expect(!m.db.mcpEnabled && m.db.preferences.messageHooks == nil)
            m.finishSetup(scope: .all)
            let persisted = try m.store.load()
            #expect(persisted.preferences.onboarding == nil && persisted.preferences.preferAll)
            #expect(m.setupStep == nil && m.inboxScope == .all && m.item == nil)
        }
    }

    @Test func aPendingDownloadCannotEnableTriageForAReplacementMailboxOrEngine() async {
        await withInbox { m in
            let original = Mailbox(email: "jamie@example.org", cursor: "1")
            m.db.mailboxes = [original]
            m.db.preferences.selectTriage(.onDevice)
            let approved = Set(m.db.connections)
            m.db.removeConnection(original.id)
            m.db.mailboxes = [Mailbox(email: original.email, cursor: "2")]
            m.activateDownloadedModel(for: approved)
            #expect(m.db.preferences.triageSources?.isEmpty == true)
            let current = Set(m.db.connections)
            m.db.preferences.selectTriage(.appleIntelligence)
            m.activateDownloadedModel(for: current)
            #expect(m.db.preferences.triageSources?.isEmpty == true)
            m.db.preferences.selectTriage(.onDevice)
            m.activateDownloadedModel(for: current)
            #expect(m.db.preferences.triageSources == [.gmail])
        }
    }

    @Test func skippingNeverGrantsAccessAndReplayingFromHelpPreservesExistingSettings() async {
        await withInbox { m in
            m.db.mailboxes = [Mailbox(email: "jamie@example.org", cursor: "1")]
            m.showSetup(.priority)
            m.skipSetupStep()
            #expect(!m.automaticSummaries && m.setupStep == .assistant)
            m.skipSetupStep()
            #expect(m.setupStep == .inbox && !m.showsAgentNotifications && !m.db.mcpEnabled)
            m.finishSetup(scope: .priority)
            m.db.preferences.automaticSummaries = nil
            m.db.preferences.showAgentNotifications = nil
            m.resumeSetup()
            m.showSetup(.priority)
            m.skipSetupStep()
            m.skipSetupStep()
            #expect(m.summaryMode == .off && m.showsAgentNotifications)
        }
    }

    @Test func acceptsOnlyBoundedDesktopJSONAndKeepsSecretsOutOfProgressAndThePrompt() async throws {
        try await withInbox { m in
            let folder = m.store.url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let local = folder.appendingPathComponent("client.json")
            let setup = AccountSetup(desktop: nil)
            let valid =
                #"{"installed":{"client_id":"demo.apps.googleusercontent.com","client_secret":"private-fixture","project_id":"rocket-test-id"}}"#
            try Data(valid.utf8).write(to: local)
            #expect(setup.importClient { try DesktopClient.readFile(local) })
            #expect(setup.projectID == "rocket-test-id" && setup.canConnect)
            #expect(!GmailGuide.instructions.contains(setup.secret))
            #expect(GmailGuide.instructions.contains(GmailGuide.personal.absoluteString))
            #expect(GmailGuide.instructions.contains(GmailGuide.gmail.absoluteString))
            #expect(GmailGuide.instructions.contains(GmailGuide.people.absoluteString))
            m.showSetup(.gmail)
            m.deferSetup()
            let progress = try JSONEncoder().encode(m.store.load().preferences)
            #expect(!String(decoding: progress, as: UTF8.self).contains(setup.secret))
            #expect(!String(decoding: progress, as: UTF8.self).contains(setup.client))
            let link = folder.appendingPathComponent("alias.json")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: local)
            #expect(throws: Problem.self) { try DesktopClient.readFile(link) }
            #expect(throws: Problem.self) { try DesktopClient.readFile(GmailGuide.gmail) }
            for invalid in [
                valid.replacingOccurrences(of: "installed", with: "web"),
                valid.replacingOccurrences(of: "demo.apps", with: ".apps"), "{}",
                valid + String(repeating: " ", count: 65_536),
            ] {
                try Data(invalid.utf8).write(to: local)
                #expect(!setup.importClient { try DesktopClient.readFile(local) })
                #expect(setup.issue != nil && setup.issue?.localizedDescription.contains(setup.secret) == false)
                #expect(setup.projectID == "rocket-test-id")
            }
            setup.cancel()
            #expect(!setup.canConnect && setup.projectID == nil && setup.secret.isEmpty)
        }
    }

    @Test func signInErrorsAreSpecificOnlyForTheCurrentAttempt() {
        func callback(_ error: String, state: String = "current") -> GoogleAccess.Callback? {
            GoogleAccess.callback("GET /?error=\(error)&state=\(state) HTTP/1.1", state: "current")
        }
        #expect(callback("client_user_mismatch") == .wrongAccount)
        #expect(callback("admin_policy_enforced") == .restricted)
        #expect(callback("org_internal") == .restricted)
        #expect(callback("access_denied") == .denied)
        #expect(callback("untrusted_message") == .denied)
        #expect(callback("client_user_mismatch", state: "old") == nil)
    }

    @Test func deniedGoogleLoginReturnsAFailurePageWithoutExchangingOrEchoingDetails() async throws {
        var response: Task<Data, Error>?
        let login = GoogleLogin(
            transport: Transport { _ in
                Issue.record("A denied sign-in tried to exchange credentials")
                throw SyncFailure.signIn
            }
        ) { url in
            guard let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                let state = fields.first(where: { $0.name == "state" })?.value,
                let redirect = fields.first(where: { $0.name == "redirect_uri" })?.value,
                redirect.hasPrefix("http://127.0.0.1:"),
                let callback = URL(
                    string: redirect + "?state=" + state
                        + "&error=client_user_mismatch&error_description=private-detail")
            else { return false }
            response = Task { try await URLSession.shared.data(from: callback).0 }
            return true
        }
        let timeout = Task {
            try await Task.sleep(for: .seconds(5))
            login.cancel()
        }
        defer { timeout.cancel() }
        do {
            _ = try await login.signIn(id: "demo.apps.googleusercontent.com", secret: "fixture")
            Issue.record("Unexpected sign-in")
        } catch {
            #expect(error.localizedDescription.contains("another account"))
        }
        let request = try #require(response)
        let text = String(decoding: try await request.value, as: UTF8.self)
        #expect(text.contains("did not complete") && !text.contains("finish connecting"))
        #expect(!text.contains("private-detail") && !text.contains("client_user_mismatch"))
    }

    @Test func previewLearnsCorrectionsSupportsUndoAndReadsOnlyTheOpenedThread() async {
        await withInbox { m in
            let box = Mailbox(email: "person@example.org", cursor: "1")
            m.db.mailboxes = [box]
            var item = Item(
                id: box.threadID("one"), source: .gmail, sender: "Ari", title: "Proofs",
                posts: [Post("Ari", "Can you take a look?")],
                destination: .gmail(thread: "one", to: "ari@example.org", messageID: "one", subject: "Proofs"))
            item.mailAccount = box.email
            item.priorityOverride = true
            var old = item
            old.id = box.threadID("earlier")
            old.historyOnly = true
            m.db.items.append(contentsOf: [item, old])
            m.showSetup(.inbox)
            let preview = m.setupPreview(.priority)
            #expect(preview.items == [item] && preview.priority == 1 && preview.all == 1)
            #expect(m.lookup(item.id)?.unread == true)
            m.correctPriority(item, to: false)
            #expect(m.setupPreview(.priority).items.isEmpty && m.setupPreview(.all).all == 1)
            #expect(m.reversal?.priorityID == item.id)
            m.undo()
            #expect(m.setupPreview(.priority).items == [item])
            m.db.preferences.showSample = false
            m.finishSetup(scope: .priority, opening: item)
            #expect(m.item?.id == item.id && m.item?.unread == false && m.lookup(old.id)?.unread == true)
        }
    }

    private func setupTools(_ m: Model, signedIn: Bool = true) throws -> URL {
        let folder = m.store.url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let cli = folder.appendingPathComponent("test-cli")
        let script = """
            #!/bin/sh
            [ "$*" = 'login status' ] || exit 9
            echo '\(signedIn ? "Logged in using ChatGPT" : "Signed out")' >&2
            """
        try script.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        m.messageHooks.installer = MCPInstaller(config: .init(command: cli.path), process: .init(home: folder))
        m.db.preferences.setHookPath(cli.path, for: .codex)
        m.db.mailboxes = [
            Mailbox(email: "first@example.org", cursor: "1"), Mailbox(email: "second@example.org", cursor: "2"),
        ]
        m.showSetup(.assistant)
        return folder
    }

    @Test func writingToolsAloneNeverGrantMailboxAccessOrOverwriteALocalSkill() async throws {
        try await withInbox { m in
            let home = try setupTools(m)
            try await m.setupAssistant(.codex, grant: nil, reports: false)
            #expect(m.setupStep == .inbox && m.db.preferences.agent == .codex && !m.showsAgentNotifications)
            #expect(m.db.mcpAccounts.isEmpty && m.db.preferences.messageHooks == nil)
            let skill = home.appendingPathComponent(".agents/skills/rocket-inbox/SKILL.md")
            let link = home.appendingPathComponent(".local/bin/rocket")
            let manager = FileManager.default
            #expect(manager.isExecutableFile(atPath: link.path) && manager.fileExists(atPath: skill.path))
            try "Local edits".write(to: skill, atomically: true, encoding: .utf8)
            m.showSetup(.assistant)
            let grant = try #require(m.suggestionGrant(for: .codex, account: m.db.mailboxes[1].id))
            await #expect(throws: Problem.self) { try await m.setupAssistant(.codex, grant: grant, reports: true) }
            let original = try String(contentsOf: skill, encoding: .utf8)
            #expect(original == "Local edits" && !m.db.mcpEnabled && !m.showsAgentNotifications)
        }
    }

    @Test func automaticRunsNeedAFreshGrantForExactlyOneActiveAccount() async throws {
        try await withInbox { m in
            _ = try setupTools(m)
            let first = m.db.mailboxes[0].id
            let second = m.db.mailboxes[1].id
            m.db.preferences.mcpAccess = [first.key: .read]
            let grant = try #require(m.suggestionGrant(for: .codex, account: second))
            #expect(m.db.mcpAccounts == [first.key: .read] && m.db.preferences.messageHooks == nil)
            m.db.setPaused(true, for: second)
            #expect(m.suggestionGrant(for: .codex, account: second) == nil)
            await #expect(throws: Problem.self) { try await m.setupAssistant(.codex, grant: grant, reports: true) }
            m.db.setPaused(false, for: second)
            #expect(m.db.mcpAccounts == [first.key: .read] && m.db.preferences.messageHooks == nil)
            try await m.setupAssistant(.codex, grant: grant, reports: true)
            let stored = try m.store.load()
            #expect(stored.mcpAccounts == [first.key: .read, second.key: .update])
            #expect(stored.preferences.messageHooks == [second.key: MessageHook(agent: .codex)])
            #expect(m.suggestionGrant(for: .codex, account: second) == nil)
            #expect(m.setupStep == .inbox)
        }
    }

    @Test func failedLoginCannotInstallToolsOrGrantAccess() async throws {
        try await withInbox { m in
            let home = try setupTools(m, signedIn: false)
            let grant = try #require(m.suggestionGrant(for: .codex, account: m.db.mailboxes[0].id))
            await #expect(throws: Problem.self) { try await m.setupAssistant(.codex, grant: grant, reports: true) }
            #expect(m.setupStep == .assistant && m.db.mcpAccounts.isEmpty && m.db.preferences.messageHooks == nil)
            #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".local/bin/rocket").path))
        }
    }

    @Test func mutingAgentReportsUpdatesCountsWithoutDroppingDeliveryOrTheReportFilter() async {
        await withInbox { m in
            var report = Item(
                id: "report:demo", source: .local, sender: "Agent", title: "Check",
                posts: [Post("Agent", "Ready")], destination: .agent)
            report.bucket = .inbox
            report.pinned = true
            m.db.items = [report]
            m.route = Route(scope: .all)
            #expect(m.overview.unread == 1 && m.db.unreadNotifications == 1 && m.rows.count == 1)
            m.showsAgentNotifications = false
            #expect(m.overview.unread == 0 && m.db.unreadNotifications == 0 && m.rows.isEmpty)
            #expect(m.setupPreview(.all).all == 0)
            m.edit(report.id) { $0.unread = false }
            #expect(m.overview.unread == 0)
            m.edit(report.id) { $0.unread = true }
            #expect(m.overview.unread == 0)
            m.route.filters.reportsOnly = true
            #expect(m.rows.first?.id == report.id)
            m.showsAgentNotifications = true
            #expect(m.overview.unread == 1 && m.db.unreadNotifications == 1)
        }
    }
}
