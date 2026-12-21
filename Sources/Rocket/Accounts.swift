import AppKit
import CryptoKit
import Network
import RocketCore
import Security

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
