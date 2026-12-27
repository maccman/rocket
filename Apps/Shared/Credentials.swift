import CryptoKit
import Foundation
import LocalAuthentication
import RocketCore
import Security

#if os(macOS)
    import LoginKeychain
#endif

struct Credential: Codable, Sendable {
    var token: String
    var clientID: String?
    var secret: String?
    var refresh: String?
    var scopes: Set<String>?
    var expiresAt: Date?
    var projectID: String?

    #if os(macOS)
        static var desktopClient: DesktopClient? {
            let local = LocalPaths.support.appendingPathComponent("GoogleDesktopClient.json")
            let file = Bundle.main.url(forResource: "GoogleDesktopClient", withExtension: "json") ?? local
            return try? DesktopClient.read(Data(contentsOf: file))
        }
    #endif

    func access() async throws -> String {
        try await refreshed(using: .live).token
    }

    func refreshed(using transport: Transport) async throws -> Credential {
        guard let refresh, let clientID else { return self }
        if let expiresAt, expiresAt.timeIntervalSinceNow > 90 { return self }
        var fields = ["client_id": clientID, "refresh_token": refresh, "grant_type": "refresh_token"]
        #if os(macOS)
            guard let secret else { return self }
            fields["client_secret"] = secret
        #endif
        return try await Self.exchange(fields, transport: transport)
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
    typealias Restore = @Sendable () throws -> Void
    var read: @Sendable (Connection, Bool) async throws -> Credential = Vault.read
    var save: @Sendable (String, Credential) throws -> Void = Vault.set
    var backup: @Sendable (String) async throws -> Restore = Vault.backup
    var remove: @Sendable (String) throws -> Void = Vault.remove
    var transport: Transport = .live
    #if os(iOS)
        var setLockedAccess: @Sendable (Connection, Bool) throws -> Void = Vault.setLockedAccess
        var lockedAccess: @Sendable (Connection) throws -> Bool = Vault.lockedAccess
    #endif

    func service(for connection: Connection) async throws -> Service {
        let credential = try await read(connection, true)
        return Service(token: try await credential.refreshed(using: transport).token, transport: transport)
    }
}

enum Vault {
    #if os(macOS)
        private static let backgroundReads = NSLock()
    #endif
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
        var errorDescription: String? { "Unlock the device and choose Sync Now to allow Keychain access." }
    }

    // Keychain reads can wait on macOS, even when the user has already granted access.
    @concurrent static func read(_ connection: Connection, interactive: Bool) async throws -> Credential {
        try get(connection.key, interactive: interactive)
    }

    static func get(_ account: String, interactive: Bool = true) throws -> Credential {
        guard let bytes = try data(account, interactive: interactive) else {
            throw Problem("The saved sign-in is missing. Reconnect the account.")
        }
        return try JSONDecoder().decode(Credential.self, from: bytes)
    }

    // Reconnecting must be able to repair a malformed credential. Keep the
    // original bytes in memory just until the inbox transaction completes.
    @concurrent static func backup(_ account: String) async throws -> AccountAccess.Restore {
        let original = try data(account, interactive: true)
        return {
            if let original { try store(account, data: original) } else { try remove(account) }
        }
    }

    private static func data(_ account: String, interactive: Bool) throws -> Data? {
        var query = query(account)
        if !interactive {
            let context = LAContext()
            context.interactionNotAllowed = true
            query[kSecUseAuthenticationContext as String] = context
        }
        query[kSecReturnData as String] = true
        var data: CFTypeRef?
        #if os(macOS)
            var status = errSecSuccess
            if interactive {
                status = SecItemCopyMatching(query as CFDictionary, &data)
            } else {
                data = backgroundReads.withLock { RocketCopyPassword(query as CFDictionary, &status) }
            }
        #else
            let status = SecItemCopyMatching(query as CFDictionary, &data)
        #endif
        if status == errSecInteractionNotAllowed || status == errSecInteractionRequired || status == errSecUserCanceled
            || status == errSecAuthFailed
        {
            throw InteractionRequired()
        }
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = data as? Data else {
            throw Problem("Can’t read \(account) in Keychain. Reconnect the account.")
        }
        return bytes
    }

    static func set(_ account: String, _ credential: Credential) throws {
        try store(account, data: JSONEncoder().encode(credential))
    }

    private static func store(_ account: String, data: Data) throws {
        var query = query(account)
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
