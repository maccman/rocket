import Foundation
import RocketCore
import Testing

@testable import Rocket

@MainActor struct InboxTests {
    private let directory = URL.temporaryDirectory.appending(
        path: UUID().uuidString, directoryHint: .isDirectory)

    private func fresh() throws -> Model {
        try LocalPaths.prepare(directory)
        let model = Model(folder: directory)
        model.resetSamples()
        model.finishWelcome(samples: true)
        return model
    }

    @Test func samplesStayLocalAndSurviveRelaunch() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let m = try fresh()
        #expect(m.db.preferences.triage == .local)
        #expect(m.db.mailboxes.isEmpty)
        #expect(m.db.items.allSatisfy { $0.sample && $0.source == .gmail })
        #expect(m.db.items.contains { $0.id == "sample-trail" })
        let item = try #require(m.lookup("sample-trail"))
        let conversation = Conversation(item: item, linked: [], team: m.db.team)
        #expect(conversation.internalOnly)
        #expect(item.posts.contains { $0.mail?.visibleAttachments.first?.bytes != nil })
        #expect(m.rows.contains { $0.id == item.id })
        m.open(item.id)
        #expect(m.item?.unread == false)
        m.stop()
        let restored = Model(folder: directory)
        #expect(restored.db.preferences.onboarding == nil)
        #expect(restored.lookup(item.id)?.unread == false)
        restored.stop()
    }

    @Test func connectingAndChangingProvidersNeverInheritConsent() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let m = try fresh()
        defer { m.stop() }
        var access = TriageAccess()
        access.contains = { _ in true }
        m.enableSorting(.gemini, consent: .gemini, access: access)
        #expect(!m.sortsNewGmail)
        _ = try m.db.addMailbox(Mailbox(email: "me@studio.example", cursor: "1"))
        m.enableSorting(.gemini, consent: .openAI, access: access)
        #expect(!m.sortsNewGmail)
        m.enableSorting(.gemini, consent: .gemini, access: access)
        #expect(m.sortsNewGmail)
        #expect(m.mailReview == nil)
        #expect(m.db.items.allSatisfy { m.db.candidate($0) == nil })
        m.chooseSorting(.api)
        #expect(!m.sortsNewGmail)
        m.chooseSorting(.gemini)
        #expect(!m.sortsNewGmail)
        access.contains = { _ in false }
        m.enableSorting(.gemini, consent: .gemini, access: access)
        #expect(!m.sortsNewGmail)
        m.chooseSorting(.claude)
        #expect(m.db.preferences.triage == .gemini)
        m.disableSorting()
        #expect(!m.sortsNewGmail)
    }

    @Test func resetKeepsConnectedAccountAndDrafts() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let m = try fresh()
        defer { m.stop() }
        let mailbox = Mailbox(email: "me@studio.example", cursor: "1")
        _ = try m.db.addMailbox(mailbox)
        var draft = MailDraft()
        draft.from = mailbox.email
        draft.text = "Keep me"
        m.db.keep(draft)
        m.open("sample-trail")
        m.resetSamples()
        #expect(m.item == nil)
        #expect(m.db.mailboxes == [mailbox])
        #expect(m.db.drafts.contains { $0.id == draft.id })
    }
}
