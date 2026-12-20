import Foundation
import Observation
import RocketCore

@MainActor protocol GoogleSigningIn: AnyObject {
    func signIn(id: String, secret: String, purpose: GoogleAccess.Purpose) async throws -> Credential
    func cancel()
}

extension GoogleLogin: GoogleSigningIn {}

/// One sheet owns one connection attempt at a time, including its browser sign-in.
@MainActor @Observable final class AccountSetup: Identifiable {
    let reconnecting: Connection?
    let desktop: DesktopClient?
    private let makeLogin: () -> any GoogleSigningIn
    private var login: (any GoogleSigningIn)?
    private(set) var task: Task<Void, Never>?
    private(set) var issue: (any Error)?
    private(set) var advanced = false
    private(set) var projectID: String?
    var client = "" {
        didSet { if oldValue != client { projectID = nil } }
    }
    var secret = ""
    var oauth = true {
        didSet {
            secret = ""
            projectID = nil
            issue = nil
        }
    }

    init(
        reconnecting: Connection? = nil, desktop: DesktopClient? = Credential.desktopClient,
        makeLogin: @escaping () -> any GoogleSigningIn = { GoogleLogin() }
    ) {
        self.reconnecting = reconnecting
        self.desktop = desktop
        self.makeLogin = makeLogin
    }

    var builtIn: Bool { !advanced && desktop != nil }
    var canConnect: Bool {
        task == nil && (builtIn || (!secret.trimmed.isEmpty && (!oauth || !client.trimmed.isEmpty)))
    }

    func toggleAdvanced() {
        advanced.toggle()
        oauth = true
    }

    @discardableResult func importClient(_ read: () throws -> DesktopClient?) -> Bool {
        guard task == nil else { return false }
        do {
            guard let imported = try read() else { return false }
            // A user-selected JSON file always wins over a client configured on this Mac.
            if desktop != nil { advanced = true }
            client = imported.id
            secret = imported.secret
            projectID = imported.projectID.flatMap { GoogleAccess.validProject($0) ? $0 : nil }
            issue = nil
            return true
        } catch {
            issue = error
            return false
        }
    }

    func clearIssue() { issue = nil }

    /// Only an explicit reconnect can read the selected mailbox's client from Keychain.
    /// The existing access and refresh tokens never enter the setup form.
    func reuseClient(from model: Model, onLoaded: @escaping () -> Void) {
        guard task == nil, oauth, let reconnecting, let email = model.db.mailbox(for: reconnecting)?.email else {
            return
        }
        issue = nil
        task = Task {
            guard !Task.isCancelled else { return }
            let stored = try? await model.access.read(reconnecting, true)
            guard !Task.isCancelled else { return }
            task = nil
            guard model.db.mailbox(for: reconnecting)?.email == email else {
                issue = Problem("Account disconnected.")
                return
            }
            guard let stored,
                let saved = try? DesktopClient.validated(
                    id: stored.clientID, secret: stored.secret, projectID: stored.projectID)
            else {
                issue = Problem(
                    "Rocket couldn’t load OAuth credentials for this mailbox. Try Keychain again or import the Desktop app JSON file from Google Cloud."
                )
                return
            }
            if importClient({ saved }) { onLoaded() }
        }
    }

    func connect(to model: Model, onConnected: @escaping () -> Void) {
        guard canConnect else { return }
        issue = nil
        let selectedClient = builtIn ? desktop : nil
        let id = selectedClient?.id ?? client.trimmed
        let token = selectedClient?.secret ?? secret.trimmed
        let project = builtIn ? desktop?.projectID : projectID
        task = Task { [oauth] in
            defer {
                if !Task.isCancelled {
                    login = nil
                    task = nil
                }
            }
            guard !Task.isCancelled else { return }
            do {
                var credential: Credential
                if oauth {
                    let auth = makeLogin()
                    login = auth
                    credential = try await auth.signIn(id: id, secret: token, purpose: .gmail)
                    try Task.checkCancellation()
                    credential.projectID = project.flatMap { GoogleAccess.validProject($0) ? $0 : nil }
                    login = nil
                } else {
                    credential = Credential(token: token)
                }
                try await model.connect(credential: credential, reconnecting: reconnecting)
                if !Task.isCancelled { onConnected() }
            } catch {
                if !Task.isCancelled { issue = error }
            }
        }
    }

    func cancelSignIn() {
        task?.cancel()
        login?.cancel()
        login = nil
        task = nil
    }

    func cancel() {
        cancelSignIn()
        advanced = false
        oauth = true
        client = ""
        secret = ""
        projectID = nil
        issue = nil
    }
}
