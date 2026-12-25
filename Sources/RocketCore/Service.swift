import Foundation

package struct Problem: LocalizedError, Sendable {
    package let errorDescription: String?
    package init(_ description: String) { errorDescription = description }
}

package enum SyncFailure: LocalizedError, Sendable {
    case signIn
    case gmailAPIDisabled(project: UInt64?)
    case throttle(TimeInterval)

    package var errorDescription: String? {
        switch self {
        case .signIn: "Access expired or was denied. Reconnect your Gmail account in Settings."
        case .gmailAPIDisabled(let project?):
            "Enable the Gmail API in Google Cloud project \(project), then wait a few minutes and try again."
        case .gmailAPIDisabled(nil):
            "Enable the Gmail API in the OAuth client’s Google Cloud project, then wait a few minutes and try again."
        case .throttle: "Rate limit reached. Rocket will wait before retrying."
        }
    }

    package var gmailSetupURL: URL? {
        guard case .gmailAPIDisabled(let project) = self else { return nil }
        let base = "https://console.cloud.google.com/apis/library/gmail.googleapis.com"
        return URL(string: base + (project.map { "?project=\($0)" } ?? ""))
    }
}

package struct SyncRetry: Sendable {
    package var attempts = 0
    package var retryAt: Date?
    package var blockedUntil: Date?
    package var offline = false
    package init() {}
    package mutating func failed(_ error: Error, now: Date, jitter: Double = .random(in: 0...5)) {
        attempts += 1
        blockedUntil = nil
        offline = (error as? URLError)?.code == .notConnectedToInternet
        var delay = min(900, 30 * pow(2.0, Double(min(attempts - 1, 5))))
        if let problem = error as? SyncFailure {
            switch problem {
            case .signIn, .gmailAPIDisabled:
                retryAt = nil
                return
            case .throttle(let seconds):
                delay = max(delay, seconds)
                blockedUntil = now.addingTimeInterval(seconds)
            }
        }
        retryAt = now.addingTimeInterval(delay + jitter)
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

package struct Transport: Sendable {
    package var fetch: @Sendable (URLRequest) async throws -> Data
    package init(fetch: @escaping @Sendable (URLRequest) async throws -> Data) { self.fetch = fetch }
    private static let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
    package static let live = Transport { request in
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw Problem("Invalid response.") }
        return try checked(data, response: response)
    }

    static func checked(_ data: Data, response: HTTPURLResponse) throws -> Data {
        switch response.statusCode {
        case 200..<300: return data
        case 400 where response.url?.host == "oauth2.googleapis.com": throw SyncFailure.signIn
        case 403 where String(decoding: data, as: UTF8.self).lowercased().contains("ratelimitexceeded"):
            throw SyncFailure.throttle(60)
        case 403 where response.url?.host == "gmail.googleapis.com":
            throw GoogleAccess.gmailForbidden(data)
        case 401, 403: throw SyncFailure.signIn
        case 404 where response.url?.host == "gmail.googleapis.com": throw MailError.missing
        case 429:
            throw SyncFailure.throttle(TimeInterval(response.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 60)
        default: throw Problem("The service returned HTTP \(response.statusCode). Check your connection settings.")
        }
    }

    static let decisions = Transport { request in
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw DecisionError.invalid }
        guard (200..<300).contains(response.statusCode) else { throw DecisionError.http(response.statusCode) }
        return data
    }
}

struct JSON {
    let value: Any?
    init(_ value: Any?) { self.value = value }
    init(data: Data) throws { value = try JSONSerialization.jsonObject(with: data) }
    subscript(key: String) -> JSON { JSON((value as? [String: Any])?[key]) }
    var items: [JSON] { (value as? [Any] ?? []).map(JSON.init) }
    var text: String { value as? String ?? "" }
    var bool: Bool { value as? Bool ?? false }
    var int: Int { value as? Int ?? 0 }
    func required(_ field: String) throws -> String {
        let s = self[field].text
        guard !s.isEmpty else { throw Problem("Missing \(field) in response.") }
        return s
    }
}

extension String {
    package var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    package func fallback(_ other: String) -> String { isEmpty ? other : self }
    func matches(_ pattern: String) -> Bool { range(of: pattern, options: .regularExpression) != nil }
}

package struct Service: Sendable {
    let token: String
    let transport: Transport
    package init(token: String, transport: Transport = .live) {
        self.token = token
        self.transport = transport
    }

    func request(
        _ endpoint: String, parameters: [String: String] = [:], additionalQuery: [URLQueryItem] = [],
        body: [String: Any]? = nil
    ) async throws
        -> JSON
    {
        try JSON(data: await fetch(endpoint, parameters: parameters, additionalQuery: additionalQuery, body: body))
    }

    // Some Gmail writes return 204 No Content. Keep JSON decoding strict for requests that expect a response.
    func fetch(
        _ endpoint: String, parameters: [String: String] = [:], additionalQuery: [URLQueryItem] = [],
        body: [String: Any]? = nil, method: String = "GET"
    ) async throws -> Data {
        guard var url = URLComponents(string: endpoint), url.scheme == "https", let host = url.host,
            ["gmail.googleapis.com", "people.googleapis.com"].contains(host),
            !token.isEmpty, !token.contains(where: \.isNewline)
        else { throw Problem("Invalid service or credential.") }
        if !parameters.isEmpty || !additionalQuery.isEmpty {
            url.queryItems = parameters.map { URLQueryItem(name: $0.key, value: $0.value) } + additionalQuery
            // Google decodes a literal plus as a space, including in addresses and page tokens.
            if host == "gmail.googleapis.com", let query = url.percentEncodedQuery {
                url.percentEncodedQuery = query.replacingOccurrences(of: "+", with: "%2B")
            }
        }
        guard let address = url.url else { throw Problem("Invalid service address.") }
        var req = URLRequest(url: address, timeoutInterval: 30)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        #if os(iOS)
            req.setValue("Rocket-iOS", forHTTPHeaderField: "User-Agent")
        #else
            req.setValue("Rocket-macOS", forHTTPHeaderField: "User-Agent")
        #endif
        if let body {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return try await transport.fetch(req)
    }
}
