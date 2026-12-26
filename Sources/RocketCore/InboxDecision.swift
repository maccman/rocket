import Foundation

package enum InboxCategory: String, CaseIterable, Codable, Sendable {
    case decision = "Decision"
    case blocker = "Blocker"
    case review = "Review"
    case task = "Task"
    case scheduling = "Scheduling"
    case finance = "Finance"
    case update = "Update"
    case other = "Other"
}

package struct MailSignals: Codable, Equatable, Sendable {
    let request: Double
    let response: Double
    // Old inboxes have only the two request hints. Missing evidence can never hide mail.
    var automated: Double?
    var important: Double?
    // A separate score for inclusion in Priority, independent of category confidence.
    var priority: Double?
    // Older classifications predate the separate Gmail kind question.
    var kind: MailKind?
    var kindConfidence: Double?
    var distinguishesPromotions: Bool?
    var applePriorityChecked: Bool?

    var lowRisk: Bool {
        guard let automated, let important else { return false }
        return automated >= 0.95 && important <= 0.05 && request <= 0.10 && response <= 0.10
    }

    package var possibleRequest: Bool { request >= 0.85 }
    package var possibleAnswer: Bool { response >= 0.85 }
    var worthSeeing: Bool { (priority ?? 0) >= 0.5 || possibleAnswer }
}

package struct InboxDecision: Codable, Equatable, Sendable {
    package enum Attention: String, Codable, Sendable {
        case urgent, action, information, routine
    }
    package let attention: Attention
    package let category: InboxCategory
    package let confidence: Double
    package let categoryConfidence: Double
    package var signals: MailSignals?
    // Apple returns discrete labels. Its binary flags are for routing, never percentages for display.
    package var categorical: Bool?
    // d3 uses the combined probability of the two Needs you labels.
    package var actionProbability: Double?
    static let deviceThreshold = 0.80
    var actionable: Bool { attention == .urgent || attention == .action }
    var canHide: Bool {
        guard actionProbability == nil, signals?.kind != .outreach else { return false }
        return attention == .routine && confidence >= 0.95 && signals?.lowRisk == true
            && categoryConfidence >= 0.7 && [.update, .finance, .other].contains(category)
    }

    package var label: String {
        switch attention {
        case .urgent: "Time-sensitive"
        case .action: "Action needed"
        case .information: "For information"
        case .routine: "Routine update"
        }
    }
}

extension Inbox {
    /// Re-route only untouched results from older builds. No new model requests.
    package mutating func normalizeReportRouting() {
        for i in items.indices {
            let item = items[i]
            guard item.isNotification, item.bucket == .needs, item.priority <= 2,
                let decision = item.decision, decision.confidence >= 0.8,
                decision.attention == .routine || decision.attention == .information,
                ["Codex", "Claude", "OpenAI"].contains(where: { item.reason == $0 + " · " + decision.label }),
                !rules.contains(where: { $0.matches(item) })
            else { continue }
            items[i].bucket = .inbox
        }
    }

    /// Never let a response move a snoozed or manually sorted item, or a later revision.
    @discardableResult package mutating func apply(
        _ result: InboxDecision, for input: DecisionInput, contacts: @autoclosure () -> Set<String>? = []
    ) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == input.id }),
            candidate(items[index]) == input
        else { return false }
        var item = items[index]
        item.apply(result, for: input) { candidate in
            guard let contacts = contacts() else { return false }
            return !MailProtection(self, contacts: contacts).contains(candidate)
        }
        items[index] = item
        #if os(macOS)
            if item.source == .gmail { queueReview(item) }
        #endif
        return true
    }
}

extension Item {
    fileprivate mutating func apply(_ result: InboxDecision, for input: DecisionInput, canFilter: (Item) -> Bool) {
        // Category and attention have independent confidence estimates.
        if source == .gmail {
            mailSignals = result.signals
            if mailSignals?.kind == .newsletter { mailSignals?.distinguishesPromotions = true }
        }
        decision = result.categoryConfidence >= 0.7 ? result : nil
        // A pin protects placement without canceling classification.
        if source == .gmail && pinned == true { return }

        if result.signals?.kind == .outreach, (result.signals?.kindConfidence ?? 0) >= 0.85,
            canBeColdOutreach,
            !MailRoute.protectFromOutreach(subject: input.evidence.subject, message: input.evidence.message),
            canFilter(self)
        {
            fileColdOutreach()
        } else if input.engine.runsOnMac {
            routeOnDevice(result, for: input)
        } else {
            routeExternal(result, for: input, canFilter: canFilter)
        }
        if source == .gmail { updateFilteredMailbox() }
    }

    private mutating func routeOnDevice(_ result: InboxDecision, for input: DecisionInput) {
        let provider = input.engine == .appleIntelligence ? "Apple Intelligence" : "On-device"
        if source == .gmail, let score = result.signals?.priority, let action = result.actionProbability {
            // The model already saw delivery hints. Do not penalize the same
            // alert again because the sender supplied an unsubscribe link.
            let asks = action >= 0.70 && result.signals?.possibleRequest == true
            if score >= 0.15 && (action >= InboxDecision.deviceThreshold || asks) && result.actionable {
                bucket = .needs
                priority = result.attention == .urgent ? 4 : 3
                reason = provider + " · " + result.label
            } else if !input.bucket.isFiltered || result.signals?.worthSeeing == true {
                bucket = .inbox
                priority = result.attention == .routine ? 1 : 2
                reason = provider + (result.attention == .routine ? " · Routine update" : " · For information")
            }
        } else if requestRouting == nil, let probability = result.actionProbability,
            (InboxDecision.deviceThreshold...1).contains(probability), result.actionable
        {
            bucket = .needs
            priority = max(priority, result.attention == .urgent ? 4 : 3)
            reason = provider + " · " + result.label
        }
    }

    private mutating func routeExternal(_ result: InboxDecision, for input: DecisionInput, canFilter: (Item) -> Bool) {
        // Gemini can be confident there's an outstanding request even when
        // it's uncertain which attention label fits. Keep the original scores.
        let strongGeminiRequest =
            source == .gmail && (input.engine == .gemini || input.engine == .geminiOAuth)
            && result.actionable && result.signals?.possibleRequest == true
        guard requestRouting == nil, result.confidence >= 0.8 || strongGeminiRequest else { return }
        switch result.attention {
        case .urgent, .action:
            bucket = .needs
            priority = result.attention == .urgent ? 4 : 3
        case .information, .routine:
            bucket = result.canHide && canHideAsRoutine && canFilter(self) ? .hidden : .inbox
            priority = result.attention == .information ? 2 : 1
        }
        reason =
            "\(input.engine.decisionAPI?.rawValue ?? input.engine.agent?.rawValue ?? "Local") · \(result.label)"
    }
}
