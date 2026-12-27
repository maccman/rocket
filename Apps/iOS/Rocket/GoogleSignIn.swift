import AuthenticationServices
import CryptoKit
import RocketCore
import SwiftUI

/// A single authorization attempt. The system browser owns the callback, and the
/// code exchange must use the verifier that produced this attempt's challenge.
struct GoogleSignIn {
    static var isConfigured: Bool { GoogleClients.bundled.primary != nil }

    let clientID: String
    let scheme: String
    let state: String
    private let purpose: GoogleAccess.Purpose
    private let verifier: String
    private let loginHint: String?
    var redirect: String { scheme + ":/oauth2redirect" }

    static func callbackScheme(for id: String) -> String? {
        guard let match = id.wholeMatch(of: /([a-z0-9]+(?:-[a-z0-9]+)*)\.apps\.googleusercontent\.com/),
            match.1 != "unconfigured"
        else { return nil }
        return "com.googleusercontent.apps." + match.1
    }

    init?(
        clientID: String? = GoogleClients.bundled.primary?.id,
        purpose: GoogleAccess.Purpose = .gmail,
        loginHint: String? = nil
    ) {
        guard let clientID, let scheme = Self.callbackScheme(for: clientID) else { return nil }
        self.clientID = clientID
        self.purpose = purpose
        self.loginHint = loginHint
        self.scheme = scheme
        state = Self.randomString()
        verifier = Self.randomString()
    }

    private static func randomString() -> String {
        var random = SystemRandomNumberGenerator()
        return Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &random) }).urlToken
    }

    var authorization: URL {
        get throws {
            try GoogleAccess.authorization(
                clientID: clientID, redirect: redirect, state: state,
                challenge: Data(SHA256.hash(data: Data(verifier.utf8))).urlToken, purpose: purpose,
                loginHint: loginHint)
        }
    }

    func exchange(_ response: URL, using transport: Transport) async throws -> Credential {
        guard let parts = URLComponents(url: response, resolvingAgainstBaseURL: false),
            parts.scheme == scheme, parts.host == nil, parts.user == nil, parts.port == nil, parts.fragment == nil,
            parts.percentEncodedPath == "/oauth2redirect", let fields = parts.queryItems,
            let callback = GoogleAccess.callback(fields, state: state)
        else { throw Problem("This sign-in response doesn’t match your request. Try again.") }
        switch callback {
        case .denied:
            let service = purpose == .gmail ? "Gmail" : "Google Cloud"
            throw Problem("Google didn’t grant \(service) access. You can try again at any time.")
        case .restricted:
            throw Problem("Google Workspace restricts access to this app. Try an account in the allowed organization.")
        case .wrongAccount:
            throw Problem("Choose the Google account that matches the profile you selected in Rocket.")
        case .granted(let code):
            try Task.checkCancellation()
            let credential = try await Credential.exchange(
                [
                    "code": code, "code_verifier": verifier, "redirect_uri": redirect,
                    "client_id": clientID, "grant_type": "authorization_code",
                ], transport: transport)
            try purpose.validate(credential.scopes)
            guard credential.refresh?.isEmpty == false else {
                throw Problem("Google didn’t return a refresh token. Sign in again to allow offline access.")
            }
            return credential
        }
    }
}

extension Data {
    fileprivate var urlToken: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

struct ConnectGmail: View {
    let m: Model
    var reconnecting: Connection?
    var connected: () -> Void = {}
    @Environment(\.webAuthenticationSession) private var browser
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @State private var task: Task<Void, Never>?
    @State private var issue: String?
    @State private var selection: String?

    private var choices: [GoogleClients.Client] {
        GoogleClients.bundled.available(for: m.db.mailboxes, reconnecting: reconnecting)
    }

    private var selected: GoogleClients.Client? {
        choices.first { $0.id == selection } ?? choices.first
    }

    var body: some View {
        GeometryReader { size in
            form(compact: size.size.height < 680)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(reconnecting == nil ? "Connect Gmail" : "Google sign-in")
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(task != nil)
        .onDisappear { task?.cancel() }
    }

    private func form(compact: Bool) -> some View {
        ScrollView {
            VStack(spacing: compact ? 16 : 20) {
                if !compact {
                    Artwork.rocket.resizable().scaledToFit().frame(width: 100).accessibilityHidden(true)
                }
                VStack(spacing: 8) {
                    Text(reconnecting == nil ? "Add a Gmail account" : "Reconnect Gmail")
                        .font(.title2.bold())
                    if let reconnecting, let mailbox = m.db.mailbox(for: reconnecting) {
                        Text(verbatim: mailbox.email).foregroundStyle(.secondary)
                    } else if GoogleClients.bundled.personal {
                        Text(
                            choices.isEmpty
                                ? "All accounts set up for this build are already connected."
                                : "Choose the matching account in Google’s sign-in window."
                        )
                        .foregroundStyle(.secondary)
                    } else if GoogleSignIn.isConfigured {
                        Text("Choose what to share with Rocket in Google’s sign-in window.")
                            .foregroundStyle(.secondary)
                    } else {
                        Text(
                            "This preview uses fictional mail. To sign in, install a build configured with a Google iOS client ID."
                        )
                        .foregroundStyle(.secondary)
                    }
                }.multilineTextAlignment(.center)
                if let selected, let name = selected.name {
                    if choices.count > 1 {
                        Picker(
                            "Google account",
                            selection: Binding(
                                get: { selected.id },
                                set: {
                                    selection = $0
                                    issue = nil
                                }
                            )
                        ) {
                            ForEach(choices) { option in
                                Text(verbatim: option.name ?? "").tag(option.id)
                            }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("google-account-picker")
                        .disabled(task != nil)
                    } else {
                        Label("\(name) account", systemImage: "lock.fill")
                            .font(.subheadline.weight(.medium))
                    }
                } else if reconnecting != nil && GoogleClients.bundled.personal {
                    Text("This account has no private sign-in in this build. Your saved mail stays here.")
                        .foregroundStyle(.secondary)
                }
                if selected != nil || !GoogleSignIn.isConfigured {
                    VStack(alignment: .leading, spacing: compact ? 14 : 20) {
                        Explanation(
                            "Read, archive and send email", icon: "envelope",
                            "Rocket sends when you tap Send. You have five seconds to undo. Gmail syncs read status, pins, snoozes and Priority decisions from your Mac."
                        )
                        Explanation(
                            "Check mail automatically", icon: "lock",
                            "After the first unlock, your Google sign-in stays available while locked, including permission to send. Rocket only checks for mail while locked."
                        )
                        Explanation(
                            "Contacts are optional", icon: "person.crop.circle",
                            "Allow read-only access for names, photos and address suggestions.")
                        Explanation(
                            "Keep a copy on this device", icon: "iphone",
                            reconnecting == nil
                                ? "Start with recent and starred inbox mail, then sync 30 days of Inbox and Sent."
                                : "Reconnecting keeps your messages, notes and drafts.")
                    }.padding(compact ? 16 : 20).background(.background, in: .rect(cornerRadius: 22))
                    if let issue {
                        Text(issue).font(.callout).foregroundStyle(.red).textSelection(.enabled)
                    }
                    if task != nil {
                        ProgressView("Connecting…")
                        Button("Cancel", role: .cancel) { task?.cancel() }
                    } else if GoogleSignIn.isConfigured {
                        Button(action: signIn) {
                            (scheme == .dark ? Artwork.signInDark : Artwork.signInLight)
                                .resizable().scaledToFit().frame(maxWidth: 220)
                        }
                        .buttonStyle(.plain).accessibilityLabel("Sign in with Google")
                        .disabled(!m.writable || m.restoringGmail)
                    } else if m.db.mailboxes.isEmpty {
                        Button("Try the sample inbox") {
                            m.finishWelcome(samples: true)
                            dismiss()
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("sample-from-gmail")
                    }
                }
            }.padding(compact ? 16 : 20).frame(maxWidth: 540)
        }
        .frame(maxWidth: .infinity)
    }

    private func signIn() {
        let address = reconnecting.flatMap { m.db.mailbox(for: $0)?.email }
        guard task == nil, let client = selected,
            let attempt = GoogleSignIn(clientID: client.id, loginHint: address)
        else { return }
        issue = nil
        task = Task {
            defer { task = nil }
            do {
                let response = try await browser.authenticate(
                    using: attempt.authorization, callback: .customScheme(attempt.scheme),
                    additionalHeaderFields: [:])
                let credential = try await attempt.exchange(response, using: m.access.transport)
                try Task.checkCancellation()
                try await m.connect(credential: credential, reconnecting: reconnecting, matchesAccount: client.accepts)
                connected()
                dismiss()
            } catch ASWebAuthenticationSessionError.canceledLogin {
            } catch is CancellationError {
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }
}

struct Explanation: View {
    let title: String
    let icon: String
    let detail: String

    init(_ title: String, icon: String, _ detail: String) {
        self.title = title
        self.icon = icon
        self.detail = detail
    }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title3).foregroundStyle(.tint).frame(width: 26).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.accessibilityElement(children: .combine)
    }
}
