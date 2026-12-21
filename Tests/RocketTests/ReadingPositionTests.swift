import AppKit
import SwiftUI
import Testing

@testable import Rocket
@testable import RocketCore

private struct SampleReader: View {
    let model: Model

    var body: some View {
        if let item = model.item {
            if item.usesTimeline {
                ConversationView(m: model, item: item).id(item.id).environment(model.photos)
            } else {
                ThreadView(m: model, item: item).id(item.id).environment(model.photos)
            }
        }
    }
}

@MainActor private func timeline(in view: NSView) -> NSScrollView? {
    if let scroll = view as? NSScrollView, scroll.frame.height > 200 { return scroll }
    for child in view.subviews {
        if let scroll = timeline(in: child) { return scroll }
    }
    return nil
}

@MainActor private func waitForRead(_ model: Model) async throws {
    for _ in 0..<60 where model.item?.unread == true {
        try await Task.sleep(for: .milliseconds(50))
    }
    try #require(model.item?.unread == false)
}

@Test @MainActor func recurringReportWaitsForTheReaderWindowToBecomeActive() async throws {
    _ = NSApplication.shared
    try await withInbox { model in
        func report(_ event: String) throws -> Item {
            try AgentNotice(
                source: .local, agent: "Build", thread: "test", event: event, title: "Build \(event)",
                body: "Review \(event)", date: .now
            ).item()
        }
        let first = try report("one")
        model.db = Inbox()
        model.db.receive([first])
        model.open(first.id)
        model.appActive = true
        let reader = SampleReader(model: model)
        let window = ComposerWindow(hosting: reader.environment(\.appearsActive, false))
        defer { window.close() }
        let update = try report("two")
        model.db.receive([update])
        try await Task.sleep(for: .milliseconds(700))
        #expect(model.db.unreadNotifications == 1 && model.item?.lastReadPostID == first.revision)
        window.contentView = NSHostingView(rootView: reader.environment(\.appearsActive, true))
        try await waitForRead(model)
        #expect(model.db.unreadNotifications == 0 && model.item?.lastReadPostID == update.revision)
    }
}

@Test @MainActor func visibleRepliesClearTheSidebarWithoutReopeningOrUndoingMarkUnread() async throws {
    _ = NSApplication.shared
    try await withInbox { model in
        let box = Mailbox(email: "me@example.org", cursor: "1")
        model.db = Inbox()
        model.db.mailboxes = [box]
        model.automaticSummaries = false
        var messages = [[String: Any]]()
        @MainActor func receive(_ id: String, _ body: String) throws {
            messages.append([
                "id": id, "labelIds": ["INBOX", "STARRED", "UNREAD"], "snippet": body,
                "internalDate": String(Int(model.clock.timeIntervalSince1970 * 1000) + messages.count),
                "payload": [
                    "headers": [
                        ["name": "From", "value": "Anna <anna@example.org>"],
                        ["name": "To", "value": box.email], ["name": "Subject", "value": "Invoice"],
                    ]
                ],
            ])
            let parsed = try #require(
                Service.parseThread(JSON(["messages": messages]), id: "invoice", account: box.email))
            let item = box.localItem(parsed)
            model.integrate(MailBatch(mailbox: box, items: [item], initial: false, arrivals: [item.id]))
        }
        try receive("first", String(repeating: "Line item on the original invoice.\n", count: 36))
        model.open(box.threadID("invoice"))
        let notifications = MailNotificationRecorder(model)
        model.appActive = true
        let window = ComposerWindow(hosting: SampleReader(model: model).environment(\.appearsActive, true))
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(150))

        // The reader can regain focus while the system is checking permission.
        model.appActive = false
        notifications.onNextAuthorization = { model.appActive = true }
        try receive("quick", "One more question.")
        try await waitForRead(model)
        // The second reply needs its own time on screen, even if the first
        // alert is still waiting for the reader.
        try receive("second", "Please keep the original invoice number.")
        #expect(model.rows.first?.unread == true && model.overview.priorityUnread == 1)
        try await waitForRead(model)
        await notifications.finish(model)
        #expect(notifications.posted.isEmpty)
        let current = try #require(model.item)
        #expect(current.lastReadPostID == "second")
        #expect(current.posts.last?.mail?.hints?.unread == true)
        #expect(model.rows.first?.unread == false && model.overview.priorityUnread == 0 && model.overview.unread == 0)
        #expect(model.openingUnread == nil && model.undoHistory.isEmpty)

        model.toggleRead(current)
        try await Task.sleep(for: .milliseconds(700))
        #expect(model.rows.first?.unread == true)
        model.undo()
        model.appActive = false
        try receive("third", "One more thing, could you check the date?")
        await notifications.finish(model)
        #expect(notifications.posted.map(\.identifier) == [current.id])
        try await Task.sleep(for: .milliseconds(700))
        #expect(model.rows.first?.unread == true && model.item?.lastReadPostID == "second")
        model.appActive = true
        try await waitForRead(model)
        #expect(model.item?.lastReadPostID == "third")

        try receive("fourth", "Could you also send a receipt?")
        model.toggleRead(try #require(model.item))
        model.undo()
        try await Task.sleep(for: .milliseconds(700))
        #expect(model.item?.unread == true && model.item?.lastReadPostID == "fourth")

        try receive("fifth", "Actually, I found it.")
        try await Task.sleep(for: .milliseconds(100))
        model.back()
        try await Task.sleep(for: .milliseconds(600))
        #expect(model.rows.first?.unread == true && model.rows.first?.lastReadPostID == "fourth")
    }
}

@Test(arguments: [1, 75]) @MainActor
func unreadReplyWaitsUntilTheMessageIsVisibleAboveTheComposer(lines: Int) async throws {
    _ = NSApplication.shared
    try await withInbox { model in
        var item = Samples.support()
        item.notes = []
        item.replyProposal = nil
        item.posts[4].text = String(repeating: "Earlier discussion.\n", count: 60)
        model.db.items = [item]
        model.automaticSummaries = false
        model.open(item.id)
        model.appActive = true
        let window = ComposerWindow(hosting: SampleReader(model: model).environment(\.appearsActive, true))
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(150))
        let host = try #require(window.contentView)
        let scroll = try #require(timeline(in: host))
        let document = try #require(scroll.documentView)
        let previousHeight = document.frame.height
        @MainActor func scrollTo(_ top: CGFloat) {
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: top))
            scroll.reflectScrolledClipView(scroll.contentView)
            NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        }
        scrollTo(60)
        try await Task.sleep(for: .milliseconds(100))
        try #require(abs(scroll.documentVisibleRect.minY - 60) <= 1)
        var reply = item.posts[3]
        reply.id = "more"
        reply.text = String(repeating: "One more question about this invoice.\n", count: lines)
        reply.date = .now
        item.posts.append(reply)
        item.revision = reply.id
        model.merge([item])
        try await Task.sleep(for: .milliseconds(700))
        #expect(model.item?.unread == true)
        #expect(abs(scroll.documentVisibleRect.minY - 60) <= 1)

        let visibleHeight = scroll.documentVisibleRect.height - scroll.contentInsets.bottom
        #expect(scroll.contentInsets.bottom > 80)
        scrollTo(previousHeight - visibleHeight - 15)
        try await Task.sleep(for: .milliseconds(700))
        #expect(model.item?.unread == true)
        scrollTo(min(previousHeight + 180, document.frame.height) - visibleHeight)
        try await waitForRead(model)
        #expect(model.item?.lastReadPostID == reply.id)
    }
}

@Test(arguments: [true, false], [1, 32]) @MainActor
func openAtBottomAndKeepTheReadersPlaceUntilTheySend(unread: Bool, lines: Int) async throws {
    _ = NSApplication.shared
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let model = Model(folder: folder, summaries: SummaryQueue(available: { false }))
    defer {
        model.stop()
        try? FileManager.default.removeItem(at: folder)
    }
    var item = Samples.support()
    item.unread = unread
    item.lastReadPostID = item.posts[0].id
    item.posts[4].text = String(repeating: "A reply after the last unread message.\n", count: 32)
    item.write(Array(repeating: "Checking now", count: lines).joined(separator: "\n"), for: .team)
    model.db.items = [item]
    model.open(item.id)

    let frame = NSRect(x: -5000, y: -5000, width: 720, height: 510)
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: SampleReader(model: model))
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }

    func layout() async throws {
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
    }
    try await layout()
    let scroll = try #require(timeline(in: host))
    let document = try #require(scroll.documentView)
    var gap: CGFloat { document.frame.height + scroll.contentInsets.bottom - scroll.documentVisibleRect.maxY }
    #expect(scroll.contentInsets.bottom > 0)
    #expect(scroll.documentVisibleRect.minY > 0 && abs(gap) <= 1)

    NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
    scroll.contentView.scroll(to: NSPoint(x: 0, y: 60))
    scroll.reflectScrolledClipView(scroll.contentView)
    NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
    NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
    try await layout()
    let previousHeight = document.frame.height
    model.edit(item.id) { $0.posts.append(Post("Blake", "One more question")) }
    try await layout()
    #expect(document.frame.height > previousHeight && abs(scroll.documentVisibleRect.minY - 60) <= 1)

    let draftHeight = scroll.contentInsets.bottom
    let draft = try model.db.conversation(for: #require(model.item)).draft(for: .team)
    try model.queueSend(draft, delay: .seconds(60))
    for _ in 0..<20 {
        try await layout()
        if abs(gap) <= 1 { break }
    }
    #expect(abs(gap) <= 1)
    #expect(scroll.contentInsets.bottom > 0)
    if lines > 1 { #expect(scroll.contentInsets.bottom < draftHeight) }
}

@Test(arguments: [true, false]) @MainActor
func searchScrollsToTheNoteAtItsChronologicalPosition(replyAfterNote: Bool) async throws {
    _ = NSApplication.shared
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let model = Model(folder: folder, summaries: SummaryQueue(available: { false }))
    defer {
        model.stop()
        try? FileManager.default.removeItem(at: folder)
    }
    var item = Samples.support()
    item.posts[1].text = String(repeating: "Follow-up from the team.\n", count: 38)
    let replyTime = item.notes[0].date.addingTimeInterval(replyAfterNote ? 300 : -30)
    item.posts.append(Post("You", String(repeating: "My reply.\n", count: 36), at: replyTime, mine: true))
    model.db.items = [item]
    model.startSearch()
    model.route.query = "legal name"
    model.open(item.id)

    let frame = NSRect(x: -5000, y: -5000, width: 720, height: 510)
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: SampleReader(model: model))
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    func layout(until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        repeat {
            try await Task.sleep(for: .milliseconds(50))
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        } while !ready() && ContinuousClock.now < deadline
    }
    try await layout { timeline(in: host)?.documentView != nil }
    let scroll = try #require(timeline(in: host))
    let document = try #require(scroll.documentView)
    var top: CGFloat { scroll.documentVisibleRect.minY }
    var gap: CGFloat { document.frame.height + scroll.contentInsets.bottom - scroll.documentVisibleRect.maxY }
    try await layout { top < 110 && gap > 1000 }
    #expect(top < 110)
    #expect(gap > 1000)
    model.route.query = "invoice number"
    try await layout { top > 550 && gap > 400 }
    let finance = top
    #expect(finance > 550)
    #expect(gap > 400)
    let search = try #require(model.readerSearch)
    model.selectedMatch = search.adjacent(-1)
    try await layout { top > finance + 100 }
    #expect(top > finance + 100)
    if replyAfterNote {
        #expect(gap > 300)
    } else {
        #expect(abs(gap) <= 1)
    }
    model.selectedMatch = search.current.id
    try await layout { abs(top - finance) <= 1 }
    #expect(abs(top - finance) <= 1)
}

@Test(arguments: [true, false]) @MainActor
func summaryArrivalKeepsTheLatestReplyVisibleUnlessReadingHistory(atBottom: Bool) async throws {
    _ = NSApplication.shared
    let release = AsyncStream<Void>.makeStream()
    let queue = SummaryQueue(
        available: { true },
        generate: { _ in
            for await _ in release.stream {}
            return ThreadDigest([
                "Anna asked about the invoice.", "The due date is Friday.", "The number stays the same.",
            ])
        })
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let model = Model(folder: folder, summaries: queue)
    model.summaryMode = .automatic
    defer {
        release.continuation.finish()
        model.stop()
        try? FileManager.default.removeItem(at: folder)
    }
    var item = Samples.support()
    item.notes = []
    item.replyProposal = nil
    if !atBottom { item.posts[3].text = String(repeating: "Invoice details.\n", count: 35) }
    model.db.items = [item]
    model.open(item.id)

    let frame = NSRect(x: -5000, y: -5000, width: 720, height: 700)
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: SampleReader(model: model))
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }

    func layout() async throws {
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
    }
    try await layout()
    let scroll = try #require(timeline(in: host))
    let document = try #require(scroll.documentView)
    var gap: CGFloat { document.frame.height + scroll.contentInsets.bottom - scroll.documentVisibleRect.maxY }
    if atBottom {
        // The messages fit until the summary appears.
        let contentHeight = document.frame.height + scroll.contentInsets.bottom
        let headerHeight = frame.height - scroll.frame.height
        window.setContentSize(CGSize(width: frame.width, height: headerHeight + contentHeight + 20))
        try await layout()
        #expect(scroll.frame.height > contentHeight)
    } else {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 60))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await layout()
        #expect(gap > 100)
    }

    let height = scroll.frame.height
    release.continuation.finish()
    for _ in 0..<15 {
        try await layout()
        if scroll.frame.height < height && (!atBottom || abs(gap) <= 1) { break }
    }
    #expect(scroll.frame.height < height)
    if atBottom {
        #expect(document.frame.height + scroll.contentInsets.bottom > scroll.frame.height)
        #expect(abs(gap) <= 1)
    } else {
        #expect(abs(scroll.documentVisibleRect.minY - 60) <= 1)
    }
}

@Test(arguments: [true, false]) @MainActor
func sidebarPreparesOnlyVisiblePrioritySummariesAndRefreshesNewReplies(compact: Bool) async throws {
    _ = NSApplication.shared
    let digest = ThreadDigest(["Anna asked about the invoice."])
    let requests = AsyncStream<String>.makeStream()
    let queue = SummaryQueue(
        available: { true },
        generate: { text in
            requests.continuation.yield(text)
            return digest
        })
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let model = Model(folder: folder, summaries: queue)
    model.summaryMode = .automatic
    defer {
        model.stop()
        try? FileManager.default.removeItem(at: folder)
    }
    model.db.items = (0..<12).map { index in
        var mail = Samples.support()
        mail.id = "support-\(index)"
        mail.posts[3].text = "Could you check invoice \(index) before the end of the week?"
        mail.posts[4].date = .now.addingTimeInterval(Double(-index * 60))
        return mail
    }
    model.route.scope = .all
    let frame = NSRect(x: -5000, y: -5000, width: compact ? 86 : 340, height: 360)
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: Sidebar(m: model, compact: compact).environment(model.photos))
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    let first = try #require(model.rows.first)
    let last = try #require(model.rows.last)
    func target(_ item: Item) throws -> SummaryInput {
        try #require(SummaryInput(model.db.conversation(for: item)))
    }
    func waitForSummary(_ input: SummaryInput) async throws {
        for _ in 0..<80 {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            if queue.cached(input) == digest { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("No prepared summary for \(input.id)")
    }
    let top = try target(first)
    let bottom = try target(last)
    try await Task.sleep(for: .milliseconds(350))
    #expect(queue.cached(top) == nil)
    model.route.scope = .priority
    try await waitForSummary(top)
    requests.continuation.finish()
    var iterator = requests.stream.makeAsyncIterator()
    #expect(await iterator.next() == top.text)
    #expect(queue.cached(bottom) == nil)
    #expect(model.lookup(first.id)?.unread == first.unread)

    model.edit(first.id) {
        $0.posts[3].text = "Please check the revised amount today."
        $0.revision = "revised"
    }
    let revised = try target(#require(model.lookup(first.id)))
    try await waitForSummary(revised)
    #expect(queue.cached(top) == nil)

    model.selection = last.id
    try await waitForSummary(bottom)
    model.automaticSummaries = false
    try await Task.sleep(for: .milliseconds(350))
    #expect(queue.cached(bottom) == nil)
}

@Test(arguments: [InboxScope.priority, .all], [false, true]) @MainActor
func sidebarFollowsArrivalsNearTheTopAndPreservesScrollFartherDown(scope: InboxScope, compact: Bool) async throws {
    _ = NSApplication.shared
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let model = Model(folder: folder, contactPermission: nil, summaries: SummaryQueue(available: { false }))
    defer {
        model.stop()
        try? FileManager.default.removeItem(at: folder)
    }
    let box = Mailbox(email: "me@example.org", cursor: "1")
    let start = model.clock.addingTimeInterval(-3600)
    func mail(_ n: Int) -> Item {
        let id = "thread-\(n)"
        let sender = "friend@example.org"
        let post = Post(sender, "Review invoice \(n)", at: start.addingTimeInterval(Double(n * 60)))
        var item = Item(
            id: box.threadID(id), source: .gmail, sender: sender, title: "Invoice \(n)", posts: [post],
            destination: .gmail(thread: id, to: sender, messageID: post.id, subject: "Invoice \(n)"),
            revision: post.id)
        item.mailAccount = box.email
        return item
    }
    func receive(_ items: [Item]) {
        model.integrate(MailBatch(mailbox: box, items: items, initial: false, arrivals: Set(items.map(\.id))))
    }
    model.db = Inbox()
    model.db.mailboxes = [box]
    model.chooseScope(scope)
    receive((1...8).map(mail))
    let selected = try #require(model.rows.first)
    model.open(selected.id)

    let frame = NSRect(x: -5000, y: -5000, width: compact ? 86 : 340, height: 340)
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: Sidebar(m: model, compact: compact).environment(model.photos))
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    func layout() async throws {
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
    }
    try await layout()
    let scroll = try #require(timeline(in: host))
    let document = try #require(scroll.documentView)
    var top: CGFloat { scroll.documentVisibleRect.minY }
    func scrollTo(_ y: CGFloat) async throws {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await layout()
        try #require(abs(top - y) <= 1)
    }

    // A small trackpad offset used to put every arrival just outside the visible area.
    try await scrollTo(3)
    let first = mail(9)
    let height = document.frame.height
    receive([first])
    try await layout()
    #expect(model.rows.first?.id == first.id)
    #expect(document.frame.height > height)
    #expect(top <= 4)

    // Farther down the list, keep the same conversations in view as a batch arrives above them.
    try await scrollTo(120)
    let gap = document.frame.height - top
    receive([mail(10), mail(11)])
    try await layout()
    #expect(top > 120)
    #expect(abs(document.frame.height - top - gap) <= 1)

    model.chooseScope(scope == .priority ? .all : .priority)
    try await layout()
    #expect(abs(top) <= 1)
    #expect(model.item?.id == selected.id)
    #expect(model.rows.first?.unread == true)
}

@Test @MainActor func movingReplyTargetsTheSameLineThroughoutTheScroll() {
    let body = CGRect(x: 82, y: 320, width: 270, height: 63)
    for distance: CGFloat in [0, 30, 2_500, 18_000] {
        let position = SendTransition.landing(
            body: body.offsetBy(dx: 0, dy: distance), end: 448 + distance, footer: 448)
        #expect(position == body)
    }
    // Short top-aligned threads and New Message have no remaining distance to scroll.
    #expect(SendTransition.landing(body: body, end: 448, footer: 610) == body)
    #expect(SendTransition.landing(body: body, end: nil, footer: nil) == body)
}
