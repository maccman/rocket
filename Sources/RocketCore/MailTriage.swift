import Foundation

/// Header values and contact lists stay on the Mac.
struct MailHints: Codable, Equatable, Sendable {
    let promoted: Bool
    let list: Bool
    let automated: Bool
    let important: Bool
    var starred: Bool?
    var inbox: Bool?
    var unread: Bool?
    var unsubscribe: Bool?
    var labelIDs: Set<String>?
    var snoozedUntil: Date?
}

/// Retain the old keyword routes so existing inboxes still decode. New mail
/// starts in the inbox. Only explicit requests, user rules or AI assign work.
enum MailRoute: String, Codable, Sendable {
    case urgent, request, important, correspondence, bulk, question, uncertain, mixed

    var unresolved: Bool { self == .uncertain || self == .question || self == .mixed }

    private static func classify(_ item: Item, protected: Bool) -> Self {
        if item.posts.last?.mail?.hints?.important == true { return .important }
        if protected || item.hasCorrespondenceHints { return .correspondence }
        return item.hasAutomationHints ? .mixed : .uncertain
    }

    static func sort(_ item: inout Item, protected: Bool) {
        item.knownCorrespondent = protected
        let route = classify(item, protected: protected)
        item.mailRoute = route
        item.bucket = .inbox
        item.priority = 2
        switch route {
        case .important: item.reason = "Starred or marked important in Gmail"
        case .correspondence: item.reason = "Known sender or conversation"
        case .mixed: item.reason = "Possible automated message"
        default: item.reason = "Incoming email"
        }
    }

    // URL removal and passcode detection protect excerpts. Neither assigns priority.
    static func cleaned(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        return links.stringByReplacingMatches(in: text, range: range, withTemplate: " ")
    }

    private static let links = pattern(#"\b(?:https?://|www\.|mailto:)[^\s<>]+"#)
    static let accessCode = pattern(
        #"\b(?:one[\p{Pd} ]time (?:code|password)|(?:verification|login|sign[\p{Pd} ]?in) code|pass[\p{Pd} ]?code|OTP)\b"#
    )
    // Tracking links often have opaque URLs and wrap the label in styled spans.
    static let unsubscribe = pattern(
        #"(?:https?://|mailto:)[^\s<>\"]{0,1024}(?:unsubscribe|opt[-_]?out)"#
            + #"|<a\b(?=[^>]*\bhref\s*=)[^>]*>\s*(?:<(?:span|font|strong|b|u)\b[^>]*>\s*){0,4}(?:unsubscribe|opt[ -]out)\b"#
    )

    static func pattern(_ text: String) -> NSRegularExpression {
        // All patterns are fixed at compile time. Compile once per process.
        try! NSRegularExpression(pattern: text, options: .caseInsensitive)
    }
}

extension NSRegularExpression {
    func matches(_ text: String) -> Bool {
        firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}

extension Item {
    // A label-only refresh can also reveal a previously missing OTP header.
    // Match by message ID because Gmail can omit trashed posts from a refetch.
    mutating func refreshMailMetadata(from incoming: Item) {
        let latest = Dictionary(incoming.posts.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        for i in posts.indices {
            guard let post = latest[posts[i].id], let mail = post.mail else {
                // Keep the local transcript, but ignore labels of messages
                // no longer present in the fetched thread.
                posts[i].clearGmailLabels()
                continue
            }
            // A parser upgrade can separate an attachment from cached body text
            // or uncover a passcode. Never clear a previously detected header.
            if i == posts.indices.last, !post.mine, post.id == incoming.posts.last?.id {
                let hadHeader = posts[i].mail?.hasPasscodeHeader == true
                posts[i].text = post.text
                posts[i].mail = mail
                if hadHeader { posts[i].mail?.hasPasscodeHeader = true }
                title = incoming.title
                continue
            }
            if post.mine, let names = mail.recipientNames { posts[i].mail?.recipientNames = names }
            // An older import may have discarded the HTML alternative. Only reuse
            // its new reading copy when it describes the exact same stored body.
            if let cleaned = mail.unquotedHTMLText, posts[i].text == post.text {
                posts[i].mail?.unquotedHTMLText = cleaned
            }
            if let hints = mail.hints { posts[i].mail?.hints = hints }
            if mail.hasPasscodeHeader == true { posts[i].mail?.hasPasscodeHeader = true }
        }
        if hasGmailStar && automaticallyFiltered {
            bucket = .inbox
            priority = 2
            reason = "Starred in Gmail"
        }
        updateFilteredMailbox()
    }

    var automaticallyFiltered: Bool {
        guard bucket.isFiltered, reason != Triage.moved, !reason.hasPrefix("Your rule for ") else { return false }
        return reason == Triage.automated || reason == Triage.coldOutreach
            || (decision?.canHide == true && mailRoute?.unresolved == true)
    }

    /// A teammate can bring an automatically filtered conversation back.
    /// Manual hides, saved rules and snoozes remain in force.
    package mutating func receiveTeamReply(isNew: Bool = true) {
        if isNew {
            initialGmailImport = nil
            priorityOverride = nil
        }
        unread = true
        guard bucket != .later else { return }
        guard !bucket.isFiltered || automaticallyFiltered else { return }
        bucket = .needs
        priority = max(priority, 3)
        reason = "Team reply"
        mailRoute = .correspondence
    }

    // Older imports only have the plain-text footer. Never follow the link.
    var hasUnsubscribeLink: Bool {
        guard let post = posts.last else { return false }
        if let stored = post.mail?.hints?.unsubscribe { return stored }
        return MailRoute.unsubscribe.matches(String(decoding: post.text.utf8.suffix(4000), as: UTF8.self))
    }

    fileprivate var hasCorrespondenceHints: Bool {
        hasMailActivity || posts.last?.mail?.references.isEmpty == false || title.lowercased().hasPrefix("re:")
    }

    // Delivery hints protect placement, including on older imports with a stale route.
    var canHideAsRoutine: Bool {
        source == .gmail && priorityOverride == nil && mailRoute?.unresolved == true && knownCorrespondent != true
            && posts.last?.mail?.hints?.important != true && !hasGmailStar && !hasCorrespondenceHints
    }

    var hasGmailStar: Bool {
        posts.contains { $0.mail?.hints?.starred == true }
    }

    // Clearing this value on a user correction invalidates any in-flight check.
    var unverifiedAppleDecision: InboxDecision? {
        guard source == .gmail, bucket == .needs, posts.last?.mine == false,
            pinned != true, priorityOverride == nil, !hasGmailStar,
            let decision, decision.categorical == true, decision.actionable,
            decision.signals?.worthSeeing == true, decision.signals?.applePriorityChecked != true
        else { return nil }
        return decision
    }

    // A star can be on an earlier message than the one in the Inbox.
    var hasStarInInbox: Bool {
        hasGmailStar && posts.contains { $0.mail?.hints?.inbox == true }
    }

    /// An earlier build could hide a message before d3 saw it. Only an untouched
    /// automatic hide can be reconsidered, and only on this Mac.
    var legacyAutomaticHide: Bool {
        source == .gmail && bucket.isFiltered && reason == Triage.automated
            && (mailRoute == .bulk || mailRoute == nil) && decision == nil && mailSignals == nil
            && !hasLocalMailWork
    }

    var hasMailActivity: Bool {
        if hasLocalMailWork { return true }
        guard let post = posts.last, let mail = post.mail else { return posts.contains(where: \.mine) }
        return posts.count > 1 || mail.attachments.contains(where: { $0.decoration != true })
            || mail.record != nil || mail.teamReference != nil
    }

    var hasLocalMailWork: Bool {
        lastReadPostID != nil || hasMailWorkInProgress
    }

    var hasMailWorkInProgress: Bool {
        !draft.isEmpty || hasConversationDraft || !notes.isEmpty
            || teamTo?.isEmpty == false || linkedResponses?.isEmpty == false
    }
}

/// Build once per Gmail batch, including outbound messages in the same batch.
package struct MailProtection {
    private var senders = Set<String>()
    private var conversations: Set<String>

    // Rechecking queued mail only needs drafts and linked team discussions.
    package init(conversationsIn db: Inbox) {
        conversations = Set(
            db.drafts.compactMap { draft in
                draft.intent?.root ?? db.threadID(for: draft)
            })
        if !db.team.isEmpty {
            let index = ConversationIndex(items: db.items, team: db.team)
            conversations.formUnion(index.discussions.keys)
            conversations.formUnion(index.parent.keys)
        }
    }

    package init(_ db: Inbox, incoming: [Item] = [], contacts: Set<String>) {
        self.init(conversationsIn: db)
        senders = Set(contacts.map { $0.lowercased() })
        senders.formUnion(db.people.map { $0.email.lowercased() })
        for batch in [db.items, incoming] {
            for item in batch where item.source == .gmail && !item.sample {
                for post in item.posts where post.mine {
                    guard let mail = post.mail else { continue }
                    senders.formUnion(mail.to.map { $0.lowercased() })
                    senders.formUnion(mail.cc.map { $0.lowercased() })
                }
            }
        }
        senders.remove("")
    }

    func hasConversation(_ item: Item) -> Bool { conversations.contains(item.id) }

    func contains(_ item: Item) -> Bool {
        conversations.contains(item.id) || senders.contains(item.correspondent.lowercased())
            || senders.contains(item.posts.last?.mail?.from.lowercased() ?? "")
    }
}

extension Inbox {
    /// No remote fetch. Cloud and CLI submissions still require the reviewed snapshot.
    package var canTriageExistingMail: Bool {
        !activeMailboxes.isEmpty
            && preferences.triage != .local && preferences.triageSources?.contains(.gmail) == true
    }

    private func existingMailCandidate(_ item: Item, protectedBy protection: MailProtection) -> DecisionInput? {
        guard item.source == .gmail, let owner = mailbox(for: item.mailAccount), !paused(owner.id),
            !protection.hasConversation(item)
        else { return nil }
        if preferences.triage.runsOnMac {
            if preferences.triage == .appleIntelligence, item.unverifiedAppleDecision != nil,
                item.isPriority(at: .now)
            {
                return candidate(item)
            }
            // Upgrade older action predictions once. Cloud decisions that left
            // the inbox alone are never submitted again by this pass.
            guard item.mailSignals?.priority == nil,
                (item.decision == nil && item.mailSignals == nil) || item.bucket == .needs
            else { return nil }
        } else if item.decision != nil || item.mailSignals != nil {
            return nil
        }
        return candidate(item)
    }

    @concurrent package func existingMail(contacts: Set<String>, automaticSince: Date? = nil) async -> [DecisionInput] {
        guard canTriageExistingMail, automaticSince == nil || preferences.triage.runsOnMac else { return [] }
        let protection = MailProtection(self, contacts: contacts)
        var results: [(tier: Int, date: Date, input: DecisionInput)] = []
        for item in items {
            if Task.isCancelled { return [] }
            if let automaticSince, item.date < automaticSince { continue }
            if let input = existingMailCandidate(item, protectedBy: protection) {
                // Start the automatic pass with likely conversations. A manual
                // review keeps the newest-first order shown in its preview.
                var tier = 0
                if automaticSince != nil {
                    let personal = !item.hasAutomationHints || item.posts.contains(where: \.mine)
                    if personal { tier = 2 } else if item.bucket == .needs || item.mailRoute == .important { tier = 1 }
                }
                results.append((tier, item.date, input))
            }
        }
        return results.sorted { ($0.tier, $0.date) > ($1.tier, $1.date) }.map(\.input)
    }

    package func canStillTriage(_ input: DecisionInput, protectedBy protection: MailProtection) -> Bool {
        guard canTriageExistingMail, let item = items.first(where: { $0.id == input.id }) else { return false }
        return existingMailCandidate(item, protectedBy: protection) == input
    }
}
