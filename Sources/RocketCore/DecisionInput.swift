import Foundation

/// A snapshot identifies one message revision. Only Evidence is sent over the network.
package struct DecisionInput: Equatable, Sendable {
    package struct Evidence: Encodable, Equatable, Sendable {
        package let source: String
        package let subject: String
        package let message: String
        package var gmailContext: String?
        package var previousMessage: String?
        // Only the on-device Apple review can reuse a previous classification.
        var unverifiedAppleDecision: InboxDecision?
        private enum CodingKeys: String, CodingKey { case source, subject, message }

        package init(source: String, subject: String, message: String) {
            self.source = source
            self.subject = subject
            self.message = message
        }
    }
    package let id: String
    package let source: Source
    let revision: String
    let account: String?
    let postID: String
    let bucket: Bucket
    let reason: String
    let evidence: Evidence
    let engine: TriageEngine
    let geminiProject: String?
    let path: String

    init?(_ item: Item, rules: [Rule], preferences: Preferences) {
        guard !item.sample, item.reportStatus == nil, item.reportAttention == nil,
            item.isNotification || !item.source.agent,
            let post = item.posts.last, !post.mine,
            !item.isNotification || post.id == item.revision || item.id.hasPrefix("report:"),
            item.bucket == .needs || item.bucket == .inbox
                || (preferences.triage.runsOnMac && item.legacyAutomaticHide),
            item.reason != Triage.moved, !rules.contains(where: { $0.matches(item) })
        else { return nil }
        engine = preferences.triage
        guard let evidence = Evidence(item: item, post: post, engine: engine) else { return nil }
        self.evidence = evidence
        geminiProject = engine == .geminiOAuth ? preferences.geminiProject : nil
        path = engine.agent.flatMap { preferences.paths[$0.rawValue] } ?? ""
        id = item.id
        source = item.source
        revision = item.revision
        account = item.mailAccount
        postID = post.id
        bucket = item.bucket
        reason = item.reason
    }
}

extension DecisionInput.Evidence {
    fileprivate init?(item: Item, post: Post, engine: TriageEngine) {
        let mail = item.source == .gmail
        if mail, !engine.runsOnMac, post.mail?.hasPasscodeHeader == true { return nil }
        self.init(
            source: item.isNotification ? "Agent notification" : item.source.rawValue,
            subject: Self.excerpt(item.title, limit: 320, mail: mail),
            message: Self.excerpt(mail ? post.readableText : post.text, limit: 1600, mail: mail))
        guard mail else { return }
        if engine.runsOnMac {
            if engine == .appleIntelligence { unverifiedAppleDecision = item.unverifiedAppleDecision }
            addMailContext(item, post: post)
        } else {
            // A code and its label can be far apart, even across a signature.
            for value in [subject, message, MailRoute.cleaned(item.title), MailRoute.cleaned(post.text)] {
                if MailRoute.accessCode.matches(value.singleLine) { return nil }
            }
        }
    }

    private static func excerpt(_ value: String, limit: Int, mail: Bool) -> String {
        let text = mail ? MailRoute.cleaned(String(decoding: value.utf8.prefix(limit * 5), as: UTF8.self)) : value
        if text.utf8.count <= limit { return text }
        // Round down to the last complete Unicode scalar.
        var end = text.utf8.index(text.startIndex, offsetBy: limit)
        while end.samePosition(in: text.unicodeScalars) == nil { end = text.utf8.index(before: end) }
        return String(text.unicodeScalars[..<end])
    }

    private mutating func addMailContext(_ item: Item, post: Post) {
        var hints = [String]()
        if let mail = post.mail?.hints {
            if mail.promoted { hints.append("Gmail promotions") }
            if mail.automated { hints.append("automated or Gmail updates/social") }
            if mail.important { hints.append("Gmail predicts important") }
            if mail.list { hints.append("mailing list header") }
        }
        if item.hasUnsubscribeLink { hints.append("unsubscribe link") }
        if item.knownCorrespondent == true { hints.append("known correspondent") }
        if item.posts.contains(where: \.mine) { hints.append("recipient has replied in this thread") }
        if post.mail != nil {
            hints.append("received " + post.date.formatted(.iso8601.year().month().day()))
            if let prior = item.posts.dropLast().last, prior.mail != nil, prior.mail?.teamReference == nil {
                let role = prior.mine ? "You wrote: " : "They wrote: "
                previousMessage = role + Self.excerpt(prior.readableText, limit: 384, mail: true)
            }
        }
        if !hints.isEmpty { gmailContext = hints.joined(separator: ", ") }
    }
}

extension Inbox {
    package func candidate(_ item: Item) -> DecisionInput? {
        guard preferences.triage != .local,
            preferences.triageSources?.contains(item.source.agent ? .local : item.source) == true
        else { return nil }
        if item.source == .gmail {
            let device = preferences.triage.runsOnMac
            if !mailboxes.isEmpty {
                guard let owner = mailbox(for: item.mailAccount), !paused(owner.id) else { return nil }
            }
            guard item.sharedPriority == nil, item.historyOnly != true,
                item.inInbox || (device && item.legacyAutomaticHide),
                item.requestRouting == nil, !item.hasMailWorkInProgress,
                !item.reason.hasPrefix("Your rule for "),
                item.reason != "Team reply", item.reason != "Snooze ended", replyDraft(for: item) == nil,
                !drafts.contains(where: { $0.intent?.root == item.id }),
                item.posts.last?.mail?.teamReference == nil
            else { return nil }
        }
        return DecisionInput(item, rules: rules, preferences: preferences)
    }

    package func isCurrent(_ input: DecisionInput) -> Bool {
        guard let item = items.first(where: { $0.id == input.id }) else { return false }
        return candidate(item) == input
    }
}
