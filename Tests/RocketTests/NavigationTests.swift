import Foundation
import Testing

@testable import Rocket
@testable import RocketCore

@MainActor func withInbox(access: AccountAccess = AccountAccess(), _ run: (Model) async throws -> Void) async rethrows {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let model = Model(folder: folder, access: access)
    defer {
        model.stop()
        try? FileManager.default.removeItem(at: folder)
    }
    try await run(model)
}

@Test @MainActor func navigationTracksReadFlagsAndUndo() async throws {
    try await withInbox { model in
        let unread = model.overview.unread
        let row = try #require(model.rows.first { $0.unread })
        model.open(row.id)
        #expect(model.item?.unread == false)
        #expect(model.overview.unread == unread - 1)
        model.back()
        #expect(model.activeID == row.id && model.item == nil)
        model.forward()
        #expect(model.item?.id == row.id)
        let current = try #require(model.item)
        model.move(current, to: .closed)
        #expect(!model.rows.contains { $0.id == row.id })
        model.undo()
        #expect(model.item == current)
        model.back()
        model.route.filters.unreadOnly = true
        #expect(model.rows.count == unread - 1)
    }
}

@Test @MainActor func openingCapturesUnreadMessagesOnlyForTheCurrentVisit() async throws {
    try await withInbox { model in
        let sample = Samples.support()
        model.edit(sample.id) { $0.lastReadPostID = sample.posts[0].id }
        model.open(sample.id)
        let opened = try #require(model.item)
        #expect(!opened.unread && opened.lastReadPostID == sample.posts.last?.id)
        #expect(model.unreadRange(for: opened)?.first == sample.posts[1].id)
        #expect(model.unreadRange(for: opened)?.latest == sample.posts[3].id)
        model.edit(sample.id) { $0.posts.append(Post("Anna", "New arrival")) }
        #expect(model.unreadRange(for: opened)?.latest == sample.posts[3].id)
        model.back()
        model.forward()
        #expect(model.item?.id == sample.id && model.unreadRange(for: opened) == nil)
        model.back()
        model.open(sample.id)
        #expect(model.unreadRange(for: opened) == nil)
    }
}

@Test @MainActor func editsFollowStableIDsAcrossReorderingAndRemoval() async throws {
    try await withInbox { model in
        let row = try #require(model.rows.first)
        #expect(model.lookup(row.id) == row)
        model.db.items.reverse()
        model.write("Only this draft", for: row.id)
        model.navigate(Route(page: .drafts))
        #expect(model.rows.filter { $0.draft == "Only this draft" }.map(\.id) == [row.id])
        model.db.items.removeAll { $0.id == row.id }
        let remaining = model.db.items
        model.write("Stale editor", for: row.id)
        #expect(model.db.items == remaining)
        #expect(model.lookup(row.id) == nil)
    }
}

@Test @MainActor func searchAndBadgesFollowTheLiveInbox() async throws {
    try await withInbox { model in
        let row = try #require(model.rows.first)
        model.write("Quicksilver", for: row.id)
        model.startSearch()
        model.route.query = "icksilv"
        await model.runSearch()
        #expect(model.rows.map(\.id) == [row.id])
        model.write("Changed", for: row.id)
        #expect(model.searching)
        await model.runSearch()
        #expect(model.rows.isEmpty && !model.searching)
        model.db.preferences.showSample = false
        #expect(model.overview.unread == 0)
        model.back()
        #expect(model.rows.isEmpty)
    }
}

@Test @MainActor func hiddenGmailCanBeFoundRestoredAndUndone() async throws {
    try await withInbox { model in
        model.db.preferences.showSample = false
        let offer = Item(
            id: "gmail:offer", source: .gmail, sender: "Store", title: "Winter sale",
            posts: [Post("Store", "Shop now. Unsubscribe from Winterland")],
            destination: .gmail(thread: "offer", to: "news@example.org", messageID: "one", subject: "Winter sale"),
            revision: "one")
        model.db.rules = [Rule(.gmail, sender: offer.correspondent, bucket: .hidden)]
        model.merge([offer])
        #expect(model.rows.isEmpty && model.overview.unread == 0)
        model.startSearch()
        model.route.query = "Winterland"
        await model.runSearch()
        #expect(model.rows.map(\.id) == [offer.id])
        model.navigate(Route(page: .hidden))
        let hidden = try #require(model.rows.first)
        #expect(hidden.id == offer.id && hidden.unread)
        model.move(hidden, to: .inbox)
        #expect(model.rows.isEmpty && model.overview.unread == 1)
        model.navigate(Route(page: .inbox))
        #expect(model.rows.map(\.id) == [offer.id])
        #expect(model.rows.first?.reason == Triage.moved)
        model.undo()
        #expect(model.route.page == .hidden && model.rows.first == hidden)
        #expect(model.overview.unread == 0)
    }
}

@Test @MainActor func composerShortcutsOpenTheSelectedConversationAndRespectTeamMembership() async throws {
    try await withInbox { model in
        let sample = try #require(model.db.items.first { $0.id == "sample-support" })
        model.focusComposer(for: sample, team: false)
        #expect(model.item?.id == sample.id)
        #expect(model.focusCompose?.audience == .customer(postID: sample.posts[3].id))
        model.focusComposer(for: sample, team: true)
        #expect(model.focusCompose?.audience == .team)
        model.focusCompose = nil
        var solo = sample
        solo.destination = .gmail(thread: "solo", to: "", messageID: "", subject: "")
        model.focusComposer(for: solo, team: true)
        #expect(model.focusCompose == nil)
    }
}

@Test @MainActor func firstGmailImportReservesPriorityForStarsUntilNewMailArrives() async throws {
    try await withInbox { model in
        let box = Mailbox(email: "me@example.org", cursor: "1")
        model.db = Inbox()
        model.db.mailboxes = [box]
        let timestamp = Int(model.clock.timeIntervalSince1970 * 1000)
        func thread(_ id: String, starred: Bool = false) throws -> Item {
            let labels = starred ? #"["STARRED"]"# : "[]"
            let data = """
                {"messages":[{"id":"earlier-\(id)","labelIds":\(labels)},
                  {"id":"latest-\(id)","labelIds":["INBOX","UNREAD","IMPORTANT"],
                   "internalDate":"\(timestamp)",
                   "payload":{"headers":[{"name":"From","value":"sam@example.org"},
                                         {"name":"To","value":"me@example.org"}]}}]}
                """
            let json = try JSON(data: Data(data.utf8))
            return try box.localItem(#require(Service.parseThread(json, id: id, account: box.email)))
        }
        let starred = try thread("star", starred: true)
        let plain = try thread("plain")
        model.merge([starred, plain], arrivals: [], initial: true)
        #expect(model.rows.map(\.id) == [starred.id])
        #expect(model.overview.priorityUnread == 1 && model.overview.unread == 2)
        model.chooseScope(.all)
        #expect(Set(model.rows.map(\.id)) == [starred.id, plain.id])
        model.chooseScope(.priority)
        model.save()
        model.db = try model.store.load()
        model.merge([try thread("star")], arrivals: [])
        #expect(model.rows.isEmpty && model.overview.priorityUnread == 0)
        model.togglePin(plain)
        #expect(model.rows.map(\.id) == [plain.id])
        model.togglePin(plain)
        #expect(model.rows.isEmpty)
        model.merge([starred], arrivals: [])
        #expect(model.rows.map(\.id) == [starred.id])
        // A message received during sign-in may already be on the first page.
        model.merge([plain], arrivals: [plain.id])
        #expect(model.rows.count == 2)
        var reply = try thread("star")
        reply.posts.append(Post("Sam", "Following up", at: model.clock, id: "reply"))
        reply.revision = "reply"
        model.merge([reply], arrivals: [reply.id])
        #expect(model.rows.count == 2 && model.overview.priorityUnread == 2)
    }
}

@Test @MainActor func gmailConfirmsAReplyLinkedAfterTheFirstImport() async throws {
    try await withInbox { model in
        let box = Mailbox(email: "support@studio.example", cursor: "7")
        model.db = Inbox()
        model.db.mailboxes = [box]
        let posts = Samples.support().posts
        func thread(_ id: String, _ posts: [Post]) throws -> Item {
            let last = try #require(posts.last)
            let mail = try #require(last.mail)
            var item = Item(
                id: box.threadID(id), source: .gmail, sender: last.author, title: "Invoice", posts: posts,
                destination: .gmail(thread: id, to: mail.from, messageID: mail.messageID, subject: "Invoice"),
                revision: last.id)
            item.mailAccount = box.email
            return item
        }
        let root = try thread("root", [posts[0]])
        var team = try thread("team", [posts[1], posts[2]])
        team.posts[0].mail?.teamReference = Envelope.reference(posts[0].mail!.messageID)
        model.merge([team, root], arrivals: [], initial: true)
        model.db.preferences.selectTriage(.onDevice)
        model.db.preferences.triageSources = [.gmail]
        let candidates = await model.db.existingMail(contacts: [])
        let input = try #require(candidates.first { $0.id == team.id })
        let result = InboxDecision(attention: .information, category: .update, confidence: 0.9, categoryConfidence: 0.9)
        #expect(model.db.apply(result, for: input) == true)
        model.db.directory = Array(Samples.members.prefix(2))
        model.db.teammates = ["maya@studio.example", "finance@studio.example"]
        #expect(model.conversations.parent[team.id] == root.id && model.rows.isEmpty)
        model.merge([team], arrivals: [team.id])
        #expect(model.rows.map(\.id) == [root.id])
        #expect(model.decisions.count == 0)
        model.edit(root.id) { $0.unread = false }
        model.merge([team], arrivals: [team.id])
        #expect(model.overview.priorityUnread == 0)
    }
}

@Test @MainActor func priorityOpensWithAShortListAndRemembersAll() async throws {
    try await withInbox { model in
        model.db.items = []
        model.db.mailboxes = [Mailbox(email: "me@example.org", cursor: "1")]
        let items = (0..<16).map { i in
            let at = model.clock.addingTimeInterval(-Double(i == 15 ? 864000 : i))
            let subject = "Dinner \(i)"
            var item = Item(
                id: "gmail:\(i)", source: .gmail, sender: "Jamie", title: subject,
                posts: [Post("Jamie", "How are things?", at: at)],
                destination: .gmail(
                    thread: "\(i)", to: "jamie@example.org", messageID: "<\(i)@example.org>", subject: subject),
                revision: "r\(i)")
            item.mailAccount = "me@example.org"
            return item
        }
        model.merge(items)
        #expect(model.inboxScope == .priority)
        #expect(model.rows.count == 12 && model.priorityRemainder == 3)
        model.selection = try #require(model.rows.last?.id)
        model.step(1)
        #expect(model.rows.count == 15 && model.selection == model.rows[12].id)
        model.chooseScope(.all)
        #expect(model.rows.count == 16)
        model.navigate(Route(page: .later))
        model.route = Route()
        #expect(model.inboxScope == .all)
        model.chooseScope(.priority)
        #expect(model.db.preferences.preferAll == false)
        #expect(model.rows.count == 12)
    }
}

@Test @MainActor func onlyConfirmedArrivalsQueueCloudReviewAndSentCopiesNeverDraft() async {
    await withInbox { model in
        let mailbox = Mailbox(email: "me@example.org", cursor: "12")
        model.db.mailboxes = [mailbox]
        model.db.preferences.selectTriage(.api)
        model.db.preferences.triageSources = [.gmail]
        var post = Post("Sam", "Please review the proposed dates.", id: "message")
        post.mail = Envelope(
            from: "sam@example.org", to: [mailbox.email], cc: [], replyTo: [], messageID: "", references: [],
            attachments: [])
        var mail = Item(
            id: mailbox.threadID("thread"), source: .gmail, sender: "Sam", title: "Meeting",
            posts: [post], destination: .gmail(thread: "thread", to: "sam@example.org", messageID: "", subject: ""),
            revision: post.id)
        mail.mailAccount = mailbox.email
        model.merge([mail], arrivals: [], initial: true)
        model.merge([mail], arrivals: [])
        #expect(model.decisions.count == 0)
        model.merge([mail], arrivals: [mail.id])
        #expect(model.decisions.count == 1)
        // Cancel synchronously on the main actor before the credential task can run.
        model.decisions.cancel()
        model.merge([mail], arrivals: [mail.id])
        #expect(model.decisions.count == 0)
        model.db.rules = [Rule(.gmail, sender: "sam@example.org", bucket: .needs, mailAccount: mailbox.email)]
        for inline in [true, false] {
            post.mine = true
            post.id = inline ? "inline" : "other"
            if !inline { post.mail = nil }
            mail.revision = post.id
            mail.posts = [post]
            model.merge([mail])
            #expect(model.lookup(mail.id)?.bucket == .needs)
            #expect(model.jobs.isEmpty && model.decisions.count == 0)
        }
    }
}

@Test @MainActor func launchShowsLocalGmailBeforeKeychainAndPausesOnAccessChallenge() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let existing = Model(folder: folder)
    existing.db.mailboxes = [Mailbox(email: "me@example.org", cursor: "1")]
    let mailbox = existing.db.mailboxes[0]
    existing.db.items = [
        Item(
            id: mailbox.threadID("cached"), source: .gmail, sender: "Jamie", title: "Lunch",
            posts: [Post("Jamie", "Lunch at noon?", at: .now)],
            destination: .gmail(
                thread: "cached", to: "jamie@example.org", messageID: "<lunch@example.org>", subject: "Lunch"),
            revision: "1")
    ]
    existing.db.items[0].mailAccount = mailbox.email
    existing.stop()

    let model = Model(folder: folder)
    defer { model.stop() }
    #expect(model.restoringGmail && !model.canPrepareMail)
    #expect(!model.photos.useBrandLogos)
    #expect(model.rows.map(\.id) == [mailbox.threadID("cached")])
    await model.restoreGmail { source, interactive in
        #expect(source == mailbox.id && !interactive)
        throw Vault.InteractionRequired()
    }
    #expect(!model.restoringGmail && !model.canPrepareMail)
    #expect(!model.photos.useBrandLogos)
    #expect(model.syncWarning == mailbox.id)
    #expect(model.syncStatus(mailbox.id).contains("Keychain"))
    model.refresh(manual: false)
    #expect(model.syncing.isEmpty)
    #expect(model.rows.map(\.id) == [mailbox.threadID("cached")])
}

@Test @MainActor func automaticImportRespectsManualModeAndConnectionProblems() async {
    await withInbox { model in
        model.db.mailboxes = [Mailbox(email: "me@example.org", cursor: "")]
        let connection = model.db.mailboxes[0].id
        #expect(model.nextRefresh != nil)
        model.db.preferences.refreshMinutes = 0
        #expect(model.nextRefresh == nil)
        model.db.preferences.refreshMinutes = 10
        model.syncing.insert(connection)
        #expect(model.nextRefresh == nil)
        model.syncing = []
        model.db.setPaused(true, for: connection)
        #expect(model.nextRefresh == nil)
        model.db.setPaused(false, for: connection)
        model.keychainRequired.insert(connection)
        #expect(model.nextRefresh == nil)
        model.keychainRequired = []
        model.retries[connection, default: SyncRetry()].failed(SyncFailure.throttle(120), now: .now)
        #expect(model.nextRefresh == model.retries[connection]?.retryAt)
        model.retries = [:]
        model.db.mailboxes[0].cursor = "done"
        model.db.synced[connection] = model.clock
        #expect(model.nextRefresh == model.clock.addingTimeInterval(60))
    }
}

@Test @MainActor func markingReadFromTheUnreadListPreservesLaterTriageOnUndo() async throws {
    try await withInbox { model in
        model.route.filters.unreadOnly = true
        let item = try #require(model.rows.first)
        model.selection = item.id
        model.toggleRead(item)
        #expect(model.item == nil && model.selection == nil)
        #expect(!model.rows.contains { $0.id == item.id })
        model.edit(item.id) {
            $0.priority = 1
            $0.reason = "Routine update"
        }
        model.undo()
        let restored = try #require(model.rows.first { $0.id == item.id })
        #expect(restored.unread && model.selection == item.id)
        #expect(restored.priority == 1 && restored.reason == "Routine update")
        model.edit(item.id) { $0.revision += "-new" }
        model.toggleRead(restored)
        #expect(model.lookup(item.id)?.unread == true)
    }
}

@Test @MainActor func sidebarProgressTracksActiveGmailImports() async {
    await withInbox { model in
        model.db.mailboxes = [Mailbox(email: "me@example.org", cursor: "")]
        let connection = model.db.mailboxes[0].id
        model.db.preferences.refreshMinutes = 0
        #expect(model.activeImport != nil)
        model.restoringGmail = true
        #expect(model.activeImport == nil)
        model.restoringGmail = false
        model.keychainRequired.insert(connection)
        #expect(model.activeImport == nil)
        model.keychainRequired = []
        model.db.setPaused(true, for: connection)
        #expect(model.activeImport == nil)
        model.db.setPaused(false, for: connection)
        model.issues[connection] = "Retry later"
        #expect(model.activeImport == nil)
        model.issues = [:]
        model.syncing.insert(connection)
        #expect(model.activeImport != nil)
        model.db.mailboxes[0].cursor = "done"
        #expect(model.activeImport == nil)
    }
}

@Test @MainActor func mailSectionsTrackReadStateFiltersAndMovesWithoutChangingInboxScope() async throws {
    try await withInbox { model in
        model.db.mailboxes = [Mailbox(email: "me@example.org", cursor: "1")]
        for (page, kind, unread) in [
            (Page.newsletters, MailKind.newsletter, \InboxOverview.newslettersUnread),
            (.updates, .update, \.updatesUnread),
            (.promotions, .promotion, \.promotionsUnread),
        ] {
            model.navigate(Route(page: page))
            #expect(model.rows.count == 1)
            let row = try #require(model.rows.first)
            #expect(row.mailKind == kind)
            @MainActor func badge() -> Int {
                model.overview[keyPath: unread]
            }
            #expect(badge() == 1)
            model.open(row.id)
            model.back()
            #expect(badge() == 0 && model.rows.map(\.id) == [row.id])
            model.route.filters.unreadOnly = true
            #expect(model.rows.isEmpty)
            model.toggleRead(row)
            #expect(badge() == 1 && model.rows.map(\.id) == [row.id])
            let current = try #require(model.rows.first)
            model.move(current, to: .closed)
            #expect(model.rows.isEmpty && badge() == 0)
            model.undo()
            #expect(model.route.page == page && model.rows.first == current && badge() == 1)
            model.move(current, to: .inbox)
            #expect(model.rows.isEmpty && badge() == 0)
            #expect(model.message == "Moved to Inbox" && model.lookup(row.id)?.inInbox == true)
            model.undo()
            model.navigate(Route())
            #expect(model.inboxScope == .priority)
        }
        model.db.preferences.showSample = false
        #expect(
            model.overview.newslettersUnread == 0 && model.overview.updatesUnread == 0
                && model.overview.promotionsUnread == 0)
        model.navigate(Route(page: .newsletters))
        #expect(model.rows.isEmpty)
        model.db.items = Samples.make()
        model.db.preferences.showSample = true
        #expect(model.rows.count == 1 && model.overview.newslettersUnread == 1)
    }
}

@Test @MainActor func promotionsLookupKeepsAccountAndSeparatesHiddenMail() async throws {
    try await withInbox { model in
        let first = Mailbox(email: "first@example.org", cursor: "1")
        let second = Mailbox(email: "second@example.org", cursor: "2")
        model.db = Inbox()
        model.db.mailboxes = [first, second]
        for address in [first.email, second.email] {
            var item = Item(
                id: address, source: .gmail, sender: "Store", title: "Summer offers",
                posts: [Post("Store", "Sale ends Friday")],
                destination: .gmail(thread: "sale", to: "store@example.org", messageID: "id", subject: "Summer offers"))
            item.mailAccount = address
            model.db.merge([item])
        }
        let mail = model.db.items
        for item in mail { model.move(item, to: .promotions) }
        model.filterMailbox(first.email)
        model.toggleLookup()
        let lookup = try #require(model.quickLookup)
        lookup.scope = .commands
        lookup.query = "cold outreach"
        let command = try #require(lookup.rows(in: model, compact: false).first)
        #expect(command.title == "Promotions" && DestinationCommand.promotions.keys == ["⌘", "9"])
        model.performLookup(command)
        #expect(model.route.page == .promotions && model.route.filters.mailAccount == first.email)
        #expect(model.rows.map(\.mailAccount) == [first.email])
        let offer = try #require(model.rows.first)
        model.showMailboxPage(.hidden)
        #expect(model.rows.isEmpty)
        model.openFromLookup(offer)
        #expect(model.route.page == .promotions && model.item?.id == offer.id)
        model.back()
        model.filterMailbox(nil)
        #expect(model.rows.count == 2)
    }
}

@Test @MainActor func priorityPagesAndKeyboardStepsKeepNoticesFromOneSenderSeparate() async {
    await withInbox { m in
        let box = Mailbox(email: "me@example.org", cursor: "1")
        m.db.mailboxes = [box]
        var items = (1...14).map { n in
            let title = "Review build \(n)"
            var post = Post("Builds", title, at: m.clock - Double(n), id: "m\(n)")
            post.mail = Envelope(
                from: "builds@example.org", to: [box.email], cc: [], replyTo: [], messageID: post.id,
                references: [], attachments: [])
            post.mail?.authenticated = true
            var item = Item(
                id: box.threadID(post.id), source: .gmail, sender: "Builds", title: title, posts: [post],
                destination: .gmail(thread: post.id, to: "", messageID: post.id, subject: title), revision: post.id)
            item.mailAccount = box.email
            item.mailSignals = MailSignals(request: 0.9, response: 0, automated: 0.95, important: 0.9, priority: 0.9)
            return item
        }
        items[1].mailSignals?.priority = 1
        m.db.items = items
        var ranked = items.map(\.id)
        ranked.swapAt(0, 1)
        #expect(m.rows.map(\.id) == Array(ranked.prefix(12)))
        #expect(m.priorityRemainder == 2)
        m.selection = items[11].id
        m.step(1)
        #expect(m.selection == items[12].id)
        #expect(m.rows.map(\.id) == ranked)
        #expect(m.priorityRemainder == 0)
        m.chooseScope(.all)
        #expect(m.rows == items)
        m.openFromLookup(items[12])
        #expect(m.inboxScope == .priority && m.rows.contains { $0.id == items[12].id })
        #expect(m.item?.id == items[12].id && m.item?.unread == false)
        #expect(m.lookup(items[11].id)?.unread == true)
    }
}

@Test @MainActor func informationalMailStaysInAllWithoutSeparateTrackingDestinations() async throws {
    try await withInbox { model in
        for title in ["Following", "Follow-ups"] {
            #expect(Page(rawValue: title) == nil)
            #expect(!Bucket.allCases.contains { $0.label == title })
        }
        let lookup = Lookup()
        lookup.scope = .commands
        for term in ["follow", "your turn", "waiting on others"] {
            lookup.query = term
            #expect(lookup.rows(in: model, compact: false).isEmpty)
        }
        let mail = try #require(model.db.items.first { $0.bucket == .inbox })
        model.chooseScope(.all)
        #expect(model.rows.contains { $0.id == mail.id })
        model.open(mail.id)
        #expect(model.item?.id == mail.id)
    }
}
