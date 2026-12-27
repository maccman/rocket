import RocketCore
import SwiftUI

extension Model {
    func needsPrivateSignIn(_ box: Mailbox) -> Bool {
        GoogleClients.bundled.needsReconnect(box, currentID: gmailClientIDs[box.id])
    }

    func accountStatus(_ box: Mailbox) -> String {
        let id = box.id
        if paused(id) { return "Sync paused" }
        if keychainRequired.contains(id) { return "Keychain access required" }
        if let issue = issues[id] { return issue }
        if box.importing { return box.importDescription }
        if syncing.contains(id) { return "Checking for mail…" }
        if let date = lastSync(id) { return "Synced " + date.formatted(.relative(presentation: .named)) }
        return "Waiting for first sync"
    }
}

struct AccountLabel: View {
    let m: Model
    let box: Mailbox

    var body: some View {
        let name = m.photos.google[box.email]?.profile?.name ?? box.email
        let warning = m.issues[box.id] != nil || m.keychainRequired.contains(box.id)
        HStack(spacing: 12) {
            ContactAvatar(name: name, email: box.email, size: 40)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: box.email).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 4) {
                    if m.paused(box.id) {
                        Image(systemName: "pause.circle.fill")
                    } else if warning {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    } else if m.syncing.contains(box.id) {
                        ProgressView().controlSize(.mini)
                    } else if m.lastSync(box.id) != nil {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                    Text(m.accountStatus(box)).lineLimit(2)
                }.font(.footnote).foregroundStyle(.secondary)
                if m.needsPrivateSignIn(box) {
                    Label("Reconnect for private sign-in", systemImage: "lock.fill")
                        .font(.footnote).foregroundStyle(.tint)
                }
            }
        }.padding(.vertical, 4).accessibilityElement(children: .combine)
    }
}

struct AccountSettings: View {
    @Bindable var m: Model
    let connection: Connection
    @Environment(\.dismiss) private var dismiss
    @State private var removing = false
    @State private var earlier = false

    private var busy: Bool { m.syncing.contains(connection) || m.delivery != nil || m.restoringGmail }
    private var blocked: Bool { (m.retries[connection]?.blockedUntil ?? .distantPast) > m.clock }

    var body: some View {
        Form {
            if let box = m.db.mailbox(for: connection) {
                let name = m.photos.google[box.email]?.profile?.name
                VStack(spacing: 8) {
                    ContactAvatar(name: name ?? box.email, email: box.email, size: 68)
                    if let name, name != box.email { Text(name).font(.title2.bold()) }
                    Text(verbatim: box.email).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }.frame(maxWidth: .infinity).listRowBackground(Color.clear)
                if m.needsPrivateSignIn(box) {
                    Section {
                        NavigationLink {
                            ConnectGmail(m: m, reconnecting: connection)
                        } label: {
                            Label("Reconnect for private sign-in", systemImage: "lock.fill")
                        }.disabled(busy)
                    } footer: {
                        Text(
                            "Sign in once to stop weekly renewals. Your messages, notes and drafts stay here."
                        )
                    }
                }
                sync(box)
                contacts(box)
                Section {
                    if !m.needsPrivateSignIn(box) {
                        NavigationLink("Reconnect") {
                            ConnectGmail(m: m, reconnecting: connection)
                        }
                    }
                    Button("Disconnect and remove data", role: .destructive) { removing = true }
                }.disabled(busy)
                    .alert("Disconnect \(box.email)?", isPresented: $removing) {
                        Button("Cancel", role: .cancel) {}
                        Button("Disconnect", role: .destructive) {
                            m.disconnect(connection)
                            if m.db.mailbox(for: connection) == nil { dismiss() }
                        }.disabled(busy)
                    } message: {
                        Text(
                            "This removes downloaded mail, notes, rules and unsent drafts for this account from this device. Mail in Gmail stays there."
                        )
                    }
            }
        }
        .navigationTitle("Gmail Account").navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func sync(_ box: Mailbox) -> some View {
        Section {
            Toggle(
                "Sync this account",
                isOn: Binding(
                    get: { !m.paused(connection) },
                    set: { if $0 == m.paused(connection) { m.toggleSync(connection) } }
                )
            ).disabled(busy)
            if !m.paused(connection) {
                LabeledContent("Last background check") {
                    if let last = connection.lastBackgroundCheck {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(last.time, format: .dateTime.month().day().hour().minute())
                            Text(last.locked ? "While locked" : "While unlocked").font(.caption)
                        }
                    } else if UIApplication.shared.backgroundRefreshStatus == .available {
                        Text("Waiting for iOS")
                    } else {
                        Text("Unavailable")
                    }
                }
            }
            Button {
                m.refresh(manual: true, only: connection)
            } label: {
                HStack {
                    Text(m.keychainRequired.contains(connection) ? "Allow Keychain access" : "Sync now")
                    if m.syncing.contains(connection) {
                        Spacer()
                        ProgressView()
                    }
                }
            }.disabled(m.paused(connection) || busy || blocked)
            if !box.importing {
                let window = box.earlierWindow
                Button("Load 30 earlier days") { earlier = true }
                    .disabled(m.paused(connection) || busy || blocked)
                    .confirmationDialog(
                        "Load mail from \(window.start.formatted(date: .abbreviated, time: .omitted))?",
                        isPresented: $earlier, titleVisibility: .visible
                    ) {
                        Button("Load Inbox and Sent") { m.loadEarlierMail(window, for: connection) }
                    }
            }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(m.accountStatus(box))
                if let retry = m.retries[connection]?.retryAt, retry > m.clock {
                    Text("Next retry \(retry.formatted(date: .omitted, time: .shortened)).")
                }
                if let issue = m.lockedMailIssues[connection] {
                    Text("Couldn’t update background access. " + issue).foregroundStyle(.orange)
                }
                if m.paused(connection) {
                    Text("Mail and drafts stay on this device. Resume sync to check for mail, including while locked.")
                } else {
                    if UIApplication.shared.backgroundRefreshStatus != .available {
                        Text(
                            "Background App Refresh is unavailable. Check Settings → General → Background App Refresh.")
                    }
                    Text(
                        "After the first unlock, Rocket keeps access to all granted Google permissions, including sending mail, until you restart. While locked, Rocket only downloads mail. Sorting and alerts wait for unlock."
                    )
                }
            }
        }
    }

    @ViewBuilder private func contacts(_ box: Mailbox) -> some View {
        let book = m.photos.google[box.email]
        Section {
            LabeledContent("Saved contacts", value: grant(book?.hasContactsAccess))
            LabeledContent("Other contacts", value: grant(book?.hasOtherContactsAccess))
            Button {
                m.refreshContacts(account: box.email, connection: connection)
            } label: {
                HStack {
                    Text("Refresh contacts")
                    if book?.loading == true {
                        Spacer()
                        ProgressView()
                    }
                }
            }.disabled(m.paused(connection) || busy || book?.loading == true)
        } header: {
            Text("Google Contacts")
        } footer: {
            if let issue = book?.issue { Text(issue) }
            Text("Reconnect to change access. Other contacts supply photos only.")
        }
    }

    private func grant(_ allowed: Bool?) -> String {
        guard let allowed else { return "Unknown" }
        return allowed ? "Allowed" : "Off"
    }
}
