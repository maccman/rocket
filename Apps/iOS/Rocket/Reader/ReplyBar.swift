import RocketCore
import SwiftUI

struct ReplyBar: View {
    @Bindable var m: Model
    let conversation: Conversation
    @Binding var selection: ComposerSelection
    let end: () -> Void
    @State private var imports = AttachmentImport()
    @State private var suggestion: Task<Void, Never>?
    @State private var issue: String?
    @FocusState private var focused: Audience?
    @State private var caret: TextSelection?
    @State private var expanded = false
    @State private var reviewOnClose: Audience?
    @State private var expandedCaret: TextSelection?
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.dynamicTypeSize) private var type

    private var item: Item { conversation.item }
    private var mode: Audience? { selection.current(in: conversation) }

    var body: some View {
        Group {
            if let mode {
                compose(InlineReply(model: m, conversation: conversation, mode: mode))
            } else if !item.sample {
                Button("Open email editor", systemImage: "square.and.pencil") { m.compose(reply: item) }
                    .buttonStyle(.glass).padding()
            }
        }
        .sheet(item: $m.recipientReview) { review in
            ReplyRecipients(reply: InlineReply(model: m, conversation: conversation, mode: review.id))
        }
        .sheet(
            isPresented: $expanded,
            onDismiss: {
                expandedCaret = nil
                if let audience = reviewOnClose {
                    reviewOnClose = nil
                    if mode == audience { review(audience) }
                }
            }
        ) {
            if let mode {
                fullEditor(InlineReply(model: m, conversation: conversation, mode: mode))
            }
        }
        .onAppear {
            if let mode, item.hasDraft(for: mode) { selection.select(mode) }
        }
        .onDisappear {
            suggestion?.cancel()
            imports.cancel()
        }
        .onChange(of: mode) {
            caret = nil
            expanded = false
        }
        .onChange(of: focused) { _, selected in
            if let selected, selected == mode {
                selection.select(selected)
                end()
            }
        }
        .onChange(of: m.focusCompose, initial: true) { _, request in
            guard let request, request.thread == item.id, let next = request.audience else { return }
            m.focusCompose = nil
            select(next)
            if request.reviewRecipients { review(next) } else { focused = next }
        }
        .onChange(of: conversation.posts.map(\.id)) { previous, current in
            if previous != current && item.hasConversationDraft && conversation.posts.last?.mine != true {
                issue = "New messages arrived. Review them before sending."
            }
        }
    }

    private func compose(_ reply: InlineReply) -> some View {
        let team = reply.mode == .team
        let value = reply.text(selection: $selection)
        let color = team ? Color.teamGreen : .accentColor
        return VStack(alignment: .leading, spacing: 5) {
            if let owner = conversation.replyOwner {
                Label("\(owner) will reply to the customer", systemImage: "person.crop.circle.badge.checkmark")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            header(reply)
            if reply.proposal != nil {
                HStack {
                    Label("Suggested reply", systemImage: "sparkles").font(.subheadline.weight(.medium))
                        .foregroundStyle(.tint)
                    Spacer()
                    Button {
                        m.change(item, \.replyProposal, to: nil, notice: "Suggestion dismissed")
                    } label: {
                        Image(systemName: "xmark").frame(width: 40, height: 36)
                    }
                    .accessibilityLabel("Dismiss suggestion").foregroundStyle(.secondary)
                }
            } else if let proposal = conversation.suggestion, team, focused == nil, m.db.replyDraft(for: item) == nil {
                Button("Review suggested reply", systemImage: "sparkles") { select(proposal.audience) }
                    .font(.subheadline.weight(.medium)).frame(minHeight: 36).disabled(imports.busy)
            }
            if let suggestion {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Drafting on this device…")
                    Spacer()
                    Button("Cancel") { suggestion.cancel() }
                }.font(.footnote)
            }
            if let issue {
                HStack {
                    Text(issue).font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    Button("Dismiss", systemImage: "xmark.circle") { self.issue = nil }.labelStyle(.iconOnly)
                }
            }
            if reply.pending {
                Button("Delivery pending · Check Drafts") { m.navigate(Route(page: .drafts)) }
            } else if reply.recipients != nil {
                if reply.changed {
                    Text("Recipients changed. Review the addresses before sending.")
                        .font(.footnote).foregroundStyle(.orange)
                }
                DraftFiles(
                    m: m, files: reply.files, queue: imports,
                    remove: { file in
                        do { try reply.updateFiles(reply.files.filter { $0.id != file.id }) } catch {
                            issue = error.localizedDescription
                        }
                    }, compact: true)
                if focused == reply.mode { mentions(reply, caret: $caret) }
                editor(reply, value: value)
            } else {
                Text("Rocket couldn’t verify these recipients. Check the original email before replying.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(Color.paper, in: .rect(cornerRadius: 25))
        .overlay { RoundedRectangle(cornerRadius: 25).stroke(color.opacity(0.33)) }
        .shadow(color: .black.opacity(0.06), radius: 10, y: 2)
        .padding(.horizontal, 12).padding(.bottom, 7)
        .background(Color.paper)
    }

    @ViewBuilder private func mentions(_ reply: InlineReply, caret: Binding<TextSelection?>) -> some View {
        if let list = reply.recipients, !reply.changed, reply.outgoing == nil {
            MentionStrip(
                m: m, account: conversation.account, text: reply.initialText,
                selection: caret.wrappedValue, visible: list.to + list.cc, hidden: list.bcc,
                thread: conversation, teamOnly: reply.mode == .team, senderOnly: list.senderOnly
            ) { completion in
                do {
                    guard reply.mode != .team || completion.person.team else { return }
                    let audience = try reply.apply(completion)
                    selection.select(audience)
                    caret.wrappedValue = TextSelection(insertionPoint: completion.caret)
                    issue = nil
                    if !list.fields.all.contains(completion.person.email) {
                        if expanded {
                            reviewOnClose = audience
                            expanded = false
                        } else {
                            review(audience)
                        }
                    }
                } catch { issue = error.localizedDescription }
            }.disabled(imports.busy)
        }
    }

    // Both sizes write to the same pinned draft. Only the inline composer can send it.
    private func fullEditor(_ reply: InlineReply) -> some View {
        let team = reply.mode == .team
        return NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                if let recipients = reply.recipients {
                    HStack {
                        if team { Image(systemName: "lock.fill") }
                        Text(recipientNames(recipients, team: team)).lineLimit(1)
                        if !recipients.bcc.isEmpty {
                            Label("Bcc \(recipients.bcc.count)", systemImage: "lock.fill")
                                .fontWeight(.medium).foregroundStyle(.indigo).fixedSize()
                        }
                    }.font(.subheadline).foregroundStyle(team ? Color.teamGreen : .accentColor)
                }
                Divider()
                if let issue { Text(issue).font(.footnote).foregroundStyle(.secondary) }
                TextEditor(text: reply.text(selection: $selection), selection: $expandedCaret)
                    .writingToolsBehavior(.complete)
                    .scrollDismissesKeyboard(.interactively)
                    .accessibilityLabel(team ? "Team message" : "Reply")
                    .accessibilityIdentifier("expanded-body")
                mentions(reply, caret: $expandedCaret)
            }
            .padding(.horizontal, 20).padding(.vertical, 10).frame(maxWidth: 740)
            .navigationTitle(team ? "Team only" : "Reply")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { expanded = false }.accessibilityIdentifier("close-expanded-draft")
                }
            }
        }
    }

    @ViewBuilder private func header(_ reply: InlineReply) -> some View {
        let team = reply.mode == .team
        let layout =
            type.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            if let external = selection.reply(in: conversation), !conversation.members.isEmpty {
                Picker("Audience", selection: Binding(get: { team }, set: { select($0 ? .team : external) })) {
                    Text("Reply").tag(false)
                    Text("Team").tag(true)
                }
                .pickerStyle(.segmented).frame(maxWidth: type.isAccessibilitySize ? .infinity : 138)
                .disabled(imports.busy)
            }
            Button {
                review(reply.mode)
            } label: {
                HStack(spacing: 5) {
                    if let recipients = reply.recipients {
                        if team {
                            Image(systemName: "lock.fill").font(.caption2)
                            Text("Team only").fontWeight(.semibold).layoutPriority(1)
                        }
                        if team && type.isAccessibilitySize {
                            Text("· \(recipients.to.count)")
                                .accessibilityLabel(recipientNames(recipients, team: true))
                        } else {
                            Text(recipientNames(recipients, team: team)).lineLimit(1).truncationMode(.tail)
                        }
                        if !recipients.bcc.isEmpty {
                            Spacer(minLength: 0)
                            Label("Bcc \(recipients.bcc.count)", systemImage: "lock.fill")
                                .font(.caption.weight(.semibold)).fixedSize()
                                .padding(5).foregroundStyle(.indigo)
                                .background(.indigo.opacity(0.1), in: .rect(cornerRadius: 8))
                        }
                    } else if team {
                        Text("Team only")
                    }
                    if !reply.pending && reply.outgoing == nil {
                        Image(systemName: "chevron.down").font(.caption2.bold()).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, minHeight: 38, alignment: .leading).contentShape(.rect)
            }
            .font(.subheadline)
            .foregroundStyle(team ? Color.teamGreen : .accentColor)
            .accessibilityIdentifier("reply-recipients")
            .accessibilityHint("Review recipients")
            .disabled(reply.recipients == nil || reply.pending || reply.outgoing != nil || imports.busy)
        }
    }

    private func recipientNames(_ list: ConversationRecipients, team: Bool) -> String {
        let people = conversation.members
        guard let first = list.to.first else { return "Choose recipients" }
        let name =
            people.first(where: { $0.email == first })?.name
            ?? m.toName(for: first, account: conversation.account, thread: item)
            ?? item.posts.last(where: { $0.mail?.from == first })?.author
            ?? first
        let more = list.to.count + list.cc.count - 1
        return (team ? "" : "To ") + name + (more > 0 ? " +\(more)" : "")
    }

    private func editor(_ reply: InlineReply, value: Binding<String>) -> some View {
        let team = reply.mode == .team
        let empty = value.wrappedValue.trimmed.isEmpty && reply.files.isEmpty
        let canSuggest =
            !team && reply.mode == conversation.latestReply && reply.proposal == nil
            && reply.outgoing == nil && empty && m.summaries.available() && conversation.replyContext != nil
        let separate = type.isAccessibilitySize || (height != .compact && value.wrappedValue.count > 60)
        let short = height == .compact || type.isAccessibilitySize
        let lines = height == .compact ? 2 : type.isAccessibilitySize ? (focused == nil ? 3 : 2) : 6
        let field = TextField(team ? "Team message" : "Reply", text: value, selection: $caret, axis: .vertical)
            .textFieldStyle(.plain)
            .lineLimit(1...lines)
            .focused($focused, equals: reply.mode)
            .writingToolsBehavior(.complete)
            .accessibilityIdentifier("reply-body")
            .id(reply.mode)
        return ReplyLayout(expanded: separate) {
            field
            HStack(spacing: 0) {
                AttachButton(
                    add: { sources in
                        selection.select(reply.mode)
                        imports.add(sources, store: m.attachments, files: { reply.files }, commit: reply.updateFiles)
                    }, actions: true, suggest: canSuggest ? { suggest() } : nil,
                    claim: team && !conversation.internalOnly && empty && reply.outgoing == nil
                        ? {
                            value.wrappedValue = Conversation.ownershipNote
                            focused = .team
                        } : nil
                )
                if (separate || height == .compact || value.wrappedValue.contains("\n")) && reply.outgoing == nil {
                    Button {
                        selection.select(reply.mode)
                        focused = nil
                        expanded = true
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 44, height: 44)
                    }.accessibilityLabel("Expand draft").disabled(imports.busy)
                }
            }.foregroundStyle(.secondary).padding(.leading, -9)
            HStack(spacing: 6) {
                if short && focused != nil {
                    Button {
                        focused = nil
                    } label: {
                        Image(systemName: "keyboard.chevron.compact.down").frame(width: 44, height: 44)
                    }.accessibilityLabel("Hide keyboard").foregroundStyle(.secondary)
                }
                if canSuggest && suggestion == nil {
                    Button {
                        suggest()
                    } label: {
                        Image(systemName: "sparkles").frame(width: 44, height: 44)
                    }.accessibilityLabel("Suggest Reply")
                }
                if reply.outgoing == nil {
                    Button {
                        submit(reply, archive: false)
                    } label: {
                        if reply.needsReview || (item.sample && !empty) {
                            Text(reply.needsReview ? "Recipients" : "Simulate send")
                                .font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                                .padding(.horizontal, 13).frame(minHeight: 36)
                                .foregroundStyle(.white).background(Color.accentColor, in: .capsule)
                                .frame(minHeight: 44)
                        } else {
                            Image(systemName: "arrow.up.circle.fill").font(.system(size: 34))
                                .symbolRenderingMode(.palette).foregroundStyle(.white, Color.accentColor)
                                .frame(width: 44, height: 44)
                        }
                    }
                    .accessibilityLabel(
                        reply.needsReview
                            ? "Review recipients"
                            : item.sample ? "Simulate send" : team ? "Send team message" : "Send reply"
                    )
                    .keyboardShortcut(.return, modifiers: .command)
                    .contextMenu { Button("Send and archive") { submit(reply, archive: true) } }
                    .disabled(!reply.needsReview && (empty || m.delivery != nil || imports.blocksSend))
                    .opacity(empty && !reply.needsReview ? 0.5 : 1)
                } else {
                    ProgressView().frame(width: 44, height: 44)
                }
            }
        }
    }

    private func submit(_ reply: InlineReply, archive: Bool) {
        guard !imports.blocksSend else { return }
        do {
            switch try reply.submit(selection: selection, archive: archive) {
            case .inactive: break
            case .review: review(reply.mode)
            case .queued:
                issue = nil
                focused = nil
                selection.select(reply.mode)
                end()
            }
        } catch { issue = error.localizedDescription }
    }

    private func review(_ mode: Audience) {
        focused = nil
        selection.select(mode)
        m.recipientReview = .init(id: mode)
    }

    private func select(_ next: Audience) {
        let editing = focused != nil
        selection.select(next)
        if editing { focused = next }
        issue = nil
        end()
    }

    private func suggest() {
        guard suggestion == nil, let input = DeviceReply(conversation, inbox: m.db) else { return }
        let source = conversation
        issue = nil
        suggestion = Task {
            defer { suggestion = nil }
            do {
                let result = try await input.generate()
                try Task.checkCancellation()
                guard let current = m.item, current.id == source.item.id,
                    let proposal = ReplyProposal(in: source, author: "Rocket", text: result),
                    proposal.matches(m.db.conversation(for: current)), current.replyProposal == nil
                else { throw Problem("The conversation changed. Check the latest message and try again.") }
                m.edit(source.item.id) { $0.replyProposal = proposal }
            } catch {
                if !Task.isCancelled { issue = "Couldn’t suggest a reply. Your draft is unchanged." }
            }
        }
    }
}

/// Keep one field (and its cursor, marked text and keyboard) as the draft grows above the buttons.
private struct ReplyLayout: Layout {
    let expanded: Bool

    private struct Frames {
        let field: CGRect
        let leading: CGRect
        let trailing: CGRect
    }

    private func frames(_ width: CGFloat, _ views: Subviews) -> Frames {
        let leading = views[1].sizeThatFits(.unspecified)
        let trailing = views[2].sizeThatFits(ProposedViewSize(width: max(0, width - leading.width - 6), height: nil))
        let controls = max(leading.height, trailing.height)
        let inlineWidth = width - leading.width - trailing.width - 12
        let stacked = expanded || inlineWidth < 115
        let size = views[0].sizeThatFits(ProposedViewSize(width: stacked ? width : inlineWidth, height: nil))
        let height = stacked ? size.height + 4 + controls : max(controls, size.height)
        let origin = CGPoint(x: stacked ? 0 : leading.width + 6, y: stacked ? 0 : (height - size.height) / 2)
        return Frames(
            field: CGRect(origin: origin, size: size),
            leading: CGRect(origin: CGPoint(x: 0, y: height - leading.height), size: leading),
            trailing: CGRect(origin: CGPoint(x: width - trailing.width, y: height - trailing.height), size: trailing))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        return CGSize(width: width, height: frames(width, subviews).leading.maxY)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = frames(bounds.width, subviews)
        for (view, frame) in zip(subviews, [layout.field, layout.leading, layout.trailing]) {
            view.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size))
        }
    }
}
