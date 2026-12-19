import Foundation
import Testing

@testable import RocketCore

private func notice(_ run: String, time: TimeInterval) throws -> Item {
    try AgentNotice(
        source: .claude, agent: "Nightly checks", thread: "checks", event: run,
        title: "Test status", body: "Result \(run)", date: Date(timeIntervalSince1970: time)
    ).item()
}

@Test func recurringReportsUseInboxBuckets() throws {
    var db = Inbox()
    let report = try notice("one", time: 1)
    db.items = [Samples.support()]
    #expect(db.receive([report]) == 1)
    #expect(db.items.filter(\.inInbox).count == 2)
    #expect(db.items.filter(\.isNotification).map(\.id) == [report.id])
    for bucket in [Bucket.closed, .later, .hidden] {
        db.items[1].bucket = bucket
        #expect(!db.items[1].inInbox)
    }
    db.items[1].bucket = .closed
    #expect(db.receive([try notice("two", time: 2)]) == 1)
    #expect(db.items.filter(\.inInbox).count == 2)
    #expect(db.items[1].posts.count == 2 && db.items[1].unread)
}

@Test func legacyNotesStayPrivateAcrossRecurringRuns() throws {
    var db = Inbox()
    var report = try notice("one", time: 1)
    report.unread = false
    let before = report
    report.notes = [Post("You", "Private question", mine: true), Post("Claude", "Private answer")]
    #expect(report.posts == before.posts && report.preview == before.preview)
    #expect(report.markdown == before.markdown && report.date == before.date)
    #expect(report.revision == before.revision && !report.unread && report.bucket == before.bucket)
    db.items = [report]
    db.preferences.decisionSources = [.local]
    #expect(db.candidate(report) == db.candidate(before))
    #expect(db.receive([try notice("two", time: 2)]) == 1)
    let loaded = try JSONDecoder().decode(Inbox.self, from: JSONEncoder().encode(db))
    #expect(loaded.items[0].notes.map(\.text) == ["Private question", "Private answer"])
    #expect(loaded.items[0].preview == "Result two")
    #expect(loaded.unreadNotifications == 1)
}

@Test func privateHistoryExcludedFromDrafts() {
    var item = Samples.support()
    let target = Audience.customer(postID: item.posts[0].id)
    item.write("Unsent team post", for: .team)
    item.write("Unsent customer email", for: target)
    item.draft = "Full editor text"
    let messages = item.posts
    item.notes = [Post("Claude", "Private context")]
    #expect(item.posts == messages && item.text(for: target) == "Unsent customer email")
    #expect(item.text(for: .team) == "Unsent team post" && item.draft == "Full editor text")
    let prompt = Agent.draftPrompt(item: item, instruction: "Rewrite", voice: "")
    #expect(!prompt.contains("Private context"))
    #expect(prompt.contains("Full editor text"))
    #expect(!prompt.contains("Unsent team post") && !prompt.contains("Unsent customer email"))
}
