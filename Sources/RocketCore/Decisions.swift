import Foundation

package enum DecisionCredential: Sendable, Equatable {
    case key(String)
    case google(accessToken: String, project: String)
}

package enum DecisionAPI: String, Sendable {
    case openAI = "OpenAI"
    case jev = "Jev"
    case gemini = "Gemini"
    case geminiOAuth = "Gemini on Google Cloud"

    func request(using credential: DecisionCredential) throws -> URLRequest {
        let url: URL
        let token: String
        switch (self, credential) {
        case (.openAI, .key(let key)):
            url = URL(string: "https://api.openai.com/v1/decisions")!
            token = key
        case (.jev, .key(let key)):
            url = URL(string: "https://api.typesafe.ai/v1/systemone")!
            token = key
        case (.gemini, .key(let key)):
            url = URL(string: "https://generativelanguage.googleapis.com/v1beta/decisions")!
            token = key
        case (.geminiOAuth, .google(let accessToken, let project)):
            guard GoogleAccess.validProject(project) else { throw DecisionError.noKey }
            url = URL(
                string: "https://aiplatform.googleapis.com/v1beta1/projects/\(project)/locations/global/decisions")!
            token = accessToken
        default: throw DecisionError.noKey
        }
        guard !token.isEmpty, !token.contains(where: \.isWhitespace) else { throw DecisionError.noKey }
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if self == .gemini {
            request.setValue(token, forHTTPHeaderField: "x-goog-api-key")
        } else {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if case .google(_, let project) = credential {
            request.setValue(project, forHTTPHeaderField: "X-Goog-User-Project")
        }
        return request
    }
}

package enum DecisionError: LocalizedError, Equatable, Sendable {
    case http(Int)
    case invalid, noKey, offline
    package var errorDescription: String? { message(for: .openAI) }

    package func message(for api: DecisionAPI) -> String {
        let provider = api.rawValue
        switch self {
        case .noKey where api == .geminiOAuth, .http(401) where api == .geminiOAuth:
            return "Sign in to Gemini again in Settings → Triage and unlock Keychain."
        case .http(403) where api == .geminiOAuth, .http(404) where api == .geminiOAuth:
            return "Check the Google Cloud project ID, billing, Gemini platform API and permissions."
        case .http(400) where api == .gemini:
            return "Gemini rejected the request. Check your API key and project settings."
        case .http(401), .http(403): return "Check the \(provider) API key and model access."
        case .http(402) where api == .jev: return "Check your TypeSafe AI credits and billing."
        case .http(429): return "\(provider) rate limit or quota reached. Check API usage and billing."
        case .http(let code): return "\(provider) returned HTTP \(code)."
        case .invalid: return "\(provider) returned an unexpected decision."
        case .noKey: return "Check the \(provider) API key in Settings and unlock Keychain."
        case .offline: return "Couldn’t reach \(provider). Check your connection."
        }
    }
}

package struct Decisions: Sendable {
    private let transport: Transport
    package init() { self.transport = .decisions }
    package init(transport: Transport) { self.transport = transport }

    private func fetch(_ payload: some Encodable & Sendable, api: DecisionAPI, credential: DecisionCredential)
        async throws -> Data
    {
        var request = try api.request(using: credential)
        request.httpBody = try JSONEncoder().encode(payload)
        try Task.checkCancellation()
        do {
            let data = try await transport.fetch(request)
            try Task.checkCancellation()
            return data
        } catch let issue as DecisionError { throw issue } catch {
            try Task.checkCancellation()
            throw DecisionError.offline
        }
    }

    private func evaluate(_ evidence: DecisionInput.Evidence, api: DecisionAPI, credential: DecisionCredential)
        async throws -> InboxDecision
    {
        let mail = evidence.source == Source.gmail.rawValue
        switch api {
        case .openAI:
            let data = try await fetch(OpenAIRequest(evidence), api: api, credential: credential)
            return try Self.decode(data, mail: mail)
        case .jev:
            let data = try await fetch(NamedDecisions.Jev(evidence), api: api, credential: credential)
            return try NamedDecisions.decode(data, mail: mail)
        case .gemini, .geminiOAuth:
            let data = try await fetch(NamedDecisions.Gemini(evidence), api: api, credential: credential)
            return try NamedDecisions.decode(
                data, mail: mail, expectsPriority: NamedDecisions.Gemini.asksPriority(evidence))
        }
    }

    func classifyMail(_ inputs: [DecisionInput], credential: DecisionCredential) async throws -> [DecisionOutcome] {
        let data = try await fetch(MailGroup(inputs), api: .openAI, credential: credential)
        return try Self.decodeGroup(data, count: inputs.count)
    }

    package func classify(_ input: DecisionInput, credential: DecisionCredential) async throws -> InboxDecision {
        guard let api = input.engine.decisionAPI else { throw DecisionError.invalid }
        if case .google(_, let project) = credential, input.geminiProject != project { throw DecisionError.noKey }
        return try await evaluate(input.evidence, api: api, credential: credential)
    }

    static let sample = DecisionInput.Evidence(
        source: "Agent notification", subject: "Release approval needed",
        message: "The build passed. Please decide today whether to publish it.")

    package func test(api: DecisionAPI, credential: DecisionCredential) async throws -> InboxDecision {
        try await evaluate(Self.sample, api: api, credential: credential)
    }
}

// Both response formats must satisfy the same confidence and completeness checks.
extension Decisions {
    struct Answer: Decodable {
        let type: String
        var name: String
        let choice: String?
        let confidence: Double?
        let probability: Double?

        var validProbability: Double? {
            guard type == "predicate", let probability, (0...1).contains(probability) else { return nil }
            return probability
        }
    }

    static func decode(_ answers: [Answer], mail: Bool) throws -> InboxDecision {
        guard answers.count == (mail ? mailQuestionCount : 2),
            let route = answers.first(where: { $0.name == "attention" && $0.type == "choice" }),
            let topic = answers.first(where: { $0.name == "category" && $0.type == "choice" }),
            let confidence = route.confidence, (0...1).contains(confidence),
            let categoryConfidence = topic.confidence, (0...1).contains(categoryConfidence),
            let attention = InboxDecision.Attention(rawValue: route.choice ?? ""),
            let category = InboxCategory(rawValue: topic.choice ?? "")
        else { throw DecisionError.invalid }
        var result = InboxDecision(
            attention: attention, category: category, confidence: confidence, categoryConfidence: categoryConfidence)
        if mail {
            guard let type = answers.first(where: { $0.name == "kind" && $0.type == "choice" }),
                let kind = MailKind(rawValue: type.choice ?? ""),
                let kindConfidence = type.confidence, (0...1).contains(kindConfidence),
                let request = answers.first(where: { $0.name == "request" })?.validProbability,
                let automated = answers.first(where: { $0.name == "automated" })?.validProbability,
                let important = answers.first(where: { $0.name == "important" })?.validProbability,
                let response = answers.first(where: { $0.name == "response" })?.validProbability
            else { throw DecisionError.invalid }
            result.signals = MailSignals(
                request: request, response: response, automated: automated, important: important,
                kind: kind, kindConfidence: kindConfidence)
        }
        return result
    }
}
