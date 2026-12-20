import RocketCore
import SwiftUI

struct ThreadView: View {
    @Bindable var m: Model
    let item: Item
    @State private var cleanup = ComposerCleanup()
    @State private var showRule = false
    @State private var rulePhrase = ""
    @State private var ruleBucket = Bucket.needs
    @FocusState private var replyFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var busy: Bool { m.jobs[item.id] != nil }
    private var agent: Source { m.db.preferences.agent }

    var body: some View {
        let search = m.readerSearch
        let outgoing = m.outgoing(in: item)
        let conversation = Conversation(item: item, linked: [], team: [])
        let entries = conversation.readerEntries(outgoing: outgoing?.post)
        // Sample replies are appended directly, without a Gmail preview.
        let sent = item.posts.last.flatMap { $0.mine && item.sample ? $0 : nil }
        let arrival = outgoing?.post ?? sent
        let unread = m.unreadRange(for: item)
        let reply = UnreadReply(m, in: conversation)
        VStack(spacing: 0) {
            ReaderBar(m: m, conversation: conversation, showingEarlier: .constant(false))
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 17) {
                        metadata
                        if !item.requests.isEmpty { ThreadRequests(m: m, item: item, requests: item.requests) }
                        ForEach(entries) { entry in
                            let post = entry.post
                            switch entry.kind {
                            case .note:
                                AgentNote(note: post, current: search?.current.id)
                            case .outgoing:
                                messageCard(post, agent: false, outgoing: outgoing)
                                    .transition(.outgoingMessage)
                            case .message:
                                if unread?.first == post.id { UnreadDivider() }
                                messageCard(post, agent: item.source.agent && !post.mine)
                                    .readerPost(post.id, current: search?.current.id, unread: reply)
                                    .transition(post.id == sent?.id ? .outgoingMessage : .identity)
                                if let mail = post.mail {
                                    MailAttachments(
                                        m: m, account: item.mailAccount ?? "", mail: mail, post: post.id, details: true)
                                }
                            }
                        }
                        if outgoing == nil, let saved = m.db.replyDraft(for: item) {
                            HStack {
                                Image(systemName: saved.attempted == nil ? "doc" : "paperplane")
                                Text(saved.text.isEmpty ? "Saved reply" : saved.text).lineLimit(1)
                                Spacer()
                                if saved.attempted == nil {
                                    Button("Continue reply") { m.composing = saved }
                                } else {
                                    Button("View delivery") { m.navigate(Route(page: .drafts)) }
                                }
                            }.padding(15).background(Color.shell, in: .rect(cornerRadius: 12))
                        }
                        if busy {
                            HStack {
                                ProgressView().controlSize(.small)
                                Text("\(agent.rawValue) is working…").foregroundStyle(Color.dim)
                                Spacer()
                                Button("Stop") { m.jobs[item.id]?.cancel() }
                            }.padding(.vertical, 8)
                        }
                        Color.clear.frame(height: 21).sendAnchor(.end).id("end")
                    }
                    .animation(reduceMotion || arrival == nil ? nil : .messageArrival, value: arrival?.id)
                    .frame(maxWidth: 750, alignment: .leading).padding(.horizontal, 32).padding(.top, 20)
                    .frame(maxWidth: .infinity)
                }
                .environment(\.messageSearch, search?.phrase)
                .modifier(
                    ReadingPosition(
                        reader: reader, entries: entries, searchMatch: search?.current.id, outgoingID: arrival?.id)
                )
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if item.source == .gmail && (outgoing != nil || m.db.replyDraft(for: item) == nil) {
                        composer(outgoing)
                    }
                }
                .modifier(SendTransition(post: arrival))
            }
        }
        .toolbar { ToolbarItemGroup(placement: .automatic) { controls } }
        .onChange(of: m.focusCompose, initial: true) { _, request in
            guard request?.thread == item.id else { return }
            m.focusCompose = nil
            replyFocused = true
        }
        .sheet(isPresented: $showRule) {
            VStack(alignment: .leading, spacing: 15) {
                Text("Teach Rocket").font(.title2.weight(.medium))
                Text(
                    "Sort future \(item.source.rawValue) threads when the subject or latest message contains this phrase."
                ).foregroundStyle(Color.dim)
                TextField("e.g. launch email", text: $rulePhrase)
                Picker("Move to", selection: $ruleBucket) {
                    ForEach(item.ruleBuckets, id: \.self) { Text($0.label).tag($0) }
                }
                HStack {
                    Spacer()
                    Button("Cancel") { showRule = false }.keyboardShortcut(.cancelAction)
                    Button("Save Rule") {
                        m.addRule(
                            Rule(
                                item.source, phrase: rulePhrase.trimmed, bucket: ruleBucket,
                                mailAccount: item.mailAccount))
                        showRule = false
                    }.keyboardShortcut(.defaultAction).disabled(rulePhrase.trimmed.isEmpty)
                }
            }.padding(24).frame(width: 410)
        }
    }

    var metadata: some View {
        HStack(spacing: 7) {
            Mark(source: item.source, size: 15)
            if !item.context.isEmpty { Text(item.context).lineLimit(1) }
            if let category = item.decision?.category {
                Label(category.rawValue, systemImage: "tag").help("Category assigned by automatic triage")
            }
            Text(item.reason).fontWeight(.medium)
            if let link = item.link, link.scheme == "https" {
                Link(destination: link) { Image(systemName: "arrow.up.right.square") }.help("Open original")
            }
        }.font(.system(size: 12.5)).foregroundStyle(Color.dim)
    }

    @ViewBuilder
    var controls: some View {
        SnoozeMenu(m: m, item: item).imageScale(.large).fontWeight(.medium)
        Menu {
            MoveOptions(m: m, item: item)
            Divider()
            if !item.source.agent {
                Button("Create Sorting Rule…") { showRule = true }
            }
            Button("Export Thread & Draft…") { m.export(item) }
            Button("Copy Thread & Draft") { copy(item.markdown) }
            ShareLink(item: item.markdown) { Label("Share Thread & Draft", systemImage: "square.and.arrow.up") }
        } label: {
            Label("More actions", systemImage: "ellipsis")
        }.menuIndicator(.hidden).imageScale(.large).help("More actions")
        Button {
            m.move(item, to: item.bucket == .closed ? .needs : .closed)
        } label: {
            Label(
                item.bucket == .closed ? "Reopen" : "Archive",
                systemImage: item.bucket == .closed ? "arrow.uturn.backward" : "archivebox"
            )
        }.help("Archive or reopen  E")
    }

    private func messageCard(_ post: Post, agent: Bool, outgoing: OutgoingMessage? = nil) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 9) {
                if agent, let src = Source(rawValue: post.author) {
                    Mark(source: src, size: 21)
                } else {
                    ContactAvatar(
                        name: post.author, email: post.mail?.from, brandDomain: item.brandDomain(for: post),
                        agent: agent, size: 30)
                }
                Text(post.author).fontWeight(.medium)
                Text(
                    post.date.formatted(
                        date: Calendar.current.isDateInToday(post.date) ? .omitted : .abbreviated, time: .shortened)
                )
                .font(.system(size: 12)).foregroundStyle(Color.faint)
                Spacer()
                Tool("doc.on.doc", "Copy message") { copy(post.text) }
            }
            if let subject = post.subject, item.posts.count > 1 {
                Text(subject).fontWeight(.semibold).textSelection(.enabled)
            }
            MessageBody(post: post).sendDestination(post)
            if let outgoing { OutgoingDetails(outgoing) }
        }.padding(.horizontal, 17).padding(.top, 12).padding(.bottom, 18)
            .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(Color.rule) }
    }
    private var replyTitle: String {
        guard !item.sample, let reply = try? MailDraft(reply: item, from: item.mailAccount ?? "", all: true)
        else { return "Reply to \(item.sender)" }
        return "Reply to " + reply.to + (reply.cc.isEmpty ? "" : " · Cc " + reply.cc)
    }

    private func composer(_ outgoing: OutgoingMessage?) -> some View {
        // Older Gmail rows without a timeline still use the full editor for attachments.
        let canAttach = item.source == .gmail && !item.sample && outgoing == nil
        func attach(_ files: [AttachmentSource]) {
            guard canAttach, !files.isEmpty, m.composing == nil, let current = m.item, current.id == item.id else {
                return
            }
            m.compose(reply: current)
            if m.composing?.thread != nil { m.attachToMessage(files) }
        }
        let text =
            outgoing.map { m.nextMessage(after: $0) }
            ?? Binding(
                get: { m.lookup(item.id)?.draft ?? "" },
                set: { m.write($0, for: item.id) })
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "arrowshape.turn.up.left").foregroundStyle(Color.dim)
                Text(replyTitle).fontWeight(.medium).lineLimit(1).help(replyTitle)
                    .replyFrom(m.db.mailboxAddress(for: item))
                if !item.sample {
                    Button("Reply All") { m.compose(reply: item, all: true) }
                    AttachButton { attach(AttachmentSource.choose()) }.disabled(!canAttach)
                }
                Spacer()
                CleanupButton(cleanup: cleanup, preferences: m.db.preferences, text: text)
                    .disabled(busy)
                    .onChange(of: outgoing?.nextDraftID) { cleanup.reset() }
                if !text.wrappedValue.isEmpty { Tool("doc.on.doc", "Copy draft") { copy(text.wrappedValue) } }
            }.frame(minHeight: 40).padding(.horizontal, 16)
            cleanup.issue.padding(.horizontal, 18)
            MessageEditor(placeholder: "Write a reply…", text: text, lines: 2...7)
                .modifier(SendSource())
                .lineSpacing(2)
                .padding(.horizontal, 18).padding(.bottom, 16).focused($replyFocused)
            HStack(spacing: 11) {
                Menu {
                    Button("Draft a reply") { m.draftReply(item, instruction: "Draft a reply.") }
                    if !item.draft.isEmpty {
                        Button("Make shorter") {
                            m.draftReply(item, instruction: "Shorten the existing draft.")
                        }
                        Button("Make warmer") {
                            m.draftReply(item, instruction: "Make the existing draft warmer.")
                        }
                        Button("Fix spelling and grammar") {
                            m.draftReply(item, instruction: "Correct spelling and grammar only.")
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles").font(.system(size: 12))
                        Text(item.draftedBy.map { "Drafted by \($0)" } ?? "Draft with \(agent.rawValue)")
                        Image(systemName: "chevron.down").font(.caption2)
                    }
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).tint(Color.dim).fixedSize().disabled(
                    busy || cleanup.running || outgoing != nil
                )
                .help("Send the thread and draft to \(agent.rawValue) for writing help")
                Spacer()
                Button("Discard") {
                    replyFocused = false
                    if outgoing == nil { m.discardReply(item) } else { text.wrappedValue = "" }
                }.buttonStyle(.plain).foregroundStyle(Color.dim).disabled(
                    text.wrappedValue.isEmpty)
                SendButton(help: item.sample ? "Save sample reply locally" : "Send with Gmail") { archive in
                    guard let current = m.item, current.id == item.id else { return }
                    m.send(current, archive: archive)
                } label: {
                    Label("Send", systemImage: "paperplane.fill")
                }.buttonStyle(.borderedProminent)
                    .disabled(item.draft.trimmed.isEmpty || busy || cleanup.running || m.delivery != nil)
            }.font(.callout).padding(.horizontal, 16).padding(.bottom, 12)
        }.frame(maxWidth: 750)
            .glassEffect(.regular, in: .rect(cornerRadius: 24))
            .background {
                ComposerTextDrops()
                InboxKeyMonitor { event in
                    guard canAttach, replyFocused, m.quickLookup == nil else { return false }
                    return event.pasteAttachments(attach)
                }
            }
            .modifier(
                AttachmentDrop(title: canAttach ? "Attach to reply" : "New message with attachments") {
                    if canAttach { attach($0) } else { m.attachToMessage($0) }
                }
            )
            .composerMargins()
    }
    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        m.notify("Copied to clipboard")
    }
}
