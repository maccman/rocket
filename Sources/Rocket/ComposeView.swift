import AppKit
import RocketCore
import SwiftUI

/// Both shortcuts use the same enabled state, recipient checks and confirmation flow.
struct SendButton<Label: View>: View {
    @Environment(\.isEnabled) private var enabled
    var active = true
    let help: String
    let action: (_ archive: Bool) -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button {
            action(false)
        } label: {
            label()
        }
        .keyboardShortcut(active ? KeyboardShortcut(.return, modifiers: .command) : nil)
        .help(help + "  ⌘↵\nSend & Archive in Rocket  ⇧⌘↵")
        .background {
            InboxKeyMonitor { event in
                guard active, enabled, event.sendsAndArchives else { return false }
                action(true)
                return true
            }
        }
    }
}

struct SendArrow: View {
    let disabled: Bool

    var body: some View {
        Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold))
            .frame(width: 30, height: 30)
            .foregroundStyle(disabled ? Color.secondary : .white)
            .background(disabled ? Color.secondary.opacity(0.14) : Color.accentColor, in: .circle)
    }
}

struct ComposeView: View {
    let m: Model
    @Binding var draft: MailDraft

    init(m: Model, draft: MailDraft) {
        self.m = m
        // A Finder drop can arrive anywhere in the window while the user is typing.
        // Keep just one editable copy, scoped to this editor's original draft ID.
        _draft = Binding(
            get: { m.composing.flatMap { $0.id == draft.id ? $0 : nil } ?? draft },
            set: { value in
                guard m.composing?.id == draft.id else { return }
                m.composing = value
            })
    }

    @State private var editor = DraftEditor<Field>()
    @State private var suggestions: RequestSuggestions?
    @State private var showCc = false
    @State private var showSubject = false
    @State private var failedSubject: SubjectInput?
    @State private var editRecipients: Field?
    @State private var sent = RecipientHistory()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var mailbox: Mailbox? { m.db.mailbox(for: draft.from) }
    private var history: RecipientHistory {
        // Never show the previous account's results while the new snapshot is loading.
        sent.connection == mailbox?.id ? sent : RecipientHistory()
    }
    private var addresses: DraftAddresses { DraftAddresses(to: draft.to, cc: draft.cc, people: m.db.people) }
    private var recipients: [String] { addresses.to ?? [] }
    private var people: [Identity] { draft.from.isEmpty ? Samples.members : m.db.people }

    @Environment(\.dismiss) private var dismiss
    @FocusState var focus: Field?
    enum Field { case to, cc, subject, body }
    var body: some View {
        Group {
            if draft.thread == nil {
                newMessage
            } else {
                fullReply.modifier(AttachmentDrop(title: "Attach to reply", accept: m.attachToMessage))
            }
        }
        .interactiveDismissDisabled()
        .background { ComposerTextDrops() }
        .background {
            // Commands inside a collapsed SwiftUI Menu don't receive key equivalents.
            InboxKeyMonitor { event in
                guard m.quickLookup == nil, m.composing?.id == draft.id || m.firstMessage?.message.id == draft.id else {
                    return false
                }
                if event.pasteAttachments(m.attachToMessage) { return true }
                if event.leaveEditor() {
                    focus = nil
                    return true
                }
                guard !event.isARepeat, let shortcut = event.rocketShortcut,
                    (event.window?.firstResponder as? NSTextView)?.hasMarkedText() != true
                else { return false }
                switch shortcut {
                case .nextSender, .previousSender:
                    let boxes = m.db.mailboxes
                    guard m.newMessage?.id == draft.id, boxes.count > 1,
                        let current = boxes.firstIndex(where: { $0.email == draft.from })
                    else { return false }
                    let step = shortcut == .nextSender ? 1 : -1
                    draft.from = boxes[(current + step + boxes.count) % boxes.count].email
                case .escape where event.shortcutModifiers.isEmpty && m.newMessage?.id == draft.id:
                    // Keep Escape available even when the close button has scrolled offscreen.
                    m.closeNewMessage(draft.id)
                case .attach: attach()
                case .focusCc where draft.record.update == nil: focusCc()
                default: return false
                }
                return true
            }
        }
        .task(id: mailbox) {
            guard let mailbox else {
                sent = RecipientHistory()
                return
            }
            let snapshot = await m.db.recipientHistory(for: mailbox)
            if !Task.isCancelled { sent = snapshot }
        }
        .sheet(item: $suggestions) { snapshot in
            SuggestionView(snapshot: snapshot) { proposed in
                do { try draft.addRequests(proposed, from: snapshot, people: m.db.people) } catch {
                    editor.issue = error.localizedDescription
                }
            }
        }
        .task {
            if draft.from.isEmpty && draft.thread == nil { draft.from = m.db.mailboxes.first?.email ?? "" }
            showSubject = !draft.subject.isEmpty
            await Task.yield()
            guard !Task.isCancelled else { return }
            if draft.to.isEmpty {
                focus = .to
            } else {
                editor.focus(.body, text: bodyText.wrappedValue, in: &focus)
            }
        }
        .onChange(of: m.firstMessage?.nextDraftID) { editor.reset() }
        .onChange(of: [draft.from, draft.to, draft.cc]) { editor.cleanup.reset() }
        .onChange(of: draft) { previous, value in
            guard m.composing?.id == value.id else { return }
            m.db.keep(value)
            // A background suggestion shouldn't dismiss a recipient or delivery error.
            if value.suggestedSubject == nil || value.suggestedSubject == previous.suggestedSubject {
                editor.issue = nil
            }
        }
    }

    private var pendingSubject: SubjectInput? {
        guard let draft = m.newMessage, let input = SubjectInput(draft), input != failedSubject else { return nil }
        return input
    }

    private var newMessage: some View {
        let first = m.firstMessage
        let input = pendingSubject
        return VStack(spacing: 12) {
            if let first {
                ScrollView {
                    ChatBubble(
                        post: first.post, name: "You", agent: false,
                        mentions: Mention.sentHandles(in: first.post, people: m.db.people),
                        outgoingStatus: OutgoingStatus(m: m, outgoing: first)
                    )
                    .frame(maxWidth: 750).padding(18).frame(maxWidth: .infinity)
                }
                .defaultScrollAnchor(.bottom)
                .transition(.outgoingMessage)
            } else {
                addressing(suggesting: input != nil)
            }
            editor.cleanup.issue
            attachments
            messageBar(first, suggesting: input != nil).fixedSize(horizontal: false, vertical: true)
        }
        .task(id: input) {
            guard let input else { return }
            let suggestion = await input.suggestion()
            guard !Task.isCancelled, pendingSubject == input else { return }
            if let suggestion {
                input.apply(suggestion, to: &draft)
            } else {
                failedSubject = input
            }
        }
        // Stop showing progress even if the system model stalls.
        .task(id: input) {
            guard let input else { return }
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, pendingSubject == input else { return }
            failedSubject = input
        }
        .animation(reduceMotion || first == nil ? nil : .messageArrival, value: first?.post.id)
        .modifier(SendTransition(post: first?.post))
        .padding(.horizontal, 24).padding(.bottom, 20)
    }

    private func addressing(suggesting: Bool) -> some View {
        VStack(spacing: 12) {
            NewMessageRecipients(
                m: m, from: draft.from, history: history, to: $draft.to, cc: $draft.cc, showCc: $showCc,
                edit: $editRecipients,
                focus: $focus,
                next: .body
            )
            .frame(minHeight: 135)
            if !draft.record.asks.isEmpty { VStack(spacing: 0) { draftExtras } }
            issue
            if !showSubject && draft.hasContent {
                Button {
                    if let suggestion = draft.suggestedSubject { draft.subject = suggestion }
                    showSubject = true
                    focus = .subject
                } label: {
                    Text(verbatim: suggesting ? "Suggesting subject…" : "Subject · " + draft.conversationSubject)
                        .lineLimit(1)
                        .font(.callout).foregroundStyle(.secondary)
                }.buttonStyle(.plain).help("Set a different email subject")
            }
            if m.db.mailboxes.isEmpty {
                HStack {
                    Text("Saved on this Mac").foregroundStyle(.secondary)
                    Spacer()
                    connectGmail.buttonStyle(.link)
                }.font(.callout)
            }
            mentions
        }
        .transition(.identity)
    }

    @ViewBuilder private var mentions: some View {
        if focus == .body, draft.record.update == nil {
            let thread = m.db.threadID(for: draft).flatMap(m.lookup)
            MentionPicker(
                m: m, account: draft.from, recipients: addresses.all,
                conversation: thread.map { m.db.conversation(for: $0) },
                text: draft.text, selection: editor.selection.value
            ) { completion in
                editor.complete(completion, in: .body, focus: &focus) {
                    try draft.apply(completion, people: m.db.people)
                    return .body
                }
            }
        }
    }

    private var bodyText: Binding<String> {
        guard let first = m.firstMessage, first.message.id == draft.id else { return $draft.text }
        return m.nextMessage(after: first)
    }

    private var cleanupButton: CleanupButton {
        CleanupButton(
            cleanup: editor.cleanup, preferences: m.db.preferences, text: bodyText, selection: $editor.selection.value)
    }

    private func messageBar(_ first: OutgoingMessage?, suggesting: Bool) -> some View {
        let text = bodyText
        let addresses = self.addresses
        let sendHelp = suggesting ? "Send with Gmail · " + draft.conversationSubject : "Send with Gmail"
        let disabled =
            sending || editor.cleanup.running || !draft.hasContent || editRecipients != nil
            || (addresses.to ?? []).isEmpty || addresses.cc == nil
        return HStack(alignment: .bottom, spacing: 10) {
            Menu {
                Button("Attach Files…", systemImage: "paperclip", action: attach)
                if draft.subject.isEmpty {
                    Button(showSubject ? "Hide Subject" : "Add Subject", systemImage: "textformat") {
                        showSubject.toggle()
                        focus = showSubject ? .subject : .body
                    }
                }
                moreActions
            } label: {
                Image(systemName: "plus").font(.system(size: 16, weight: .medium))
                    .frame(width: 36, height: 36).contentShape(.circle)
            }.menuIndicator(.hidden).menuStyle(.button).buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle).padding(.bottom, 5)
                .accessibilityLabel("Message options").help("Add a subject, Cc, attachments or requests")
                .disabled(first != nil)
            HStack(alignment: .bottom, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    if first == nil && (showSubject || !draft.subject.isEmpty) {
                        TextField(
                            suggesting ? "Suggesting subject…" : draft.conversationSubject.fallback("Subject"),
                            text: $draft.subject
                        )
                        .accessibilityLabel("Subject").font(.callout.weight(.medium)).focused($focus, equals: .subject)
                        .onSubmit { focus = .body }
                        Divider()
                    }
                    MessageEditor(
                        placeholder: "Message", text: text, selection: $editor.selection,
                        lines: first != nil || draft.record.asks.isEmpty ? 1...6 : 1...3
                    )
                    .draftEditor(
                        editor, focus: $focus, equals: .body, text: text.wrappedValue, recipients: addresses.all,
                        people: people
                    ).lineSpacing(3)
                    .modifier(SendSource())
                }.textFieldStyle(.plain).padding(.vertical, 4)
                AttachButton(attach: attach)
                cleanupButton
                    .padding(.bottom, 2)
                SendButton(help: sendHelp, action: send) {
                    SendArrow(disabled: disabled)
                }
                .buttonStyle(.plain).disabled(disabled)
                .accessibilityLabel("Send")
            }
            .padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 8)
            .glassEffect(.regular, in: .rect(cornerRadius: 22))
            .overlay {
                RoundedRectangle(cornerRadius: 22).strokeBorder(
                    focus == .body || focus == .subject ? Color.accentColor.opacity(0.6) : Color.rule
                ).allowsHitTesting(false)
            }
        }
    }

    private var fullReply: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Reply").font(.title3.weight(.semibold))
                Spacer()
                Image(systemName: "envelope")
                Text(draft.from).foregroundStyle(Color.dim)
            }.padding(.bottom, 16)
            pendingSend.padding(.bottom, 10)
            Divider()
            ReplyAddresses(m: m, draft: $draft, history: history, showCc: showCc, focus: $focus)
            HStack {
                Text("Subject").foregroundStyle(Color.dim).frame(width: 56, alignment: .leading)
                TextField("Subject", text: $draft.subject).textFieldStyle(.plain).font(.body.weight(.medium))
                    .focused($focus, equals: .subject).disabled(true)
                    .onSubmit { focus = .body }
            }.frame(height: 38)
            Divider()
            if let change = draft.record.update {
                Text(change.action.label + " · " + change.ask.title).font(.callout.weight(.medium)).foregroundStyle(
                    Color.sun
                ).padding(.top, 10)
            }
            TextEditor(text: $draft.text, selection: $editor.selection.editor)
                .draftEditor(
                    editor, focus: $focus, equals: .body, text: draft.text, recipients: addresses.all, people: people
                )
                .scrollContentBackground(.hidden)
                .font(.system(size: 15)).lineSpacing(4).padding(.vertical, 12)
                .frame(minHeight: 88)
            mentions
            draftExtras
            attachments.padding(.bottom, 8)
            if let id = m.db.threadID(for: draft), let current = m.lookup(id),
                current.revision != draft.revision
            {
                HStack {
                    Text("A newer message arrived. Review the conversation first.").foregroundStyle(Color.sun)
                    Button("View thread") {
                        m.db.keep(draft)
                        dismiss()
                        m.open(current.id)
                    }
                    Button("Use latest reply") {
                        do {
                            try draft.useLatestReply(in: current)
                        } catch { editor.issue = error.localizedDescription }
                    }
                }
            }
            issue
            editor.cleanup.issue
            Divider()
            HStack {
                let blank = draft.isBlankReply(to: m.db.threadID(for: draft).flatMap(m.lookup))
                Button(blank ? "Cancel" : "Save & Close", action: saveAndClose).keyboardShortcut(.cancelAction)
                    .disabled(m.composeImport.busy)
                Button("Attach", systemImage: "paperclip", action: attach)
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                if draft.record.update == nil {
                    Menu {
                        moreActions
                    } label: {
                        Label("More", systemImage: "ellipsis.circle")
                    }.fixedSize()
                }
                cleanupButton
                Spacer()
                if m.db.mailboxes.isEmpty { connectGmail }
                SendButton(help: "Send with Gmail", action: send) { Text("Send") }
                    .buttonStyle(.borderedProminent).disabled(sending || editor.cleanup.running)
            }.padding(.top, 15)
        }.padding(22).frame(width: 740, height: 536).background(Color.paper)
    }

    @ViewBuilder private var pendingSend: some View {
        if let pending = m.pendingSend, pending.message.id != draft.id {
            UndoSendBar(pending: pending) {
                m.db.keep(draft)
                m.composing = nil
                m.undoSend(pending.id)
            }
        }
    }

    @ViewBuilder private var draftExtras: some View {
        if !draft.record.asks.isEmpty {
            Divider()
            Text("Everyone on this email can read all requests.").font(.callout).foregroundStyle(.secondary)
                .padding(.top, 6)
            ScrollView {
                VStack(spacing: 4) {
                    ForEach($draft.record.asks) { $ask in
                        let id = ask.id
                        AskField(ask: $ask, addresses: recipients) {
                            draft.record.asks.removeAll { $0.id == id }
                        }
                    }
                }
            }.frame(height: min(draft.thread == nil ? 68 : 112, CGFloat(draft.record.asks.count) * 36)).padding(
                .vertical, 8)
        }
    }

    private var attachments: some View {
        let first = m.firstMessage
        return DraftAttachments(
            store: m.attachments, account: draft.from,
            files: first.map(m.nextFiles) ?? draft.files, loading: m.composeImport
        ) { id in
            if let first {
                m.updateNextMessage(after: first) { $0.files.removeAll { $0.id == id } }
            } else {
                draft.files.removeAll { $0.id == id }
            }
        }
    }

    @ViewBuilder private var issue: some View {
        if let warning = editor.issue {
            ScrollView {
                Text(warning).font(.callout).foregroundStyle(Color.sun).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 48).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func focusCc() {
        showCc = true
        if draft.thread == nil { editRecipients = .cc } else { focus = .cc }
    }

    @ViewBuilder private var moreActions: some View {
        if draft.cc.isEmpty {
            Button(showCc ? "Hide Cc" : "Add Cc") {
                if showCc {
                    showCc = false
                    if editRecipients == .cc { editRecipients = .to }
                } else {
                    focusCc()
                }
            }.keyboardShortcut("c", modifiers: [.command, .shift])
        }
        Button {
            let selectedText = editor.selection.selectedText(in: draft.text)
            draft.addRequest(selectedText: selectedText, recipients: recipients)
        } label: {
            Label("Add request", systemImage: "plus.circle")
        }
        .help("Select message text first to use it as the request")
        .disabled(draft.record.asks.count >= 12)
        Button {
            do {
                suggestions = try RequestSuggestions(
                    draft: draft, people: m.db.people, preferences: m.db.preferences)
            } catch { editor.issue = error.localizedDescription }
        } label: {
            Label("Suggest requests…", systemImage: "sparkles")
        }.disabled(draft.record.asks.count >= 12)
    }

    private var connectGmail: some View {
        Button("Connect Gmail") {
            saveAndClose()
            m.showSettings(.connections)
        }.disabled(m.composeImport.busy)
    }

    private func saveAndClose() {
        if draft.thread == nil {
            m.closeNewMessage(draft.id)
        } else {
            m.db.keep(draft)
            m.save()
            dismiss()
        }
    }

    private var sending: Bool { m.delivery != nil || m.composeImport.blocksSend }

    private func send(archive: Bool) {
        guard !sending else { return }
        do {
            var sending = draft
            // A quick Send can beat generation. Freeze the fallback in that case.
            if draft.thread == nil && draft.suggestedSubject == nil { sending.subject = draft.conversationSubject }
            try m.queueSend(sending, archive: archive)
            if draft.thread == nil {
                m.previewSendID = draft.id
                editor.sent(archive: archive, next: .body, focus: &focus)
            }
            m.composing = nil
        } catch { editor.issue = error.localizedDescription }
    }

    private func attach() { m.attachToMessage(AttachmentSource.choose()) }
}
