import CryptoKit
import Foundation
import RocketCore

/// Google Personal mode issues a client per account. A shared build retains a
/// single unrestricted client. Do not fall back to it if a private setup is invalid.
struct GoogleClients: Sendable {
    struct Client: Identifiable, Equatable, Sendable {
        let id: String
        let name: String?
        let match: String?

        func accepts(_ email: String) -> Bool {
            guard let match else { return true }
            return Self.fingerprint(email) == match
        }

        // This is a routing hint, not proof of identity. Google enforces creator-only
        // access and Rocket checks the authenticated Gmail profile before saving.
        static func fingerprint(_ email: String) -> String {
            let address = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return SHA256.hash(data: Data(address.utf8)).map { String(format: "%02x", $0) }.joined()
        }
    }

    static let bundled = GoogleClients(info: Bundle.main.infoDictionary ?? [:])
    let clients: [Client]
    var primary: Client? { clients.first }
    var personal: Bool { primary?.match != nil }

    init(info: [String: Any]) {
        clients = Self.read(info) ?? []
    }

    private static func read(_ info: [String: Any]) -> [Client]? {
        guard let primary = info["GoogleClientID"] as? String,
            let types = info["CFBundleURLTypes"] as? [[String: Any]]
        else { return nil }
        let schemes = Set(types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] })
        func registered(_ id: String) -> Bool {
            guard let callback = GoogleSignIn.callbackScheme(for: id) else { return false }
            return schemes.contains(callback)
        }
        guard registered(primary) else { return nil }
        guard let personal = info["GooglePersonalClients"] else {
            return [Client(id: primary, name: nil, match: nil)]
        }
        guard let entries = personal as? [[String: String]], entries.first?["clientID"] == primary else { return nil }
        var result: [Client] = []
        for entry in entries {
            guard let id = entry["clientID"], registered(id),
                let name = entry["name"], !name.trimmed.isEmpty,
                let match = entry["match"], match.wholeMatch(of: /[a-f0-9]{64}/) != nil,
                !result.contains(where: {
                    $0.id == id || $0.match == match || $0.name?.lowercased() == name.lowercased()
                })
            else { return nil }
            result.append(Client(id: id, name: name, match: match))
        }
        return result
    }

    func needsReconnect(_ mailbox: Mailbox, currentID: String?) -> Bool {
        guard personal, let currentID, let client = clients.first(where: { $0.accepts(mailbox.email) }) else {
            return false
        }
        return client.id != currentID
    }

    func available(for mailboxes: [Mailbox], reconnecting: Connection? = nil) -> [Client] {
        if let reconnecting {
            guard let box = mailboxes.first(where: { $0.id == reconnecting }) else { return [] }
            return clients.filter { $0.accepts(box.email) }
        }
        guard personal else { return clients }
        return clients.filter { client in !mailboxes.contains { client.accepts($0.email) } }
    }
}
