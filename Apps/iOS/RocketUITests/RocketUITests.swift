import XCTest

@MainActor final class RocketUITests: XCTestCase {
    private func launch(
        account: Bool = false, summaries: Bool = false, provider: Bool = false, waitingImport: Bool = false
    ) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["ROCKET_TEST_INBOX"] = UUID().uuidString
        if account { app.launchEnvironment["ROCKET_TEST_ACCOUNT"] = "1" }
        if waitingImport { app.launchEnvironment["ROCKET_TEST_IMPORT"] = "1" }
        if provider { app.launchEnvironment["ROCKET_TEST_PROVIDER"] = "1" }
        if summaries { app.launchEnvironment["ROCKET_TEST_SUMMARIES"] = "1" }
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        return app
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // Lists only create visible rows. On small phones and with Dynamic Type,
    // the target can be below the fold before XCTest can even query for it.
    private func reveal(
        _ element: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        for _ in 0..<3 {
            if element.waitForExistence(timeout: 1) { return }
            app.swipeUp()
        }
        XCTAssertTrue(element.waitForExistence(timeout: 2), file: file, line: line)
    }

    func testSettings() {
        let app = launch()
        let sample = app.buttons["Try the sample inbox"]
        XCTAssertTrue(sample.waitForExistence(timeout: 10))
        capture("Welcome")
        sample.tap()
        let mailboxes = app.buttons["mailboxes"]
        XCTAssertTrue(mailboxes.waitForExistence(timeout: 5))
        capture("Inbox")
        mailboxes.tap()
        let settings = app.buttons["Settings"]
        reveal(settings, in: app)
        capture("Mailboxes")
        settings.tap()
        let inbox = app.buttons["Inbox & Appearance"]
        XCTAssertTrue(inbox.waitForExistence(timeout: 5))
        capture("Settings")
        inbox.tap()
        reveal(app.switches["Compact rows"], in: app)
        XCTAssertFalse(app.switches["Check automatically"].exists)
        capture("Inbox preferences")
        app.buttons["BackButton"].firstMatch.tap()
        reveal(app.buttons["Writing"], in: app)
        app.buttons["Writing"].tap()
        XCTAssertTrue(app.navigationBars["Writing"].waitForExistence(timeout: 5))
        capture("Writing")
        app.buttons["BackButton"].firstMatch.tap()
        reveal(app.buttons["Triage"], in: app)
        app.buttons["Triage"].tap()
        XCTAssertTrue(app.navigationBars["Triage"].waitForExistence(timeout: 5))
        capture("Triage")
        app.buttons["BackButton"].firstMatch.tap()
        let privacy = app.buttons["Privacy"]
        reveal(privacy, in: app)
        privacy.tap()
        XCTAssertTrue(app.navigationBars["Privacy"].waitForExistence(timeout: 5))
        for detail in ["including permission to send", "hidden Gmail labels"] {
            let disclosure = app.descendants(matching: .any).matching(
                NSPredicate(format: "label CONTAINS %@", detail)
            ).firstMatch
            reveal(disclosure, in: app)
        }
        capture("Sync privacy")
    }

    private func sampleInbox() -> XCUIApplication {
        let app = launch()
        let sample = app.buttons["Try the sample inbox"]
        XCTAssertTrue(sample.waitForExistence(timeout: 10))
        sample.tap()
        XCTAssertTrue(app.buttons["mailboxes"].waitForExistence(timeout: 5))
        return app
    }

    func testInboxPreferencesSurviveRelaunch() {
        let app = sampleInbox()
        let filter = app.buttons["Filter messages"]
        filter.tap()
        let newest = app.buttons["Newest first"]
        XCTAssertTrue(newest.waitForExistence(timeout: 5))
        newest.tap()
        app.buttons["All"].tap()
        XCUIDevice.shared.press(.home)
        app.terminate()
        app.launch()
        XCTAssertTrue(filter.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["All"].isSelected)
        app.buttons["Priority"].tap()
        filter.tap()
        XCTAssertTrue(newest.waitForExistence(timeout: 5))
        XCTAssertTrue(newest.isSelected)
    }

    func testTeamConversation() {
        let app = sampleInbox()
        app.buttons["thread-sample-trail"].tap()
        let recipients = app.buttons["reply-recipients"]
        XCTAssertTrue(recipients.waitForExistence(timeout: 5))
        capture("Team conversation")
        recipients.tap()
        XCTAssertTrue(app.navigationBars["Team recipients"].waitForExistence(timeout: 5))
        capture("Team recipients")
        app.buttons["Done"].tap()
        let body = app.descendants(matching: .any)["reply-body"].firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        body.tap()
        body.typeText("Let’s check the proofs on Friday.")
        capture("Team draft")
        app.buttons["Simulate send"].tap()
        let undo = app.buttons["Undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 3))
        capture("Undo send")
        undo.tap()
        XCTAssertTrue(app.buttons["Simulate send"].waitForExistence(timeout: 3))
        XCTAssertEqual(body.value as? String, "Let’s check the proofs on Friday.")
    }

    func testSuggestedReply() {
        let app = sampleInbox()
        app.buttons["thread-sample-support"].tap()
        let review = app.buttons["Review suggested reply"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        capture("Team and customer")
        review.tap()
        XCTAssertTrue(app.staticTexts["Suggested reply"].waitForExistence(timeout: 5))
        capture("Customer reply")
        app.buttons["reply-recipients"].tap()
        XCTAssertTrue(app.buttons["Sender only"].waitForExistence(timeout: 5))
        capture("Reply recipients")
        app.buttons["Sender only"].tap()
        XCTAssertTrue(app.staticTexts["Only the sender will receive your reply."].waitForExistence(timeout: 3))
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["reply-recipients"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["reply-recipients"].label.contains("Bcc"))
        capture("Sender only")
    }

    func testNewMessageAndDraftRecovery() {
        let app = sampleInbox()
        app.buttons["New message"].firstMatch.tap()
        let to = app.textFields["compose-To"]
        XCTAssertTrue(to.waitForExistence(timeout: 5))
        to.tap()
        to.typeText("maya")
        let maya = app.buttons["address-maya@studio.example"]
        XCTAssertTrue(maya.waitForExistence(timeout: 5))
        capture("Address suggestions")
        maya.tap()
        app.buttons["Cc / Bcc"].tap()
        let blind = app.textFields["compose-Bcc"]
        XCTAssertTrue(blind.waitForExistence(timeout: 4))
        blind.tap()
        blind.typeText("copy@example.org")
        let subject = app.textFields["compose-subject"]
        subject.tap()
        subject.typeText("Cover proof")
        let message = app.descendants(matching: .any)["compose-body"].firstMatch
        message.tap()
        message.typeText("Does this version work for you?")
        app.buttons["compose-hide-keyboard"].tap()
        capture("Compose")
        app.buttons["Save draft"].tap()
        XCTAssertTrue(app.buttons["mailboxes"].waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["mailboxes"].waitForExistence(timeout: 10))
        app.buttons["mailboxes"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Drafts'")).firstMatch.tap()
        let saved = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Cover proof'")).firstMatch
        // The draft can appear behind the dismissing mailbox sheet.
        XCTAssertTrue(saved.wait(for: \.isHittable, toEqual: true, timeout: 5))
        capture("Drafts")
        saved.tap()
        let recovered = app.descendants(matching: .any)["compose-body"].firstMatch
        XCTAssertTrue(recovered.waitForExistence(timeout: 10))
        XCTAssertEqual(recovered.value as? String, "Does this version work for you?")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'copy@example.org'")).firstMatch.exists)
    }

    func testSearchOpensMatchingMessage() {
        let app = sampleInbox()
        app.buttons["Search mail"].tap()
        let field = app.textFields["Search mail"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("invoice\n")
        let hit = app.buttons.matching(identifier: "thread-sample-support")
        XCTAssertTrue(hit.firstMatch.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(hit.count, 1)
        capture("Search")
        hit.element(boundBy: 1).tap()
        XCTAssertTrue(app.buttons["More actions"].waitForExistence(timeout: 5))
        capture("Search result")
    }

    func testForwardedExchange() {
        let app = sampleInbox()
        app.buttons["mailboxes"].tap()
        let archive = app.buttons["Archive"]
        XCTAssertTrue(archive.waitForExistence(timeout: 5))
        archive.tap()
        let row = app.buttons["thread-sample-forward"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let preview = app.buttons["forward-preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        capture("Forward preview")
        preview.tap()
        let earliest = app.staticTexts["I’d use cotton paper for the letterpress edition."]
        XCTAssertTrue(earliest.waitForExistence(timeout: 5))
        capture("Forwarded messages")
        XCTAssertTrue(app.staticTexts["February 16, 2026"].exists)
        XCTAssertFalse(app.staticTexts["February 15, 2026"].exists)
        app.buttons["Show original"].tap()
        XCTAssertTrue(app.navigationBars["Original message"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["reply-recipients"].waitForExistence(timeout: 5))
        app.buttons["reply-recipients"].tap()
        XCTAssertTrue(app.navigationBars["Team recipients"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["jo@print.example"].exists)
    }

    func testSearchInForwardedMail() {
        let app = sampleInbox()
        app.buttons["Search mail"].tap()
        let field = app.textFields["Search mail"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("letterpress\n")
        let hit = app.buttons["thread-sample-forward"].firstMatch
        XCTAssertTrue(hit.waitForExistence(timeout: 5))
        hit.tap()
        let body = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS 'I’d use cotton paper for the letterpress'")
        ).firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["forward-preview"].exists)
        // The search hit is on the last line, even after wrapping on iPhone SE.
        let recipients = app.buttons["reply-recipients"]
        XCTAssertTrue(recipients.waitForExistence(timeout: 5))
        XCTAssertLessThan(body.frame.maxY, recipients.frame.minY)
        capture("Quoted match")
    }

    func testSnoozeAndUndo() {
        let app = sampleInbox()
        let row = app.buttons["thread-sample-trail"]
        row.swipeLeft(velocity: .slow)
        let snooze = app.buttons["Snooze"]
        XCTAssertTrue(snooze.waitForExistence(timeout: 5))
        snooze.tap()
        let pick = app.buttons["Pick date and time"]
        XCTAssertTrue(pick.waitForExistence(timeout: 5))
        capture("Snooze")
        pick.tap()
        app.buttons["Snooze"].firstMatch.tap()
        let undo = app.buttons["Undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 3))
        undo.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 3))
    }

    func testPeopleAndMessage() {
        let app = sampleInbox()
        app.buttons["mailboxes"].tap()
        reveal(app.buttons["People"], in: app)
        app.buttons["People"].tap()
        let add = app.buttons["Add person"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let name = app.textFields["Name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Willow Park")
        app.textFields["Email address"].tap()
        app.textFields["Email address"].typeText("willow@example.org")
        app.textFields["@handle"].tap()
        app.textFields["@handle"].typeText("willow")
        app.switches["On my team"].switches.firstMatch.tap()
        app.buttons["Save"].tap()
        let person = app.buttons["person-willow"]
        XCTAssertTrue(person.waitForExistence(timeout: 5))
        capture("People")
        person.tap()
        let compose = app.buttons["message-contact"]
        XCTAssertTrue(compose.waitForExistence(timeout: 5))
        capture("Contact")
        compose.tap()
        XCTAssertTrue(app.navigationBars["New Message"].waitForExistence(timeout: 5))
        XCTAssertTrue(
            app.buttons.matching(NSPredicate(format: "label CONTAINS 'willow@example.org'")).firstMatch.exists)
    }

    private func settings(_ app: XCUIApplication) {
        app.buttons["mailboxes"].tap()
        reveal(app.buttons["Settings"], in: app)
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
    }

    func testSummariesAreOptionalAndStayOnDevice() {
        let app = launch(summaries: true)
        let sample = app.buttons["Try the sample inbox"]
        XCTAssertTrue(sample.waitForExistence(timeout: 10))
        sample.tap()
        let invoice = app.buttons["thread-sample-support"]
        XCTAssertTrue(invoice.waitForExistence(timeout: 5))
        invoice.tap()
        XCTAssertTrue(app.buttons["Review suggested reply"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Summarize"].exists)
        XCTAssertFalse(app.buttons["AI Summary"].exists)

        func relaunch() {
            app.terminate()
            app.launch()
            XCTAssertTrue(app.buttons["mailboxes"].waitForExistence(timeout: 10))
        }
        func choices() {
            settings(app)
            let summaries = app.buttons["AI Summaries"]
            reveal(summaries, in: app)
            summaries.tap()
            XCTAssertTrue(app.buttons["summaries-Off"].waitForExistence(timeout: 5))
        }
        func closeSettings() {
            app.buttons["BackButton"].firstMatch.tap()
            app.buttons["Close"].firstMatch.tap()
            XCTAssertTrue(invoice.waitForExistence(timeout: 5))
        }

        relaunch()
        choices()
        XCTAssertTrue(app.buttons["summaries-Off"].isSelected)
        capture("Summaries off")
        app.buttons["summaries-On Request"].tap()
        closeSettings()
        invoice.tap()
        let manual = app.buttons["Summarize"]
        XCTAssertTrue(manual.waitForExistence(timeout: 5))
        capture("Summarize")
        manual.tap()
        XCTAssertTrue(app.navigationBars["AI Summary"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Anna wants to keep the original invoice number."].exists)
        capture("Full summary")
        app.buttons["Close summary"].tap()
        relaunch()
        choices()
        XCTAssertTrue(app.buttons["summaries-On Request"].isSelected)
        app.buttons["summaries-Automatic"].tap()
        reveal(app.switches["Show preview"], in: app)
        capture("Automatic summaries")
        closeSettings()
        invoice.tap()
        let preview = app.buttons["AI Summary"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        capture("Summary preview")
        let latest = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH 'Finance can keep the original invoice number'")).firstMatch
        XCTAssertTrue(latest.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(latest.frame.maxY, app.buttons["reply-recipients"].frame.minY)
        preview.tap()
        XCTAssertTrue(app.buttons["Copy Summary"].waitForExistence(timeout: 5))
        app.buttons["Close summary"].tap()
    }

    func testCloudSortingIsOptIn() {
        let app = sampleInbox()
        settings(app)
        reveal(app.buttons["Triage"], in: app)
        app.buttons["Triage"].tap()
        let choices = ["Local rules", "Apple Intelligence", "Gemini Decision 2", "OpenAI", "Jev"]
        let local = app.buttons["Local rules"]
        XCTAssertTrue(local.waitForExistence(timeout: 5))
        XCTAssertTrue(local.isSelected)
        for name in choices.dropFirst() {
            let option = app.buttons[name]
            reveal(option, in: app)
            XCTAssertFalse(option.isSelected)
        }
        XCTAssertFalse(app.staticTexts["Cloud providers"].exists)
        capture("Sorting choices")
        let gemini = app.buttons["Gemini Decision 2"]
        gemini.tap()
        XCTAssertTrue(app.navigationBars["Gemini Decision 2"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["Cloud project ID"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.secureTextFields["API key"].exists)
        capture("Google Cloud")
        let keyOption = app.segmentedControls.buttons["API key"]
        XCTAssertTrue(keyOption.waitForExistence(timeout: 5))
        keyOption.tap()
        let key = app.secureTextFields["API key"]
        XCTAssertTrue(key.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Test and save"].isEnabled)
        let use = app.buttons["Use for new mail"]
        reveal(use, in: app)
        XCTAssertFalse(use.isEnabled)
        capture("Provider")
        app.buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(local.waitForExistence(timeout: 5))
        XCTAssertTrue(local.isSelected)
        XCTAssertFalse(gemini.isSelected)
    }

    func testTriageChoosesOneMethodOnlyAfterConsent() {
        let app = launch(account: true, provider: true)
        settings(app)
        reveal(app.buttons["Triage"], in: app)
        app.buttons["Triage"].tap()
        let local = app.buttons["Local rules"]
        let gemini = app.buttons["Gemini Decision 2"]
        let openAI = app.buttons["OpenAI"]
        reveal(gemini, in: app)
        XCTAssertTrue(local.isSelected)
        capture("Triage with account")
        gemini.tap()
        let use = app.buttons["Use for new mail"]
        reveal(use, in: app)
        XCTAssertTrue(use.isEnabled)
        capture("Connected provider")
        use.tap()
        let allow = app.buttons["Use Gemini Decision 2"]
        reveal(allow, in: app)
        capture("Triage consent")
        allow.tap()
        XCTAssertTrue(app.navigationBars["Triage"].waitForExistence(timeout: 5))
        XCTAssertTrue(gemini.wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertFalse(local.isSelected)
        XCTAssertFalse(openAI.isSelected)
        capture("Gemini selected")
        openAI.tap()
        reveal(use, in: app)
        use.tap()
        let cancel = app.buttons["Cancel"]
        reveal(cancel, in: app)
        cancel.tap()
        app.buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(gemini.waitForExistence(timeout: 5))
        XCTAssertTrue(gemini.isSelected)
        XCTAssertFalse(openAI.isSelected)
        local.tap()
        XCTAssertTrue(local.wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertFalse(gemini.isSelected)
        XCTAssertFalse(openAI.isSelected)
        app.buttons["BackButton"].firstMatch.tap()
        let triage = app.buttons["Triage"]
        reveal(triage, in: app)
        XCTAssertTrue(triage.label.contains("Local rules") || (triage.value as? String) == "Local rules")
    }

    func testPrivacySearchAndSampleSettings() {
        let app = sampleInbox()
        settings(app)
        app.buttons["Search"].tap()
        XCTAssertTrue(app.navigationBars["Search"].waitForExistence(timeout: 5))
        capture("Search settings")
        app.buttons["BackButton"].firstMatch.tap()
        app.buttons["Privacy"].tap()
        XCTAssertTrue(app.switches["Hide in app switcher"].waitForExistence(timeout: 5))
        capture("Privacy")
        app.buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
        let samples = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Sample Inbox'")).firstMatch
        reveal(samples, in: app)
        XCTAssertTrue(samples.wait(for: \.isHittable, toEqual: true, timeout: 10))
        samples.tap()
        XCTAssertTrue(app.navigationBars["Sample Inbox"].waitForExistence(timeout: 10))
        let reset = app.buttons["Reset samples"]
        reveal(reset, in: app)
        capture("Sample settings")
        reset.tap()
        XCTAssertTrue(app.alerts.buttons["Reset"].waitForExistence(timeout: 5))
        capture("Reset")
        app.alerts.buttons["Cancel"].tap()
        app.buttons["BackButton"].firstMatch.tap()
        reveal(app.buttons["About Rocket"], in: app)
        app.buttons["About Rocket"].tap()
        XCTAssertTrue(app.navigationBars["About Rocket"].waitForExistence(timeout: 5))
        capture("About")
    }

    func testAutomaticImportFailureNeverClaimsTheInboxIsCaughtUp() {
        let app = launch(account: true, waitingImport: true)
        let settings = app.buttons["Review sync settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Continue importing Gmail"].exists)
        XCTAssertFalse(app.staticTexts["You’re all caught up"].exists)
        capture("Sync needs attention")
        settings.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
    }

    func testAccountSyncIncludesBackgroundChecksWithoutExtraSwitches() {
        let app = launch(account: true)
        XCTAssertTrue(app.buttons["mailboxes"].waitForExistence(timeout: 10))
        settings(app)
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'willow@studio.example'")).firstMatch.tap()
        let sync = app.switches["Sync this account"]
        reveal(sync, in: app)
        sync.switches.firstMatch.tap()
        // The test mailbox is deliberately offline. Dismiss the sync error.
        let ok = app.alerts.buttons["OK"]
        XCTAssertTrue(ok.waitForExistence(timeout: 5))
        ok.tap()
        XCTAssertFalse(app.switches["locked-mail"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Last background check"].waitForExistence(timeout: 5))
        let explanation = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS 'first unlock' AND label CONTAINS 'including sending mail'")
        ).firstMatch
        reveal(explanation, in: app)
        capture("Automatic sync")
        sync.switches.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Last background check"].waitForNonExistence(timeout: 5))
    }

    func testAccountRulesAndDisconnect() {
        let app = launch(account: true)
        XCTAssertTrue(app.buttons["mailboxes"].waitForExistence(timeout: 10))
        settings(app)
        let account = app.buttons.matching(NSPredicate(format: "label CONTAINS 'willow@studio.example'")).firstMatch
        XCTAssertTrue(account.waitForExistence(timeout: 5))
        capture("Account list")
        reveal(app.buttons["Triage"], in: app)
        app.buttons["Triage"].tap()
        XCTAssertTrue(app.navigationBars["Triage"].waitForExistence(timeout: 5))
        let rules = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Sorting rules'")).element
        reveal(rules, in: app)
        rules.tap()
        app.buttons["New rule"].tap()
        let sender = app.textFields["Sender address"]
        XCTAssertTrue(sender.waitForExistence(timeout: 5))
        sender.tap()
        sender.typeText("receipts@studio.example")
        capture("New rule")
        app.buttons["Save rule"].tap()
        XCTAssertTrue(app.staticTexts["receipts@studio.example"].waitForExistence(timeout: 5))
        capture("Rules")
        app.buttons["BackButton"].firstMatch.tap()
        app.buttons["BackButton"].firstMatch.tap()
        // Large text can leave the account above the visible part of Settings.
        if !account.waitForExistence(timeout: 1) { app.swipeDown() }
        XCTAssertTrue(account.waitForExistence(timeout: 5))
        account.tap()
        let upgrade = app.buttons["Reconnect for private sign-in"]
        if upgrade.waitForExistence(timeout: 1) {
            capture("Upgrade account")
            upgrade.tap()
            XCTAssertTrue(app.staticTexts["Reconnect Gmail"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["willow@studio.example"].exists)
            XCTAssertFalse(app.segmentedControls["google-account-picker"].exists)
            capture("Reconnect")
            app.buttons["BackButton"].firstMatch.tap()
        }
        reveal(app.switches["Sync this account"], in: app)
        XCTAssertFalse(app.switches["locked-mail"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["Last background check"].exists)
        capture("Paused account")
        let disconnect = app.buttons["Disconnect and remove data"]
        // Scroll to the last row. XCTest can find it below the sheet's visible edge.
        app.swipeUp()
        reveal(disconnect, in: app)
        XCTAssertTrue(disconnect.wait(for: \.isHittable, toEqual: true, timeout: 5))
        capture("Account")
        disconnect.tap()
        let confirm = app.alerts.buttons["Disconnect"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        capture("Disconnect")
        confirm.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        XCTAssertFalse(account.exists)
    }

    func testConnectGmailIntro() {
        let app = launch()
        let setup = app.buttons["Gmail setup"]
        XCTAssertTrue(app.buttons["Try the sample inbox"].waitForExistence(timeout: 10))
        let preview = setup.exists
        (preview ? setup : app.buttons["Connect Gmail"]).tap()
        XCTAssertTrue(app.staticTexts["Add a Gmail account"].waitForExistence(timeout: 5))
        capture("Connect")
        XCTAssertFalse(app.buttons["Import credentials"].exists)
        if preview {
            XCTAssertFalse(app.buttons["Sign in with Google"].exists)
            let sample = app.buttons["sample-from-gmail"]
            reveal(sample, in: app)
            if !sample.isHittable { app.swipeUp() }
            sample.tap()
            XCTAssertTrue(app.buttons["mailboxes"].waitForExistence(timeout: 5))
        } else {
            XCTAssertTrue(app.buttons["Sign in with Google"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["sample-from-gmail"].exists)
            let profiles = app.segmentedControls["google-account-picker"]
            if profiles.exists {
                let first = profiles.buttons.element(boundBy: 0)
                let second = profiles.buttons.element(boundBy: 1)
                XCTAssertTrue(first.isSelected)
                second.tap()
                XCTAssertTrue(second.isSelected)
                XCTAssertFalse(first.isSelected)
                capture("Second sign-in")
            }
        }
    }

    func testTeamMentionsAndSeparateDrafts() {
        let app = sampleInbox()
        app.buttons["thread-sample-support"].tap()
        let body = app.descendants(matching: .any)["reply-body"].firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        body.tap()
        body.typeText("@ma")
        let maya = app.buttons["mention-maya@studio.example"]
        XCTAssertTrue(maya.waitForExistence(timeout: 4))
        capture("Team mentions")
        maya.tap()
        body.typeText("Please check this number against the invoice we sent last month.")
        let privateDraft = "@maya Please check this number against the invoice we sent last month."
        XCTAssertEqual(body.value as? String, privateDraft)
        capture("Long team draft")
        app.buttons["Expand draft"].tap()
        let expanded = app.textViews["expanded-body"]
        XCTAssertTrue(expanded.waitForExistence(timeout: 5))
        XCTAssertEqual(expanded.value as? String, privateDraft)
        capture("Expanded team draft")
        expanded.tap()
        expanded.typeText(" Thanks!")
        app.buttons["close-expanded-draft"].tap()
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        let revised = body.value as? String
        XCTAssertTrue(revised?.contains("Thanks!") == true)
        app.segmentedControls.buttons["Reply"].tap()
        XCTAssertFalse((body.value as? String)?.contains("Please check") == true)
        app.segmentedControls.buttons["Team"].tap()
        XCTAssertEqual(body.value as? String, revised)
    }

    func testComposeMentionAddressesTheDraft() {
        let app = sampleInbox()
        app.buttons["New message"].firstMatch.tap()
        let message = app.descendants(matching: .any)["compose-body"].firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        message.tap()
        message.typeText("Hey @may")
        let maya = app.buttons["mention-maya@studio.example"]
        XCTAssertTrue(maya.waitForExistence(timeout: 4))
        capture("Compose mentions")
        maya.tap()
        XCTAssertEqual(message.value as? String, "Hey @maya ")
        XCTAssertFalse(maya.exists)
        XCTAssertTrue(
            app.buttons.matching(NSPredicate(format: "label CONTAINS 'maya@studio.example'")).firstMatch.exists)
    }

    func testRotateWhileWritingToTheTeam() {
        let app = sampleInbox()
        app.buttons["thread-sample-support"].tap()
        let body = app.descendants(matching: .any)["reply-body"].firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        capture("Portrait conversation")
        body.tap()
        body.typeText("Please review")
        let device = XCUIDevice.shared
        defer { if device.orientation != .portrait { device.orientation = .portrait } }
        device.orientation = .landscapeLeft
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        XCTAssertTrue(app.segmentedControls.buttons["Team"].isSelected)
        XCTAssertEqual(body.value as? String, "Please review")
        capture("Landscape reply")
        XCTAssertTrue(app.buttons["Simulate send"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        device.orientation = .portrait
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        XCTAssertEqual(body.value as? String, "Please review")
    }

    func testPrivateNoteAndConversationDetails() {
        let app = sampleInbox()
        app.buttons["thread-sample-support"].tap()
        let menu = app.buttons["More actions"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        app.buttons["Add private note"].tap()
        let note = app.textViews["Note"]
        XCTAssertTrue(note.waitForExistence(timeout: 5))
        note.tap()
        let text = "Ask Finance about the receipt."
        note.typeText(text)
        capture("Note")
        app.buttons["Save note"].tap()
        XCTAssertTrue(app.staticTexts[text].firstMatch.waitForExistence(timeout: 5))
        capture("Private note")
        // The five-second notice can disappear between finding Dismiss and tapping it.
        XCTAssertTrue(app.buttons["Dismiss"].firstMatch.waitForNonExistence(timeout: 10))
        menu.tap()
        app.buttons["Conversation details"].tap()
        XCTAssertTrue(app.navigationBars["Conversation"].waitForExistence(timeout: 5))
        reveal(app.staticTexts[text].firstMatch, in: app)
        capture("Conversation details")
    }
}
