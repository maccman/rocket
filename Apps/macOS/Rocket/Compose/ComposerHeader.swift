import RocketCore
import SwiftUI

extension Conversation {
    @MainActor func replyName(for mode: Audience, model: Model) -> String {
        if mode == .team { return "Team" }
        guard let targets = displayedRecipients(for: mode)?.to, !targets.isEmpty else { return "recipients" }
        return targets.map { email in
            model.toName(for: email, account: account, thread: item)
                ?? members.first { $0.email == email }?.name
                ?? (item.sample ? item.posts.last { $0.mail?.from == email }?.author : nil) ?? email
        }.joined(separator: ", ")
    }

    @MainActor func placeholder(for mode: Audience, model: Model) -> String {
        if mode == .team { return "Message the team…" }
        return "Reply to \(replyName(for: mode, model: model))…"
    }
}

extension View {
    @ViewBuilder func replyFrom(_ account: String?) -> some View {
        if let account {
            let address = Text(verbatim: "From " + account)
                .font(.callout.weight(.medium)).foregroundStyle(.secondary)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    self
                    address
                }
                VStack(alignment: .leading, spacing: 2) {
                    self
                    address.fixedSize(horizontal: false, vertical: true)
                }
            }
        } else {
            self
        }
    }
}

struct ComposerHeader: View {
    let draft: InlineReply
    let replyAudience: Audience?
    let writing: Bool
    let review: () -> Void
    let focusBody: () -> Void
    let select: (Audience) -> Void
    let cleanup: CleanupButton?
    let claim: () -> Void

    private var c: Conversation { draft.conversation }
    private var mode: Audience { draft.mode }
    private var earlier: Bool {
        if case .customer = mode { return mode != c.latestReply }
        return false
    }
    private var replyLabel: String {
        if case .external = replyAudience { return "External" }
        return "Reply"
    }

    @ViewBuilder private var audiencePicker: some View {
        if let reply = replyAudience, !c.members.isEmpty {
            Picker("Audience", selection: Binding(get: { mode }, set: { select($0) })) {
                Text("\(replyLabel)\(draftMark(reply))").tag(reply)
                    .accessibilityLabel(replyLabel)
                Text("Team\(draftMark(.team))").tag(Audience.team)
                    .accessibilityLabel("Team")
            }.pickerStyle(.segmented).labelsHidden().fixedSize()
        } else if mode == .team {
            Label("Team only", systemImage: "lock.fill").font(.callout.weight(.medium))
        } else {
            Label(replyLabel, systemImage: "arrowshape.turn.up.left")
                .font(.callout.weight(.medium)).foregroundStyle(.secondary).fixedSize()
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let recipients = draft.recipients {
                ReplyRecipientEditor(
                    draft: draft, list: recipients, writing: writing,
                    review: review, focusBody: focusBody, select: select
                ) {
                    audiencePicker
                } trailing: {
                    if mode == .team, c.replyOwner == nil, !c.teamRecipients.isEmpty, !c.customers.isEmpty,
                        !c.item.hasDraft(for: .team)
                    {
                        Button("I’ll reply", action: claim).buttonStyle(.link).help(
                            "Draft a team message saying you’ll reply")
                    }
                    cleanup
                }.id(mode)
            } else {
                HStack {
                    audiencePicker
                    Text("Check recipients").foregroundStyle(.secondary)
                }
            }
            if let external = c.externalDraft, let latest = c.latestReply {
                let other = replyAudience == external ? latest : external
                Button(other == external ? "Continue external draft" : "Reply to latest" + draftMark(latest)) {
                    select(other)
                }.buttonStyle(.link).font(.callout).disabled(draft.model.recipientReview?.unfinished == true)
            }
            if earlier, case .customer(let id) = mode {
                HStack {
                    if let origin = c.item.posts.first(where: { $0.id == id }) {
                        Text("Earlier email · " + origin.readableText).lineLimit(1).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let latest = c.latestReply {
                        Button("Reply to latest") { select(latest) }.buttonStyle(.link).fixedSize()
                            .disabled(draft.model.recipientReview?.unfinished == true)
                    }
                }.font(.callout).padding(.horizontal, 4)
            }
        }
    }

    private func draftMark(_ option: Audience) -> String {
        mode != option && c.item.hasDraft(for: option) ? " •" : ""
    }
}
