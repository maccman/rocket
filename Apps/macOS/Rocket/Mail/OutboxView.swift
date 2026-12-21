import RocketCore
import SwiftUI

/// Local files are not downloadable Gmail parts yet. Blind copies stay on the draft.
struct OutgoingDetails: View {
    let outgoing: OutgoingMessage

    init?(_ outgoing: OutgoingMessage) {
        guard !outgoing.message.files.isEmpty || !outgoing.message.bcc.isEmpty else { return nil }
        self.outgoing = outgoing
    }

    var body: some View {
        HStack(spacing: 8) {
            if !outgoing.message.files.isEmpty {
                let names = outgoing.message.files.map(\.name).joined(separator: ", ")
                Label(names, systemImage: "paperclip").lineLimit(1).truncationMode(.middle).help(names)
            }
            if !outgoing.message.bcc.isEmpty {
                Text("Bcc " + outgoing.message.bcc.joined(separator: ", ")).lineLimit(1).help(outgoing.recipients)
            }
        }
        .font(.callout).foregroundStyle(.secondary)
    }
}

struct OutboxView: View {
    let m: Model
    @State private var removing: MailDraft?
    @State private var retrying: MailDraft?

    private func detail(for draft: MailDraft) -> String {
        guard draft.attempted != nil else { return draft.to }
        if draft.accepted != nil { return "Gmail accepted · sync pending" }
        return draft.missingFromSentAt == nil ? "Delivery unconfirmed" : "No match yet · delivery still possible"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(m.visibleDrafts) { draft in
                    HStack {
                        Image(systemName: draft.attempted == nil ? "doc" : "paperplane")
                        VStack(alignment: .leading) {
                            Text(draft.conversationSubject.fallback("New message")).lineLimit(1)
                            if !draft.files.isEmpty {
                                Label(draft.files.map(\.name).joined(separator: ", "), systemImage: "paperclip")
                                    .lineLimit(1).truncationMode(.middle).font(.caption)
                            }
                            if m.db.mailboxes.count > 1 && !draft.from.isEmpty {
                                Text(draft.from).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Text(detail(for: draft))
                                .foregroundStyle(Color.dim).lineLimit(1).font(.caption)
                        }
                        Spacer()
                        if m.posting == draft.id {
                            Text(m.pendingSend == nil ? "Sending…" : "Queued").foregroundStyle(.secondary)
                        } else if draft.attempted == nil {
                            Button("Continue") { m.composing = draft }
                        } else {
                            if draft.missingFromSentAt != nil && draft.accepted == nil {
                                Button("Review Again…") { retrying = draft }.disabled(m.delivery != nil)
                            }
                            Button("Check Sent") { m.checkSent(draft) }.disabled(m.delivery != nil)
                        }
                        Button("Discard…") { removing = draft }.disabled(m.delivery?.draftID == draft.id)
                    }.padding(.vertical, 8)
                    Divider()
                }
            }
        }.frame(height: min(CGFloat(m.visibleDrafts.count) * 76, 182)).padding(.horizontal, 24)
            .alert(
                "Could this send a duplicate?",
                isPresented: Binding(get: { retrying != nil }, set: { if !$0 { retrying = nil } }), presenting: retrying
            ) { draft in
                Button("Return to Review") { m.reviewAgain(draft) }
                Button("Cancel", role: .cancel) {}
            } message: { draft in
                Text(
                    "Gmail may have delivered “\(draft.subject)” even though it hasn’t appeared in Sent yet. Check Gmail before sending again. Returning to review unlocks the draft without sending it."
                )
            }
            .alert(
                "Discard local draft?",
                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing
            ) { draft in
                Button("Discard", role: .destructive) {
                    m.discardDraft(draft)
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text(
                    "This removes the local copy and its attachments. Mail already submitted to Gmail cannot be recalled."
                )
            }
    }
}
