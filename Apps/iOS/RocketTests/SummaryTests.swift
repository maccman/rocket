import Foundation
import RocketCore
import Testing

@testable import Rocket

@MainActor struct SummaryTests {
    @Test func offNeverPreparesMailAndChangingModeClearsTheQueue() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try LocalPaths.prepare(folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        var availabilityChecks = 0
        let queue = SummaryQueue(
            available: {
                availabilityChecks += 1
                return true
            },
            generate: { _ in
                Issue.record("A cancelled summary should never start")
                return ThreadDigest([])
            })
        let m = Model(folder: folder, contactPermission: nil, summaries: queue)
        m.resetSamples()
        m.finishWelcome(samples: true)
        let invoice = try #require(m.lookup("sample-support"))
        let conversation = m.db.conversation(for: invoice)
        #expect(m.summaryMode == .off)
        #expect(m.summaryRequest(for: conversation) == nil)
        m.prefetchSummary(id: invoice.id)
        #expect(availabilityChecks == 0)
        m.summaryMode = .onRequest
        m.prefetchSummary(id: invoice.id)
        #expect(availabilityChecks == 0)
        let request = try #require(m.summaryRequest(for: conversation))
        #expect(!request.automatic)
        #expect(!request.input.text.contains("Maya"))
        let manual = queue.request(request.input)
        m.summaryMode = .automatic
        #expect(manual.state == .cancelled)
        let automatic = try #require(m.summaryRequest(for: conversation))
        #expect(automatic.automatic)
        let team = try #require(m.lookup("sample-trail"))
        #expect(m.summaryRequest(for: m.db.conversation(for: team)) == nil)
        let prefetch = queue.request(automatic.input, prefetch: true)
        m.summaryMode = .off
        #expect(prefetch.state == .cancelled)
        #expect(queue.cached(automatic.input) == nil)
        #expect(m.summaryRequest(for: conversation) == nil)
        m.stop()
    }

    @Test func preservesExplicitPreferencesAcrossLaunchesAndUpgrades() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try LocalPaths.prepare(folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let legacy = Model(folder: folder, contactPermission: nil)
        legacy.db.preferences.automaticSummaries = false
        #expect(legacy.summaryMode == .off)
        legacy.db.preferences.automaticSummaries = true
        legacy.stop()
        let updated = Model(folder: folder, contactPermission: nil)
        #expect(updated.summaryMode == .automatic)
        updated.showSummaryPreview = false
        updated.summaryMode = .onRequest
        updated.stop()
        let manual = Model(folder: folder, contactPermission: nil)
        #expect(manual.summaryMode == .onRequest)
        #expect(!manual.showSummaryPreview && manual.db.preferences.automaticSummaries == false)
        manual.summaryMode = .off
        manual.stop()
        let disabled = Model(folder: folder, contactPermission: nil)
        #expect(disabled.summaryMode == .off)
        disabled.stop()
    }
}
