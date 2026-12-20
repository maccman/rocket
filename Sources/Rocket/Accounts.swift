import AppKit
import CryptoKit
import LocalAuthentication
import LoginKeychain
import Network
import RocketCore
import Security

struct Credential: Codable, Sendable {
    var token: String
    var clientID: String?
    var secret: String?
    var refresh: String?
    var scopes: Set<String>?
    var expiresAt: Date?
    var projectID: String?

    static var desktopClient: DesktopClient? {
        let local = LocalPaths.support.appendingPathComponent("GoogleDesktopClient.json")
        let file = Bundle.main.url(forResource: "GoogleDesktopClient", withExtension: "json") ?? local
        return try? DesktopClient.read(Data(contentsOf: file))
    }

    func access() async throws -> String {
        try await refreshed(using: .live).token
    }

    func refreshed(using transport: Transport) async throws -> Credential {
        guard let refresh, let clientID, let secret else { return self }
        if let expiresAt, expiresAt.timeIntervalSinceNow > 90 { return self }
        return try await Self.exchange(
            [
                "client_id": clientID, "client_secret": secret, "refresh_token": refresh, "grant_type": "refresh_token",
            ], transport: transport)
    }

    static func exchange(_ fields: [String: String], transport: Transport = .live) async throws -> Credential {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var components = URLComponents()
        components.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        let data = try await transport.fetch(request)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let token = json["access_token"] as? String
        else {
            throw Problem("No Google access token returned.")
        }
        var scopes = (json["scope"] as? String).map { Set($0.components(separatedBy: " ")) }
        if scopes?.remove("profile") != nil { scopes?.insert(GoogleAccess.profile) }
        return Credential(
            token: token, clientID: fields["client_id"], secret: fields["client_secret"],
            refresh: json["refresh_token"] as? String,
            scopes: scopes,
            expiresAt: (json["expires_in"] as? Double).map { Date().addingTimeInterval($0) })
    }
}

/// Keep only a short-lived bearer token in memory between syncs. Each sync
/// still checks Keychain access and the identity of the current grant.
struct SyncToken {
    private let grant: SHA256.Digest
    private let token: String
    private let expiresAt: Date

    init?(_ credential: Credential, refreshed: Credential) {
        guard let grant = credential.grantID, let expiry = refreshed.expiresAt else { return nil }
        self.grant = grant
        token = refreshed.token
        expiresAt = expiry
    }

    func validToken(for credential: Credential) -> String? {
        guard expiresAt.timeIntervalSinceNow > 90, grant == credential.grantID else { return nil }
        return token
    }
}

extension Credential {
    fileprivate var grantID: SHA256.Digest? {
        guard let clientID, let refresh else { return nil }
        return SHA256.hash(data: Data("\(clientID)\n\(refresh)".utf8))
    }
}

/// Keep the credential and Gmail transport together for all mailbox operations.
struct AccountAccess: Sendable {
    var read: @Sendable (Connection, Bool) async throws -> Credential = Vault.read
    var save: @Sendable (String, Credential) throws -> Void = Vault.set
    var remove: @Sendable (String) throws -> Void = Vault.remove
    var transport: Transport = .live

    func service(for connection: Connection) async throws -> Service {
        let credential = try await read(connection, true)
        return Service(token: try await credential.access(), transport: transport)
    }
}

enum Vault {
    private static let backgroundReads = NSLock()
    static func account(for api: DecisionAPI) -> String {
        switch api {
        case .openAI: "OpenAI Decisions"
        case .jev: "TypeSafe Jev"
        case .gemini: "Gemini Decisions"
        case .geminiOAuth: "Gemini Decisions OAuth"
        }
    }

    @concurrent static func decisionCredential(_ api: DecisionAPI) async throws -> DecisionCredential {
        let credential = try get(account(for: api), interactive: false)
        if api == .geminiOAuth { return try await GeminiSession.shared.access(credential) }
        return .key(credential.token)
    }

    static func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Bundle.main.bundleIdentifier ?? "app.rocket",
            kSecAttrAccount as String: account,
        ]
    }
    struct InteractionRequired: LocalizedError {
        var errorDescription: String? { "Choose Sync Now to allow Keychain access." }
    }

    // Keychain reads can wait on macOS, even when the user has already granted access.
    @concurrent static func read(_ connection: Connection, interactive: Bool) async throws -> Credential {
        try get(connection.key, interactive: interactive)
    }

    static func get(_ account: String, interactive: Bool = true) throws -> Credential {
        var query = query(account)
        if !interactive {
            let context = LAContext()
            context.interactionNotAllowed = true
            query[kSecUseAuthenticationContext as String] = context
        }
        query[kSecReturnData as String] = true
        var data: CFTypeRef?
        var status = errSecSuccess
        if interactive {
            status = SecItemCopyMatching(query as CFDictionary, &data)
        } else {
            data = backgroundReads.withLock { RocketCopyPassword(query as CFDictionary, &status) }
        }
        if status == errSecInteractionNotAllowed || status == errSecInteractionRequired || status == errSecUserCanceled
            || status == errSecAuthFailed
        {
            throw InteractionRequired()
        }
        guard status == errSecSuccess, let bytes = data as? Data else {
            throw Problem("Can’t read \(account) in Keychain. Reconnect the account.")
        }
        return try JSONDecoder().decode(Credential.self, from: bytes)
    }
    static func set(_ account: String, _ credential: Credential) throws {
        var query = query(account)
        let data = try JSONEncoder().encode(credential)
        let change = [kSecValueData as String: data]
        var result = SecItemUpdate(query as CFDictionary, change as CFDictionary)
        if result == errSecItemNotFound {
            query[kSecValueData as String] = data
            query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            result = SecItemAdd(query as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw Problem("Can’t save credentials to Keychain (\(result)).") }
    }
    static func remove(_ account: String) throws {
        let result = SecItemDelete(query(account) as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else {
            throw Problem("Unable to remove Keychain entry.")
        }
    }
}

/// A one-use PKCE callback, listening only on an ephemeral IPv4 loopback port.
@MainActor final class GoogleLogin {
    private let open: (URL) -> Bool
    private let transport: Transport
    private var listener: NWListener?
    private var pending: CheckedContinuation<String, Error>?
    private var timeout: Task<Void, Never>?
    private let state = UUID().uuidString
    private var redirect = ""

    init(transport: Transport = .live, open: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        self.transport = transport
        self.open = open
    }

    func signIn(id: String, secret: String, purpose: GoogleAccess.Purpose = .gmail) async throws -> Credential {
        let verifier = UUID().uuidString + UUID().uuidString
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let socket = try NWListener(using: params)
        listener = socket
        let code = try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            socket.stateUpdateHandler = { [weak self] status in
                Task { @MainActor in
                    guard let self else { return }
                    switch status {
                    case .ready:
                        guard let port = self.listener?.port?.rawValue else {
                            self.cancel()
                            return
                        }
                        self.redirect = "http://127.0.0.1:\(port)/"
                        guard
                            let address = try? GoogleAccess.authorization(
                                clientID: id, port: port, state: self.state,
                                challenge: challenge, purpose: purpose), self.open(address)
                        else {
                            self.cancel()
                            return
                        }
                    case .failed: self.cancel()
                    default: break
                    }
                }
            }
            socket.newConnectionHandler = { [weak self] connection in
                connection.start(queue: .main)
                Task { @MainActor in self?.readLine(connection) }
            }
            socket.start(queue: .main)
            timeout = Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(600))
                    self?.cancel()
                } catch {}
            }
        }
        try Task.checkCancellation()
        let credential = try await Credential.exchange(
            [
                "client_id": id, "client_secret": secret, "code": code, "code_verifier": verifier,
                "grant_type": "authorization_code", "redirect_uri": redirect,
            ], transport: transport)
        guard credential.refresh != nil else { throw Problem("Google did not grant offline access. Try again.") }
        try purpose.validate(credential.scopes)
        return credential
    }

    private func readLine(_ connection: NWConnection, prefix: Data = Data()) {
        guard prefix.count < 16384, pending != nil else {
            connection.cancel()
            return
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384 - prefix.count) {
            [weak self] data, _, done, error in
            Task { @MainActor in
                guard let self, let data, !data.isEmpty, error == nil else {
                    connection.cancel()
                    return
                }
                let packet = prefix + data
                if let end = packet.firstIndex(of: 10) {
                    self.receive(String(decoding: packet[..<end], as: UTF8.self).trimmed, from: connection)
                } else if done {
                    connection.cancel()
                } else {
                    self.readLine(connection, prefix: packet)
                }
            }
        }
    }
    private func receive(_ line: String, from connection: NWConnection) {
        guard pending != nil, let callback = GoogleAccess.callback(line, state: state) else {
            connection.cancel()
            return
        }
        let result: Result<String, Error>
        switch callback {
        case .denied:
            result = .failure(
                Problem("Google sign-in was cancelled or access was denied. Try again when you’re ready."))
        case .wrongAccount:
            result = .failure(
                Problem(
                    "These credentials belong to another account. Sign in with the account that created the OAuth client or choose its JSON file."
                ))
        case .restricted:
            result = .failure(
                Problem(
                    "Your organization restricts access. Check with your Google Workspace administrator. Keep the JSON file private."
                ))
        case .granted(let value): result = .success(value)
        }
        let text: String
        switch result {
        case .success: text = "Return to Rocket to finish connecting your account."
        case .failure: text = "Google sign-in did not complete. Return to Rocket for details or to try again."
        }
        let message =
            "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n" + text
        connection.send(content: Data(message.utf8), completion: .contentProcessed { _ in connection.cancel() })
        pending?.resume(with: result)
        pending = nil
        cancel()
        NSApp?.activate(ignoringOtherApps: true)
    }
    func cancel() {
        pending?.resume(throwing: Problem("Google sign-in cancelled or timed out."))
        pending = nil
        timeout?.cancel()
        listener?.cancel()
        listener = nil
    }
}
