import Foundation

package enum Samples {
    package static func make(now: Date = .now) -> [Item] {
        var items = [Item]()
        func add(
            _ source: Source, _ from: String, _ title: String, _ message: String,
            _ minutes: Int, _ score: Int, draft: String = "",
            bucket: Bucket = .needs, read: Bool = false, previous: String? = nil,
            email: String? = nil, hints: MailHints? = nil
        ) {
            let date = now.addingTimeInterval(-60 * Double(minutes))
            var posts = [Post(from, message, at: date)]
            if let previous { posts.insert(Post(from, previous, at: date.addingTimeInterval(-3600)), at: 0) }
            var item = Item(
                id: "sample-\(items.count)", source: source, sender: from, title: title,
                posts: posts, destination: .sample)
            item.bucket = bucket
            item.priority = score
            item.reason =
                switch bucket {
                case .needs: source.agent ? "Needs your approval" : "Asks you"
                case .active: "Waiting for a response"
                case .closed: "Completed"
                case .hidden: "Automated update"
                default: "For your information"
                }
            item.unread = !read
            if source == .gmail, let last = posts.last {
                let sender = email ?? (from == "Dana Ruiz" ? "dana@larkspur.example" : "billing@figma.example")
                let account = "support@studio.example"
                item.mailAccount = account
                item.teamTo = ["maya@studio.example", "finance@studio.example"]
                item.revision = last.id
                item.posts = posts.map { message in
                    var post = message
                    post.mail = Envelope(
                        from: sender, to: [account], cc: from == "Dana Ruiz" ? ["maya@studio.example"] : [],
                        replyTo: [sender],
                        messageID: "<\(post.id)@sample.example>", references: [], attachments: [], authenticated: true)
                    post.mail?.hints = hints
                    return post
                }
                item.write(draft, for: .customer(postID: last.id))
            }
            items.append(item)
        }
        items.append(support(now: now))
        add(
            .claude, "Claude", "Crash on launch", "Fixed the crash and added a regression test. Ready for a review?", 6,
            4,
            previous:
                "Opening two windows at startup triggered the crash. The patch makes startup wait for the first window before restoring the second. All 48 tests passed."
        )
        items[items.count - 1].decision = InboxDecision(
            attention: .action, category: .review, confidence: 0.96, categoryConfidence: 0.95)
        add(
            .gmail, "Dana Ruiz", "Larkspur’s annual plan",
            "We can sign this week if you can do 20% off. Is there room on price?", 25, 3,
            draft: "Hi Dana, happy to talk through the annual plan. How many seats are you planning for this year?")
        add(
            .codex, "Codex", "Pricing page, two layouts", "I put together both options. Which one should we ship?", 40,
            3, read: true,
            previous:
                "Option A puts the free trial first. Option B opens with a comparison table and keeps the trial link beside each plan."
        )
        add(
            .gmail, "Nora Liu", "Review the onboarding copy", "I sent two versions. Which one reads better?",
            61, 3, draft: "I’d go with the shorter version. It’ll be easier to scan on mobile.",
            read: true, email: "nora@pine.example")
        add(
            .gmail, "Jo Wilson", "Print proofs", "The new proofs are ready. Can you check the colors?", 182, 2,
            read: true, email: "jo@print.example")
        add(
            .gmail, "Maya Chen", "Write the launch brief", "We’re collecting a few more customer quotes.", 18, 2,
            bucket: .active, read: true, email: "maya@studio.example")
        add(
            .claude, "Claude", "Compare customer interviews",
            "Here are the recurring themes so far. Speed, setup time, and control over notifications came up in all three interviews.",
            42, 2, bucket: .active, read: true)
        items.append(teamExample(now: now))
        add(
            .gmail, "Studio Calendar", "Meeting accepted", "Jo accepted the invitation to review the proofs.", 100, 1,
            bucket: .hidden, read: true, email: "calendar@studio.example")
        add(
            .gmail, "Figma", "Receipt for your subscription", "Your monthly invoice is ready.", 200, 1, bucket: .hidden,
            read: true)
        add(
            .gmail, "Alex Lee", "Design review", "Thanks for the detailed notes. We shipped the change!", 1440, 1,
            bucket: .closed, read: true, email: "alex@design.example")
        add(
            .gmail, "The Type Foundry", "Studio notes · A new family of book faces",
            "This week we visit the print shop that tested our first proofs.", 96, 1,
            bucket: .inbox, email: "notes@foundry.example",
            hints: MailHints(promoted: false, list: true, automated: false, important: false, unsubscribe: true))
        add(
            .gmail, "Parcel Post", "Your paper samples are out for delivery",
            "Your package should arrive at the studio by 4 PM today.", 38, 1,
            bucket: .inbox, email: "tracking@parcel.example",
            hints: MailHints(promoted: false, list: false, automated: true, important: false))
        add(
            .gmail, "Paper House", "Save 25% on custom stationery",
            "Order by Friday for a discount on your next print run.", 120, 1,
            bucket: .promotions, email: "offers@paperhouse.example")
        return items
    }

    private static func teamExample(now: Date) -> Item {
        let me = "alex@example.org"
        let finance = "cfo@example.org"
        let marketing = "cmo@example.org"
        let origin = "<sample-budget@example.org>"
        var record = RequestRecord()
        record.asks = [
            Ask(owner: finance, title: "Estimate the impact on runway"),
            Ask(owner: marketing, title: "Propose a channel mix"),
        ]
        var first = Post(
            "You", "Can we increase next month’s marketing budget?\n\n" + record.footer,
            at: now.addingTimeInterval(-7200), mine: true)
        first.mail = Envelope(
            from: me, to: [finance, marketing], cc: [], replyTo: [me], messageID: origin, references: [],
            attachments: [], record: record)
        var answer = Post(
            "Finance · Agent", "An extra $10,000 would shorten runway by about a week. This assumes sales stay flat.",
            at: now.addingTimeInterval(-5100))
        answer.mail = Envelope(
            from: finance, to: [me], cc: [], replyTo: [finance], messageID: "<sample-reply@example.org>",
            references: [origin], attachments: [], authenticated: true)
        var item = Item(
            id: "sample-budget", source: .gmail, sender: answer.author, title: "Marketing budget",
            context: "Finance and Marketing", posts: [first, answer], destination: .sample)
        item.bucket = .active
        item.reason = "Reply ready for review"
        item.priority = 2
        item.mailAccount = me
        item.unread = false
        item.revision = answer.id
        return item
    }
}

extension Samples {
    package static let members = [
        Identity(name: "Maya Chen", handle: "maya", email: "maya@studio.example"),
        Identity(name: "Finance", handle: "finance", email: "finance@studio.example", kind: .agent),
        Identity(name: "Finance", handle: "cfo", email: "cfo@example.org", kind: .agent),
        Identity(name: "Marketing", handle: "cmo", email: "cmo@example.org"),
    ]
    package static func support(now: Date = .now) -> Item {
        let support = "support@studio.example"
        let customer = "anna@pine.example"
        let recipients = ["maya@studio.example", "finance@studio.example"]
        func message(_ sender: String, _ name: String, _ minutes: Double, _ body: String) -> Post {
            let id = "example-\(Int(minutes))"
            var post = Post(name, body, at: now.addingTimeInterval(-60 * minutes), mine: sender == support, id: id)
            let to = sender == customer ? [support] : ([support] + recipients).filter { $0 != sender }
            post.mail = Envelope(
                from: sender, to: to, cc: [], replyTo: [sender], messageID: "<\(id)@studio.example>", references: [],
                attachments: [], authenticated: true)
            return post
        }
        let posts = [
            message(
                customer, "Anna Park", 39,
                "Hi, could you reissue our November invoice under Pine Studio LLC? Our finance team needs the full legal name. Thanks!"
            ),
            message(
                recipients[0], "Maya Chen", 32,
                "The customer profile is updated. Does that also change the old invoice?"),
            message(
                recipients[1], "Finance", 27,
                "The PDF still says Pine Studio. I can prepare a corrected copy and keep the same invoice number."),
            message(
                customer, "Anna Park", 9, "One more thing — can you keep the original invoice number for our records?"),
            message(support, "You", 1, "Yes, let’s keep the number. Maya, can you check the new PDF before I reply?"),
        ]
        var item = Item(
            id: "sample-support", source: .gmail, sender: "Anna Park", title: "November invoice", context: support,
            posts: posts, destination: .sample, revision: posts.last!.id)
        item.mailAccount = support
        item.teamTo = recipients
        item.priority = 4
        item.reason = "Customer email"
        item.notes = [
            Post("Rocket", "Finance can keep the original invoice number. Maya is checking the revised PDF.", at: now)
        ]
        item.replyProposal = ReplyProposal(
            in: Conversation(item: item, linked: [], team: []), author: "Rocket",
            text:
                "Hi Anna, we’ll keep the original invoice number and reissue it under Pine Studio LLC. I’ll send the updated PDF once we’ve checked it."
        )
        return item
    }
}

extension Item {
    package mutating func simulate(_ draft: MailDraft) throws {
        guard sample, let intent = draft.intent, intent.root == id, intent.revision == revision,
            try Conversation(item: self, linked: [], team: []).draft(for: intent.audience, id: draft.id) == draft
        else {
            throw Problem("Review the current sample message.")
        }
        let post = try draft.outgoingPost()
        posts.append(post)
        revision = post.id
        clearReply(matching: draft)
    }
}

extension Item {
    package mutating func resolveSample(_ request: TrackedRequest, text: String) throws {
        guard sample, request.outgoing, !text.trimmed.isEmpty, let account = mailAccount,
            requests.contains(where: { $0.id == request.id && $0.open && $0.outgoing })
        else {
            throw Problem("Open a current sample request and enter the outcome.")
        }
        var record = RequestRecord()
        record.update = Update(ask: request.ask, action: .resolve)
        var event = Post("You", text.trimmed + "\n\n" + record.footer, mine: true)
        event.mail = Envelope(
            from: account, to: request.origin.to, cc: request.origin.cc, replyTo: [account],
            messageID: "<\(event.id)@rocket.app>", references: [request.origin.messageID],
            attachments: [], record: record)
        posts.append(event)
        revision = event.id
    }
}

extension Samples {
    /// A mail-only walkthrough with a real photo attachment and no connected accounts.
    package static func mail(now: Date = .now, cover: MailFile?) -> [Item] {
        let me = "support@studio.example"
        let maya = "maya@studio.example"
        func message(_ minutes: Int, _ body: String, mine: Bool = false, files: [MailFile] = []) -> Post {
            let id = "trail-\(minutes)"
            var post = Post(
                mine ? "You" : "Maya Chen", body, at: now.addingTimeInterval(-Double(minutes) * 60), mine: mine, id: id)
            let from = mine ? me : maya
            post.mail = Envelope(
                from: from, to: [mine ? maya : me], cc: [], replyTo: [from], messageID: "<\(id)@studio.example>",
                references: [], attachments: files.map(\.part), authenticated: true)
            return post
        }
        let posts = [
            message(20, "The printer needs our cover by Monday. Any favorites?"),
            message(16, "Do you still have that sunrise from the ridge?", mine: true),
            message(8, "This one?", files: [cover].compactMap { $0 }),
            message(6, "That’s the one. Can it wrap around the spine?", mine: true),
            message(0, "Yes! Proofs on Friday."),
        ]
        var trail = Item(
            id: "sample-trail", source: .gmail, sender: "Maya Chen", title: "Trail guide cover",
            posts: posts, destination: .sample, revision: posts.last!.id)
        trail.mailAccount = me
        trail.teamTo = [maya]
        trail.reason = "Team reply"
        trail.priority = 4

        let forward = message(
            1800,
            """
            I’ve set the samples on your desk. Let’s go with the ivory.

            ---------- Forwarded message ---------
            From: Jo Wilson <jo@print.example>
            Date: Feb 18, 2026 at 4:45 PM
            Subject: Re: Paper stock
            To: Maya Chen <maya@studio.example>

            Yes, I sent both colors this morning. The ivory has a warmer finish.

            On Feb 17, 2026 at 1:05 PM Maya Chen <maya@studio.example> wrote:
            > Can we see the ivory next to the bright white?
            >
            > On Feb 16, 2026 at 9:15 AM Jo Wilson <jo@print.example> wrote:
            >> I’d use cotton paper for the letterpress edition.
            """)
        var paper = Item(
            id: "sample-forward", source: .gmail, sender: forward.author, title: "Paper stock",
            posts: [forward], destination: .sample, revision: forward.id)
        paper.mailAccount = me
        paper.teamTo = [maya]
        paper.bucket = .closed
        paper.unread = false
        return [trail, paper] + make(now: now).filter { $0.source == .gmail }
    }
}
