import RocketCore
import SwiftUI

/// Imports and AI review can run at the same time, with different destinations and controls.
struct MailActivity: View {
    let m: Model
    var compact = false

    var body: some View {
        if let mailbox = m.activeImport {
            let manual = m.db.preferences.refreshMinutes == 0 && !m.syncing.contains(mailbox.id)
            Button {
                if manual { m.refresh(manual: true, only: mailbox.id) } else { m.showSettings(.connections) }
            } label: {
                status(manual ? "Continue Import" : mailbox.importTitle, remaining: mailbox.remaining) {
                    if manual {
                        Image(systemName: "play.fill")
                    } else if let processed = mailbox.processed, mailbox.remaining > 0 {
                        ProgressView(value: Double(processed), total: Double(processed + mailbox.remaining))
                    } else {
                        ProgressView()
                    }
                }
            }
            .buttonStyle(Hover())
            .accessibilityLabel(manual ? "Continue Gmail import" : "Gmail import progress")
            .accessibilityValue(mailbox.importDescription)
            .help(
                mailbox.email + " · " + (manual ? "Continue Import · Automatic sync is off" : mailbox.importDescription)
            )
        }
        if let pass = m.decisions.existingMail, pass.running {
            Button {
                m.showSettings(.triage)
            } label: {
                status("AI triage", remaining: pass.remaining) {
                    ProgressView(value: Double(pass.total - pass.remaining), total: Double(pass.total))
                }
            }
            .buttonStyle(Hover())
            .accessibilityLabel("AI triage, \(pass.remaining) left")
            .help("AI triage · \(pass.remaining) left. View progress or stop triage.")
        }
    }

    private func status(_ title: String, remaining: Int, @ViewBuilder icon: () -> some View) -> some View {
        HStack(spacing: 6) {
            icon().progressViewStyle(.circular).controlSize(.mini)
            if !compact {
                Text(title)
                Spacer(minLength: 0)
                if remaining > 0 { Text("\(remaining) left").monospacedDigit().fixedSize() }
            }
        }
        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        .padding(.horizontal, compact ? 0 : 10)
        .frame(width: compact ? 36 : nil, height: compact ? 32 : 24)
        .contentShape(Rectangle())
    }
}

struct MailHistoryBar: View {
    let m: Model
    let mailbox: Mailbox
    @Binding var selection: String?
    @State private var review: DateInterval?

    var body: some View {
        HStack(spacing: 8) {
            if m.db.mailboxes.count > 1 && m.route.filters.mailAccount == nil {
                Picker("Load history for", selection: Binding(get: { mailbox.email }, set: { selection = $0 })) {
                    ForEach(m.db.mailboxes) { box in Text(verbatim: box.email).tag(box.email) }
                }.labelsHidden().frame(maxWidth: 205).help("Choose the mailbox for earlier mail")
            } else {
                Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
            }
            if m.paused(mailbox.id) || m.issues[mailbox.id] != nil {
                Text(m.syncStatus(mailbox.id)).lineLimit(1)
                Spacer()
                Button("Connections") { m.showSettings(.connections) }
            } else if mailbox.importing {
                Text(mailbox.importDescription).monospacedDigit()
                Spacer()
                if m.db.preferences.refreshMinutes == 0 {
                    Button("Continue Import") { m.refresh(manual: true, only: mailbox.id) }
                        .disabled(m.syncing.contains(mailbox.id))
                } else {
                    ProgressView().controlSize(.small)
                }
            } else {
                Text("Before \(mailbox.earliest.formatted(date: .abbreviated, time: .omitted))")
                Spacer()
                Button("Load Earlier Mail…") { review = mailbox.earlierWindow }
                    .disabled(!m.writable || m.syncing.contains(mailbox.id))
            }
        }
        .font(.callout).foregroundStyle(.secondary)
        .padding(.horizontal, 20).frame(height: 40).background(.bar)
        .alert(
            "Load the previous 30 days?",
            isPresented: Binding(
                get: { review != nil }, set: { if !$0 { review = nil } }),
            presenting: review
        ) { window in
            Button("Load Earlier Mail") { m.loadEarlierMail(window, for: mailbox.id) }
            Button("Cancel", role: .cancel) {}
        } message: { window in
            Text(
                "Rocket will search Inbox and Sent for \(mailbox.email) from \(window.start.formatted(date: .abbreviated, time: .omitted)) to \(window.end.formatted(date: .abbreviated, time: .omitted)). Older conversations stay in local search. This import doesn’t send your search terms to Gmail."
            )
        }
    }
}
