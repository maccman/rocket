import RocketCore
import SwiftUI

struct GmailSetup: View {
    let m: Model
    let setup: AccountSetup
    @State private var adding = false

    var body: some View {
        if m.db.mailboxes.isEmpty || adding {
            GmailCredentials(m: m, setup: setup) {
                if adding { adding = false } else { m.showSetup(.welcome) }
            } connected: {
                adding = false
            }
        } else {
            SetupPane(
                title: m.db.mailboxes.count == 1 ? "Gmail is connected" : "Your accounts are connected",
                subtitle: m.activeImport == nil
                    ? "You can manage these accounts in Settings → Connections."
                    : "Keep setting up Rocket while the rest of your mail syncs.",
                back: { m.showSetup(.welcome) }
            ) {
                MailboxProgress(m: m) { adding = true }
                SetupHint("info.circle", "You can load earlier mail from Search at any time.")
            } actions: {
                Button {
                    m.showSetup(.priority)
                } label: {
                    HStack {
                        Text("Continue")
                        Image(systemName: "arrow.right")
                    }
                }.buttonStyle(SetupPrimary()).keyboardShortcut(.defaultAction)
            }
        }
    }
}

struct MailboxProgress: View {
    let m: Model
    var add: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            ForEach(m.db.mailboxes) { box in
                if box.id != m.db.mailboxes.first?.id { Divider() }
                mailbox(box)
            }
            if let add {
                Divider()
                Button("Add another Gmail account", systemImage: "plus", action: add)
                    .buttonStyle(SetupLink()).frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }
        }.setupCard()
    }

    private func mailbox(_ box: Mailbox) -> some View {
        let book = m.photos.google[box.email]
        let contacts = book?.hasContactsAccess == true || book?.hasOtherContactsAccess == true
        let paused = m.paused(box.id)
        let syncing = m.syncing.contains(box.id)
        let manual = m.db.preferences.refreshMinutes == 0 && box.importing && !syncing
        let issue = m.issues[box.id] ?? (m.keychainRequired.contains(box.id) ? "Allow Keychain access to sync." : nil)
        return VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 13) {
                Mark(source: .gmail, size: 26)
                SetupLabel(box.email, contacts ? "Mail and Google Contacts" : "Mail only")
                if paused {
                    Text("Paused").foregroundStyle(.secondary)
                } else if issue != nil {
                    Label("Needs attention", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } else {
                    Label("Connected", systemImage: "checkmark.circle").foregroundStyle(Color.setupSuccess)
                }
            }
            if let problem = book?.issue {
                SetupHint("person.crop.circle.badge.exclamationmark", problem, warning: true)
            }
            if let issue, !paused {
                SetupHint("exclamationmark.triangle", issue, warning: true)
            }
            if box.importing, !paused, issue == nil {
                if let n = box.processed, box.remaining > 0 {
                    ProgressView(value: Double(n), total: Double(n + box.remaining))
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            }
            HStack {
                Text(status(box)).font(.callout).foregroundStyle(.secondary)
                Spacer()
                if !paused && (issue != nil || manual) {
                    Button(
                        manual && issue == nil
                            ? "Continue import" : m.keychainRequired.contains(box.id) ? "Allow access…" : "Retry sync"
                    ) {
                        m.refresh(manual: true, only: box.id)
                    }
                    .disabled(syncing || (m.retries[box.id]?.blockedUntil ?? .distantPast) > m.clock)
                }
                Button(paused ? "Resume sync" : "Pause sync") { m.toggleSync(box.id) }
                    .disabled(syncing)
            }.buttonStyle(SetupLink())
        }.padding(16)
    }

    private func status(_ box: Mailbox) -> String {
        if m.paused(box.id) { return "Resume to keep downloading mail." }
        if m.issues[box.id] != nil {
            return m.lastSync(box.id) == nil ? "First sync incomplete" : "Some mail may be missing."
        }
        if box.importing { return box.importDescription }
        if m.syncing.contains(box.id) || m.restoringGmail { return "Checking Gmail…" }
        return m.lastSync(box.id).map { "Last synced \($0.formatted(.relative(presentation: .named)))" }
            ?? "Waiting for first sync"
    }
}
