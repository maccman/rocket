import CryptoKit
import Foundation
import RocketCore

/// The queue reads the grant from Keychain for each job. Share only the short-lived
/// access token and any refresh in progress across concurrent requests for that grant.
actor GeminiSession {
    static let shared = GeminiSession()
    private let transport: Transport
    private var identity: SHA256.Digest?
    private var cached: Credential?
    private var refreshing: Task<Credential, Error>?

    init(transport: Transport = .live) { self.transport = transport }

    func reset() {
        refreshing?.cancel()
        refreshing = nil
        cached = nil
        identity = nil
    }

    func access(_ grant: Credential) async throws -> DecisionCredential {
        guard let project = grant.projectID, GoogleAccess.validProject(project),
            let client = grant.clientID, !client.isEmpty, let secret = grant.secret, !secret.isEmpty,
            let refresh = grant.refresh, !refresh.isEmpty, grant.scopes?.contains(GoogleAccess.cloud) == true
        else { throw DecisionError.noKey }
        try Task.checkCancellation()
        let id = SHA256.hash(data: Data("\(project)\n\(client)\n\(refresh)".utf8))
        if id != identity {
            reset()
            identity = id
        }
        let current = cached ?? grant
        if let expiry = current.expiresAt, expiry.timeIntervalSinceNow > 60, !current.token.isEmpty {
            return .google(accessToken: current.token, project: project)
        }
        let task: Task<Credential, Error>
        if let refreshing {
            task = refreshing
        } else {
            task = Task { [transport] in
                do {
                    let result = try await Credential.exchange(
                        [
                            "client_id": client, "client_secret": secret, "refresh_token": refresh,
                            "grant_type": "refresh_token",
                        ], transport: transport)
                    guard !result.token.isEmpty, result.scopes?.contains(GoogleAccess.cloud) != false,
                        let expiry = result.expiresAt, expiry > .now
                    else { throw DecisionError.noKey }
                    return result
                } catch SyncFailure.signIn { throw DecisionError.noKey } catch is URLError {
                    throw DecisionError.offline
                } catch { throw DecisionError.noKey }
            }
            refreshing = task
        }
        defer { if refreshing == task { refreshing = nil } }
        let result = try await task.value
        guard identity == id, !task.isCancelled else { throw CancellationError() }
        cached = result
        try Task.checkCancellation()
        return .google(accessToken: result.token, project: project)
    }
}
