import AppKit
import RocketCore
import SwiftUI

/// This is the entire clipboard payload. Never interpolate the selected account, path, or JSON.
enum GmailGuide {
    static let personal = URL(string: "https://console.cloud.google.com/auth/overview/personal?clientType=desktop")!
    static let gmail = URL(string: "https://console.cloud.google.com/apis/library/gmail.googleapis.com")!
    static let people = URL(string: "https://console.cloud.google.com/apis/library/people.googleapis.com")!

    static let instructions = """
        Help me create Google OAuth credentials to connect my Gmail account to Rocket, a Mac email app. Use my browser to work in Google Cloud Console. Stay on Google’s setup pages. Never open my inbox or read, copy, upload or ask me to paste credentials, tokens, screenshots or file contents.

        1. Open \(personal.absoluteString) and let me sign in and confirm which Google account to use. Personal mode works only for the creator. Prepare a new, dedicated Personal project for Rocket and choose Desktop app. Name it Rocket if asked. Leave existing projects and credentials alone.

        2. Pause before accepting terms or creating the OAuth client. Hand the browser to me. Remind me to review the form, accept the terms if I agree, continue, click Download JSON before closing the confirmation dialog, then close it. Don’t view the credentials or open the file. Wait for me to say the dialog is closed.

        3. Resume in the new Rocket project only. Check the Google account and unique project ID on each API page. If either differs or you can’t identify the new project, pause and ask me to select it. Check the Gmail API and People API. Enable each one if it’s off.
        \(gmail.absoluteString)
        \(people.absoluteString)

        4. Once both are enabled, tell me to import the downloaded JSON file into Rocket and sign in with the same Google account. I’ll review Gmail and optional Contacts access myself.

        If Personal mode is unavailable, the project is unclear, or Google requires billing, admin approval or extra permissions, stop and explain. Don’t publish an app, add users, change access policies or authorize mail access.
        """
}

/// Shared by first run and Connections. Review shows the filename and project, never the client secret.
struct GmailCredentials: View {
    let m: Model
    let setup: AccountSetup
    var advanced: (() -> Void)?
    let back: () -> Void
    let connected: () -> Void

    private enum Page { case reconnect, agent, manual, download, review }
    private enum Panel: String, Identifiable {
        case preview, help
        var id: Self { self }
    }

    @State private var page: Page
    @State private var previous: Page = .agent
    @State private var panel: Panel?
    @State private var copied = false
    @State private var copyFailed = false
    @State private var targeted = false
    @State private var filename: String?

    init(
        m: Model, setup: AccountSetup, advanced: (() -> Void)? = nil,
        back: @escaping () -> Void, connected: @escaping () -> Void
    ) {
        self.m = m
        self.setup = setup
        self.advanced = advanced
        self.back = back
        self.connected = connected
        _page = State(initialValue: setup.reconnecting == nil ? .agent : .reconnect)
    }

    private var busy: Bool { setup.task != nil }
    private var owner: String? { setup.reconnecting.flatMap { m.db.mailbox(for: $0)?.email } }
    private var title: String {
        switch page {
        case .reconnect: return "Reconnect Gmail"
        case .agent, .manual:
            if owner != nil { return "Reconnect Gmail" }
            return m.db.mailboxes.isEmpty ? "Connect Gmail" : "Add a Gmail account"
        case .download: return "Import Google OAuth credentials"
        case .review: return "Sign in to Gmail"
        }
    }
    private var subtitle: String {
        if let owner, page != .download && page != .reconnect {
            return "Use the Google Cloud credentials for \(owner) and sign in with that account to resume syncing."
        }
        switch page {
        case .agent:
            if !m.db.mailboxes.isEmpty {
                return
                    "Use the Google account you’re adding to create its own OAuth credentials in Google Cloud. Mail from all your accounts will appear in the same inbox."
            }
            return
                "You’ll download a JSON file from Google Cloud for each Gmail account. It contains the OAuth credentials that identify Rocket to Google."
        case .manual:
            return
                "Create a new OAuth client for Rocket in Google Cloud. Use the same account when you sign in to Gmail."
        case .download:
            return
                "Paste the instructions into your browser agent. It’ll pause so you can review Google’s form and create an OAuth client for Rocket."
        case .reconnect:
            return
                "Sign in again to update permissions or resume syncing. Your mail, drafts and import progress stay in place."
        case .review:
            return "Use the Google account you used to create these credentials."
        }
    }

    var body: some View {
        SetupPane(title: title, subtitle: subtitle, backLabel: backLabel, back: goBack) {
            switch page {
            case .reconnect: reconnect
            case .agent, .manual: guide
            case .download: download
            case .review: review
            }
        } actions: {
            switch page {
            case .reconnect:
                if busy {
                    ProgressView().controlSize(.small)
                    Text("Checking Keychain…").foregroundStyle(.secondary)
                } else {
                    Button("Choose JSON file…", action: choose).buttonStyle(SetupLink())
                    Button("Use Keychain credentials") {
                        setup.reuseClient(from: m) { reviewClient(filename: nil) }
                    }.buttonStyle(SetupPrimary()).keyboardShortcut(.defaultAction).disabled(owner == nil)
                }
            case .agent:
                Button("I have a JSON file", action: choose).buttonStyle(SetupLink())
                copyButton
            case .manual, .download:
                Button("Choose JSON file…", systemImage: "folder", action: choose)
                    .buttonStyle(SetupPrimary()).keyboardShortcut(.defaultAction)
            case .review:
                if busy {
                    ProgressView().controlSize(.small)
                    Text("Continue in your browser…").foregroundStyle(.secondary)
                } else {
                    Button {
                        setup.connect(to: m, onConnected: connected)
                    } label: {
                        GoogleSignInLabel()
                    }.buttonStyle(.plain).keyboardShortcut(.defaultAction).disabled(!setup.canConnect)
                }
            }
        }
        .dropDestination(
            for: URL.self,
            action: { urls, _ in
                guard !busy, urls.count == 1, let url = urls.first, url.isFileURL else { return false }
                return load(url)
            }, isTargeted: { targeted = $0 }
        )
        .sheet(item: $panel) { selected in
            switch selected {
            case .preview: instructions
            case .help: help
            }
        }
        .alert(
            page == .review ? "Couldn’t connect Gmail" : "Check your OAuth credentials",
            isPresented: Binding(
                get: { setup.issue != nil }, set: { if !$0 { setup.clearIssue() } }
            )
        ) {
            if let url = (setup.issue as? SyncFailure)?.gmailSetupURL {
                Button("Open Gmail API in Google Cloud") { NSWorkspace.shared.open(url) }
            }
            Button("Choose JSON file…") {
                // Let macOS dismiss the alert before presenting the file picker.
                Task { @MainActor in choose() }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(setup.issue?.localizedDescription ?? "")
        }
        .onDisappear { setup.cancel() }
    }

    private var backLabel: String {
        if page == .reconnect { return "Cancel" }
        if setup.reconnecting != nil && (page == .agent || page == .manual) { return "Back" }
        if busy { return "Cancel sign-in" }
        return advanced != nil && (page == .agent || page == .manual) ? "Cancel" : "Back"
    }

    private func goBack() {
        if busy && page != .reconnect {
            setup.cancelSignIn()
            return
        }
        switch page {
        case .review:
            setup.cancel()
            page = previous
        case .download: page = .agent
        case .agent, .manual:
            if setup.reconnecting != nil { page = .reconnect } else { back() }
        case .reconnect:
            setup.cancel()
            back()
        }
    }

    @discardableResult private func load(_ url: URL) -> Bool {
        guard setup.importClient({ try DesktopClient.readFile(url) }) else { return false }
        reviewClient(filename: url.lastPathComponent)
        return true
    }

    private func reviewClient(filename: String?) {
        self.filename = filename
        if page != .review { previous = page }
        page = .review
    }

    private func choose() {
        if let url = DesktopClient.chooseFile() { load(url) }
    }

    private func copyInstructions() {
        let board = NSPasteboard.general
        board.clearContents()
        copied = board.setString(GmailGuide.instructions, forType: .string)
        copyFailed = !copied
        panel = copied ? nil : .preview
        if copied { page = .download }
    }

    private var copyButton: some View {
        Button("Copy instructions", systemImage: "doc.on.doc", action: copyInstructions)
            .buttonStyle(SetupPrimary()).keyboardShortcut(.defaultAction)
    }

    private func line(_ symbol: String, _ label: String, _ text: Text) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).setupIcon()
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.system(size: 15.5, weight: .semibold))
                text.font(.system(size: 14)).lineSpacing(2).foregroundStyle(.secondary).tint(.rocket)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var reconnect: some View {
        HStack(spacing: 13) {
            Mark(source: .gmail, size: 26).frame(width: 36)
            SetupLabel(owner ?? "Account disconnected", "Use the same Google account when you sign in.")
        }.padding(14).setupCard()
        line(
            "key", "Reuse your OAuth credentials",
            Text(
                "Rocket can look up this mailbox’s Google Cloud client in Keychain. You’ll review it before signing in."
            ))
        line(
            "arrow.down.doc", "Use a different Google Cloud client",
            Text(
                "If you replaced the client or used a temporary token, choose a Desktop app JSON file or create new credentials."
            ))
        HStack {
            Button("Get new OAuth credentials") { page = .agent }
            Spacer()
            if let advanced { Button("Advanced…", action: advanced) }
        }.buttonStyle(SetupLink()).disabled(busy)
    }

    @ViewBuilder private var guide: some View {
        Picker("Google Cloud setup", selection: $page) {
            Label("Use a browser agent", systemImage: "macwindow").tag(Page.agent)
            Label("Set up manually", systemImage: "cursorarrow").tag(Page.manual)
        }.labelsHidden().pickerStyle(.segmented).controlSize(.large)
        if page == .manual {
            line(
                "macwindow", "Open Google Cloud",
                Text(
                    "Open [Personal mode](\(GmailGuide.personal)) with the account you want to connect. Choose a new project for Rocket and select **Desktop app**."
                ))
            line(
                "arrow.down.doc", "Download your OAuth credentials",
                Text(
                    "Review Google’s terms, then continue. Click **Download JSON** before you close the window. Keep this file private."
                ))
            line(
                "slider.horizontal.3", "Enable two APIs",
                Text(
                    "In the same project, enable the [Gmail API](\(GmailGuide.gmail)) for email and the [People API](\(GmailGuide.people)) for profile photos and contacts."
                ))
        } else {
            line(
                "doc.on.doc", "Paste the instructions into your agent",
                Text("Use Codex or another agent that can control your browser. It will prepare Google’s form for you.")
            )
            line(
                "person.crop.circle.badge.checkmark", "Confirm your account",
                Text(
                    "Choose the account you’ll use in Rocket. Review Google’s terms and confirm the **Desktop app** settings."
                ))
            line(
                "arrow.down.doc", "Download your OAuth credentials",
                Text(
                    "Click **Download JSON** in Google Cloud. Import the file directly into Rocket. Never paste it into chat."
                ))
        }
        HStack {
            Button {
                panel = page == .manual ? .help : .preview
            } label: {
                Label(
                    page == .manual ? "Why does each account need its own credentials?" : "Preview instructions",
                    systemImage: "chevron.right")
            }.buttonStyle(.plain).foregroundStyle(.secondary)
            Spacer()
        }.font(.callout).padding(.leading, 50)
        if setup.reconnecting == nil, setup.desktop != nil || advanced != nil {
            HStack {
                if let desktop = setup.desktop {
                    Button("Use saved OAuth credentials") {
                        if setup.importClient({ desktop }) { reviewClient(filename: nil) }
                    }
                }
                Spacer()
                if let advanced { Button("Advanced…", action: advanced) }
            }.buttonStyle(SetupLink()).font(.callout)
        }
    }

    @ViewBuilder private var download: some View {
        HStack {
            Label(
                copied ? "Instructions copied" : "Agent instructions", systemImage: copied ? "checkmark.circle" : "doc"
            )
            .foregroundStyle(copied ? Color.setupSuccess : Color.secondary)
            Spacer()
            Button("Preview") { panel = .preview }
            Button("Copy again", systemImage: "doc.on.doc", action: copyInstructions)
        }.buttonStyle(SetupLink()).padding(13).background(.quaternary, in: .rect(cornerRadius: 12))
        line(
            "arrow.down.to.line", "Download the JSON file",
            Text(
                "Click **Download JSON** before closing Google’s confirmation window. Keep the file and its contents out of chat."
            ))
        line(
            "checkmark.circle", "Let your agent finish",
            Text(
                "Tell your agent the window is closed. Once it confirms the Gmail and People APIs are on, select the file here."
            ))
        Button(action: choose) {
            HStack(spacing: 14) {
                Image(systemName: "doc.badge.gearshape").font(.title).foregroundStyle(Color.rocket)
                SetupLabel(
                    "Drop your Google Cloud JSON file here", "Look for a name like client_secret_…json in Downloads.")
            }
            .padding(22).contentShape(Rectangle())
            .background(Color.rocket.opacity(targeted ? 0.09 : 0.015), in: .rect(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .stroke(
                        targeted ? Color.rocket : Color.secondary.opacity(0.45),
                        style: StrokeStyle(lineWidth: 1.4, dash: [5, 3]))
            }
        }.buttonStyle(.plain)
        Button("Set up manually") { page = .manual }.buttonStyle(SetupLink())
    }

    @ViewBuilder private var review: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.setupSuccess).font(.title2)
            VStack(alignment: .leading, spacing: 3) {
                Text(filename == nil ? "Saved OAuth credentials" : "OAuth credentials imported").font(.headline)
                if let project = setup.projectID {
                    Text(verbatim: "Google Cloud · " + project).foregroundStyle(.secondary)
                }
                if let filename {
                    Text(verbatim: filename).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(filename)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Button("Change file…", action: choose).buttonStyle(SetupLink()).disabled(busy)
        }.padding(13).background(.green.opacity(0.08), in: .rect(cornerRadius: 13))
        VStack(spacing: 0) {
            HStack(spacing: 13) {
                Mark(source: .gmail, size: 26).frame(width: 36)
                SetupLabel(
                    "Gmail",
                    "Read, archive and send email. Sync read status, pins, snoozes and Priority choices with Gmail labels."
                )
            }.padding(14)
            Divider()
            HStack(spacing: 13) {
                Image(systemName: "person.2").setupIcon(.orange)
                SetupLabel(
                    "Google Contacts",
                    "Read names, email addresses and photos from Contacts and Other contacts. You can decline either permission."
                )
                Text("Optional").foregroundStyle(.secondary).font(.callout)
            }.padding(14)
            Divider()
            HStack(spacing: 13) {
                Image(systemName: "laptopcomputer").setupIcon(.blue)
                SetupLabel(
                    "Stored on this Mac", "Rocket stores mail and drafts locally. Sign-in details go in Keychain.")
            }.padding(14)
        }.setupCard()
        if busy {
            SetupHint(
                "person.crop.circle",
                "If Google says the account doesn’t match, cancel sign-in and try the account that created the OAuth client. Work or school accounts may need administrator approval."
            )
        } else if owner == nil {
            SetupHint(
                "clock",
                "Your latest 20 conversations and starred Inbox mail come first. The last 30 days of Inbox and Sent sync in the background."
            )
        }
        if !m.db.mailboxes.isEmpty, m.db.preferences.triageSources?.contains(.gmail) == true,
            let recipient = m.db.preferences.triage.cloudRecipient
        {
            SetupHint(
                "cloud", "\(recipient) will receive excerpts of new incoming mail from this account for triage.",
                warning: true)
        }
    }

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Instructions for your agent").font(.title2.bold())
            Text("Only these instructions go on the clipboard. Keep your JSON file and sign-in details private.")
                .foregroundStyle(.secondary)
            ScrollView {
                Text(verbatim: GmailGuide.instructions).textSelection(.enabled).font(.body).lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }.frame(height: 300).background(.quaternary, in: .rect(cornerRadius: 12))
            if copyFailed {
                Text("Select and copy the instructions above, then paste them into your agent.")
            }
            HStack {
                Spacer()
                Button("Back") { panel = nil }.keyboardShortcut(.cancelAction)
                if copyFailed {
                    Button("Continue") {
                        panel = nil
                        page = .download
                    }.keyboardShortcut(.defaultAction)
                } else {
                    copyButton
                }
            }
        }.padding(24).frame(width: 560).tint(.setupControl)
    }

    private var help: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("One OAuth client per account").font(.title2.bold())
            Text(
                "Google’s Personal mode only works with the account that created the OAuth client. To connect another inbox, create a new Personal project using that account."
            )
            Text(
                "Work or school accounts may require administrator approval to create a project or access Gmail. Keep the JSON file and your password private."
            ).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Done") { panel = nil }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 440)
    }
}

private struct GoogleSignInLabel: View {
    @Environment(\.colorScheme) private var scheme
    private static let light = NSImage(
        contentsOf: SkillLibrary.resources.appendingPathComponent("Marks/GoogleSignInLight@2x.png"))
    private static let dark = NSImage(
        contentsOf: SkillLibrary.resources.appendingPathComponent("Marks/GoogleSignInDark@2x.png"))

    var body: some View {
        if let image = scheme == .dark ? Self.dark : Self.light {
            Image(nsImage: image).renderingMode(.original).resizable().scaledToFit()
                .frame(width: 188, height: 44).accessibilityLabel("Sign in with Google")
        } else {
            Text("Sign in with Google")
        }
    }
}
