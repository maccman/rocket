import Foundation

package enum TriageEngine: String, Codable, CaseIterable, Sendable {
    case local, codex, claude, api, onDevice, jev, gemini, geminiOAuth, appleIntelligence

    package var runsOnMac: Bool { self == .onDevice || self == .appleIntelligence }

    package var localModelName: String {
        self == .appleIntelligence ? "Apple Intelligence" : "d3"
    }

    package var decisionAPI: DecisionAPI? {
        switch self {
        case .api: .openAI
        case .jev: .jev
        case .gemini: .gemini
        case .geminiOAuth: .geminiOAuth
        case .local, .onDevice, .appleIntelligence, .codex, .claude: nil
        }
    }

    package var agent: Source? {
        switch self {
        case .codex: .codex
        case .claude: .claude
        case .local, .api, .onDevice, .appleIntelligence, .jev, .gemini, .geminiOAuth: nil
        }
    }
}

package struct Rule: Codable, Sendable, Identifiable, Equatable {
    package var id: UUID = UUID()
    package var source: Source
    package var mailAccount: String?
    package var sender: String
    package var phrase: String
    package var bucket: Bucket
    package init(_ source: Source, sender: String = "", phrase: String = "", bucket: Bucket, mailAccount: String? = nil)
    {
        self.source = source
        self.mailAccount = mailAccount
        self.sender = sender
        self.phrase = phrase
        self.bucket = bucket
    }
    package func matches(_ item: Item) -> Bool {
        source == item.source && mailAccount == item.mailAccount
            && (!phrase.isEmpty || !sender.isEmpty)
            && (sender.isEmpty || item.correspondent.caseInsensitiveCompare(sender) == .orderedSame)
            && (phrase.isEmpty || (item.title + " " + item.preview).localizedCaseInsensitiveContains(phrase))
    }
    package var subject: String { phrase.isEmpty ? sender : "“\(phrase)”" }
}

package enum Triage {
    package static let moved = "Moved by you"
    static let automated = "Looks like an automated update"
    static let coldOutreach = "Unsolicited outreach"
    private static let urgent = [
        "urgent", "asap", "by today", "blocked", "deadline", "today?", "before ", "review requested",
    ].map(FoldedText.init)
    private static let routine = [
        "receipt for", "unsubscribe", "newsletter", "weekly digest", "build passed", "successfully deployed",
    ].map(FoldedText.init)
    private static let requests = ["?", "please "].map(FoldedText.init)

    package static func sort(_ item: inout Item, rules: [Rule], protectedMail: Bool = false) {
        item.mailRoute = nil
        let routing = item.requestRouting
        if routing == .assigned {
            item.bucket = .needs
            item.reason = "Request for you"
            item.priority = 4
            return
        }
        if let rule = rules.last(where: { $0.matches(item) }) {
            item.bucket = rule.bucket
            item.reason = "Your rule for \(rule.subject)"
            item.priority = rule.bucket == .needs ? 4 : 1
        } else if routing == .informational {
            item.bucket = .inbox
            item.priority = 2
            item.reason = "Team request update"
        } else if routing == .review {
            item.bucket = .needs
            item.priority = 3
            item.reason = "Reply ready for review"
        } else if item.posts.last?.mine == true {
            item.bucket = .active
            item.priority = 2
            item.reason = "You replied last"
        } else if item.source == .gmail && !item.sample {
            MailRoute.sort(&item, protected: protectedMail)
        } else {
            classify(&item)
        }
    }

    private static func classify(_ item: inout Item) {
        let text = FoldedText(item.title + " " + item.preview)
        if urgent.contains(where: text.contains) {
            item.bucket = .needs
            item.priority = 4
            item.reason = "Time-sensitive request"
        } else if routine.contains(where: text.contains) {
            item.bucket = .hidden
            item.priority = 1
            item.reason = automated
        } else if requests.contains(where: text.contains) || item.source.agent || item.priority == 4 {
            item.bucket = .needs
            item.priority = max(3, item.priority)
            item.reason = item.source.agent ? "Waiting for you" : "Asks you"
        } else {
            item.bucket = .inbox
            item.reason = "No direct request detected"
            item.priority = 2
        }
    }
}
