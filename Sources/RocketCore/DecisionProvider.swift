import Foundation

enum DecisionOutcome: Sendable {
    case decision(InboxDecision)
    case retry, refused
}

/// Run one scheduled request. Only the queue owns callbacks and can decide whether
/// an input is still authorized after login, credential lookup or classification.
@MainActor struct DecisionProvider {
    let client: Decisions
    let onDevice: @Sendable (DecisionInput.Evidence) async throws -> InboxDecision
    let appleIntelligence: @Sendable (DecisionInput.Evidence) async throws -> InboxDecision?
    let credential: @Sendable (DecisionAPI) async throws -> DecisionCredential

    func classify(_ inputs: [DecisionInput], current: (DecisionInput) -> Bool) async throws
        -> [(DecisionInput, DecisionOutcome)]
    {
        guard let first = inputs.first(where: current) else { return [] }
        if first.engine == .onDevice {
            return [(first, .decision(try await onDevice(first.evidence)))]
        }
        if first.engine == .appleIntelligence {
            let decision = try await appleIntelligence(first.evidence)
            return [(first, decision.map(DecisionOutcome.decision) ?? .refused)]
        }
        #if os(macOS)
            if let agent = first.engine.agent {
                let cli = CLITriage(agent: agent, path: first.path)
                let decision = try await cli.classify(first.evidence) { current(first) }
                return [(first, .decision(decision))]
            }
        #endif
        guard let api = first.engine.decisionAPI else { return [] }
        let credential = try await credential(api)
        // Refetches can reveal a passcode or change consent while awaiting a key.
        // Keep the exact order of the remaining inputs for matching grouped answers.
        let work = inputs.filter(current)
        guard let input = work.first else { return [] }
        if work.count == 1 {
            return [(input, .decision(try await client.classify(input, credential: credential)))]
        }
        do {
            let outcomes = try await client.classifyMail(work, credential: credential)
            return Array(zip(work, outcomes))
        } catch let error as DecisionError {
            // Retry only a rejected or undecodable group as individual requests.
            // Transport, authentication and quota failures must stop the pass.
            switch error {
            case .invalid, .http(400), .http(413), .http(422): return work.map { ($0, .retry) }
            default: throw error
            }
        }
    }
}
