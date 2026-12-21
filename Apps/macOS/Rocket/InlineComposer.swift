import RocketCore
import SwiftUI

struct InlineComposer: View {
    @Bindable var m: Model
    let c: Conversation
    @Binding var target: Audience?
    let scrollToEnd: () -> Void
    @State private var selection = ComposerSelection()
    @State private var editor = DraftEditor<Audience>()
    @State private var imports = AttachmentImport()
    @FocusState private var writing: Audience?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var item: Item { c.item }

    var body: some View {
        Group {
            if let mode = selection.current(in: c) {
                composer(InlineReply(model: m, conversation: c, mode: mode))
            } else if !item.sample {
                Button("Open Full Email Editor…", systemImage: "envelope") { m.compose(reply: item) }
                    .buttonStyle(.glass).composerMargins()
            }
        }
        .onAppear {
            if let mode = selection.current(in: c), item.hasDraft(for: mode) {
                selection.select(mode)
            }
        }
        .onChange(of: target) { _, requested in
            guard let requested else { return }
            target = nil
            switchTo(requested)
        }
        .onChange(of: m.focusCompose, initial: true) { _, request in
            guard let request, request.thread == item.id, let mode = request.audience else { return }
            m.focusCompose = nil
            scrollToEnd()
            if request.reviewRecipients { reviewRecipients(mode) } else { switchTo(mode) }
        }
        .task(id: writing) {
            guard let writing, writing == c.suggestion?.audience else { return }
            // Allow the multi-line suggestion to lay out before revealing the last team note.
            await Task.yield()
            if !Task.isCancelled { scrollToEnd() }
        }
        .onChange(of: writing) { _, focused in
            if let focused, focused == selection.current(in: c) { selection.select(focused) }
        }
        .onChange(of: c.posts.map(\.id)) { previous, current in
            guard current != previous, item.hasConversationDraft, c.posts.last?.mine != true else { return }
            editor.issue = "The conversation changed. Check the latest messages before sending."
        }
    }

    private func reviewRecipients(_ mode: Audience) {
        guard m.recipientReview?.unfinished != true else { return }
        writing = nil
        selection.select(mode)
        let reply = InlineReply(model: m, conversation: c, mode: mode)
        m.recipientReview = reply.recipients == nil || reply.pending || reply.outgoing != nil ? nil : .init(id: mode)
    }

    private func switchTo(_ next: Audience) {
        guard m.recipientReview?.unfinished != true else { return }
        m.recipientReview = nil
        let reply = InlineReply(model: m, conversation: c, mode: next)
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.18)) { selection.select(next) }
        editor.focus(next, text: reply.initialText, in: &writing)
    }

    private func composer(_ reply: InlineReply) -> some View {
        let mode = reply.mode
        let value = reply.text(selection: $selection)
        let team = mode == .team
        let outgoing = reply.outgoing
        let recipients = reply.recipients
        let pending = reply.pending
        func add(_ files: [AttachmentSource]) {
            guard !files.isEmpty else { return }
            selection.select(mode)
            writing = mode
            imports.add(files, store: m.attachments, files: { reply.files }, commit: reply.updateFiles)
        }
        return VStack(alignment: .leading, spacing: 8) {
            if let owner = c.replyOwner {
                Label("\(owner) will reply to the customer", systemImage: "person.crop.circle.badge.checkmark")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ComposerHeader(
                draft: reply, replyAudience: selection.reply(in: c), writing: writing == mode,
                review: { reviewRecipients(mode) }, focusBody: { writing = mode },
                select: switchTo,
                cleanup: pending || recipients == nil
                    ? nil
                    : CleanupButton(
                        cleanup: editor.cleanup, preferences: m.db.preferences, text: value,
                        selection: $editor.selection.value)
            ) {
                value.wrappedValue = Conversation.ownershipNote
                writing = .team
            }
            editor.cleanup.issue
            if let proposal = reply.proposal {
                HStack {
                    Label("Suggested reply · \(proposal.author)", systemImage: "sparkles")
                    Spacer()
                    Button("Dismiss suggestion", systemImage: "xmark") {
                        m.change(item, \.replyProposal, to: nil, notice: "Suggestion dismissed")
                    }.labelStyle(.iconOnly).buttonStyle(.plain)
                }.font(.callout.weight(.medium)).foregroundStyle(.tint)
            } else if team, let suggestion = c.suggestion, m.db.replyDraft(for: item) == nil {
                Button("Review suggested reply", systemImage: "sparkles") { switchTo(suggestion.audience) }
                    .buttonStyle(.link)
            }
            if let issue = editor.issue { Text(issue).font(.callout).foregroundStyle(Color.discussionInk) }
            if pending {
                HStack {
                    Text("Delivery pending").foregroundStyle(Color.dim)
                    Spacer()
                    Button("View delivery") { m.navigate(Route(page: .drafts)) }
                }
            } else if let recipients {
                if reply.changed && outgoing == nil && m.recipientReview == nil {
                    Button("Recipients changed. Check recipients…") { reviewRecipients(mode) }
                        .buttonStyle(.link).font(.callout)
                } else if writing == mode && outgoing == nil {
                    MentionPicker(
                        m: m, account: c.account, recipients: recipients.to + recipients.cc + recipients.bcc,
                        conversation: c, teamOnly: team, text: value.wrappedValue, selection: editor.selection.value
                    ) { completion in
                        editor.complete(completion, in: mode, focus: &writing) {
                            let target = try reply.apply(completion)
                            selection.select(target)
                            return target
                        }
                    }
                }
                DraftAttachments(store: m.attachments, account: c.account, files: reply.files, loading: imports) { id in
                    do { try reply.updateFiles(reply.files.filter { $0.id != id }) } catch {
                        editor.issue = error.localizedDescription
                    }
                }
                HStack(alignment: .bottom, spacing: 8) {
                    AttachButton { add(AttachmentSource.choose()) }
                    MessageEditor(
                        placeholder: c.placeholder(for: mode, model: m), text: value, selection: $editor.selection
                    )
                    .draftEditor(
                        editor, focus: $writing, equals: mode, text: value.wrappedValue,
                        recipients: recipients.to + recipients.cc + recipients.bcc,
                        people: item.sample ? Samples.members : m.db.people
                    )
                    .id(mode.key)
                    .modifier(SendSource())
                    .lineSpacing(3)
                    .padding(.horizontal, 4).padding(.vertical, 6)
                    submitButton(reply, empty: value.wrappedValue.trimmed.isEmpty && reply.files.isEmpty)
                }
                .background {
                    InboxKeyMonitor { event in
                        guard m.quickLookup == nil, m.recipientReview == nil, writing == mode else { return false }
                        return event.pasteAttachments(add)
                    }
                }
            } else {
                HStack {
                    Text("Check the reply address and original message in Gmail.").foregroundStyle(.secondary)
                    if let link = item.link { Link("Open in Gmail", destination: link) }
                }.font(.callout)
            }
        }
        .padding(.horizontal, 13).padding(.vertical, 10)
        .onChange(of: mode) {
            if m.recipientReview?.id != mode { m.recipientReview = nil }
            imports.cancel()
            editor.cleanup.reset()
        }
        .onDisappear { imports.cancel() }
        .onChange(of: outgoing?.nextDraftID) { editor.cleanup.reset() }
        .onChange(of: recipients) { editor.cleanup.reset() }
        .frame(maxWidth: 750, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22).strokeBorder(
                (team ? Color(nsColor: .systemGreen) : Color.letterBlue).opacity(writing == mode ? 0.8 : 0.35),
                lineWidth: 1
            ).allowsHitTesting(false)
        }
        .background { ComposerTextDrops() }
        .modifier(
            AttachmentDrop(
                title: team ? "Attach to Team only" : "Attach to reply to " + c.replyName(for: mode, model: m)
            ) { sources in
                if pending || recipients == nil {
                    m.error = "Check the recipients and delivery before attaching files."
                } else {
                    add(sources)
                }
            }
        )
        .onChange(of: outgoing?.message.id) { m.recipientReview = nil }
        .composerMargins()
    }

    private func submitButton(_ reply: InlineReply, empty: Bool) -> some View {
        let mode = reply.mode
        let team = mode == .team
        let choose = reply.needsReview
        let label = choose ? "Recipients" : item.sample ? "Simulate send" : "Send"
        let busy = choose ? m.posting != nil : m.delivery != nil
        let disabled =
            empty || editor.cleanup.running || busy || imports.blocksSend
            || m.recipientReview?.unfinished == true || (!team && reply.recipients?.to.isEmpty == true)
        func submit(archive: Bool) {
            guard !imports.blocksSend, m.recipientReview?.unfinished != true else { return }
            do {
                switch try reply.submit(selection: selection, archive: archive) {
                case .inactive: return
                case .review: reviewRecipients(mode)
                case .queued:
                    m.recipientReview = nil
                    selection.select(mode)
                    editor.sent(archive: archive, next: mode, focus: &writing)
                }
            } catch { editor.issue = error.localizedDescription }
        }
        let help =
            choose
            ? "Choose recipients" : item.sample ? "Save sample locally" : team ? "Send team message" : "Send email"
        return SendButton(active: writing == mode, help: help, action: submit) {
            if choose || item.sample {
                Text(label).font(.body.weight(.medium)).fixedSize()
                    .padding(.horizontal, 13).frame(height: 30)
                    .foregroundStyle(disabled ? Color.secondary : .white)
                    .background(disabled ? Color.secondary.opacity(0.12) : Color.accentColor, in: .capsule)
            } else {
                SendArrow(disabled: disabled)
            }
        }.buttonStyle(.plain)
            .accessibilityLabel(label)
            .disabled(disabled)
    }
}
