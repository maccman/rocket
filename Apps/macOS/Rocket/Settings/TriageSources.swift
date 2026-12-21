import RocketCore
import SwiftUI

struct TriageSources: View {
    let setup: TriageSetup
    let ready: Bool

    private var m: Model { setup.model }
    private var engine: TriageEngine { setup.engine }
    private var enabled: Set<Source> { setup.enabled }

    var body: some View {
        let available: [Source] = m.db.mailboxes.isEmpty ? [.local] : [.gmail, .local]
        let gmailAvailable = !m.db.activeMailboxes.isEmpty
        return Section {
            ForEach(available) { source in
                Toggle(isOn: toggle(source)) {
                    HStack(spacing: 10) {
                        if source == .local {
                            Image(systemName: "bell").frame(width: 20)
                        } else {
                            Mark(source: source, size: 17).frame(width: 20)
                        }
                        Text(source == .local ? "Agent notifications" : source.rawValue)
                        if source == .gmail {
                            if m.db.preferences.needsGmailConsent {
                                Text("Paused. Turn on to include all syncing accounts.")
                                    .font(.callout).foregroundStyle(.secondary)
                            } else if m.db.mailboxes.count > 1 {
                                Text("All syncing accounts").font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .disabled(
                    setup.testing || setup.replacing
                        || (!enabled.contains(source) && (!ready || (source == .gmail && !gmailAvailable))))
                if source == .gmail && !gmailAvailable {
                    Button("Resume sync in Connections…") { m.settingsSection = .connections }
                }
                if source == .gmail, enabled.contains(.gmail), gmailAvailable {
                    ExistingMailTriage(m: m)
                        .disabled(
                            m.decisions.existingMail?.running != true
                                && (setup.testing || setup.replacing || !m.writable || !ready))
                }
            }
        } header: {
            Text("Messages to classify")
            if engine.runsOnMac {
                Text(
                    "\(engine.localModelName) reads subjects and excerpts on this Mac. Changing providers turns these sources off."
                )
            } else if let recipient = engine.cloudRecipient {
                Text(
                    "For selected sources, \(recipient) receives the source type, up to 320 bytes of the subject and up to 1,600 bytes of the latest incoming message. Changing providers turns these sources off."
                )
            }
        } footer: {
            VStack(alignment: .leading, spacing: 5) {
                if !m.db.mailboxes.isEmpty {
                    if engine.runsOnMac {
                        Text(
                            "For Gmail, \(engine.localModelName) reviews incoming mail on this Mac, including the last 30 days as they sync."
                        )
                    } else {
                        Text(
                            "Gmail includes new replies and mail from contacts. Rocket skips recognized passcodes and attachment contents. Sharing older mail requires confirmation."
                        )
                    }
                }
                Link(
                    "How Triage Works",
                    destination: URL(string: "https://github.com/maccman/rocket/blob/main/docs/TRIAGE.md")!)
            }
        }
    }

    private func toggle(_ source: Source) -> Binding<Bool> {
        Binding(
            get: { enabled.contains(source) },
            set: { setup.setEnabled($0, for: source) })
    }
}
