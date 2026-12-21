import RocketCore
import SwiftUI

struct MessageEditor: View {
    let m: Model
    let id: UUID

    var body: some View {
        if let current = m.composing, current.id == id {
            Editor(
                m: m,
                draft: Binding(
                    get: {
                        guard let draft = m.composing, draft.id == id else { return current }
                        return draft
                    },
                    set: { draft in
                        guard m.composing?.id == id, draft.id == id else { return }
                        m.composing = draft
                        m.db.keep(draft)
                    })
            ).id(id)
        }
    }
}

private struct Editor: View {
    let m: Model
    @Binding var draft: MailDraft
    @AppStorage("suggestSubjects") private var suggestSubjects = true
    @State private var copies = false
    @State private var closing = false
    @State private var request: Ask?
    @State private var history = RecipientHistory()
    @State private var issue: String?
    @FocusState private var focus: MessageField?
    @State private var caret: TextSelection?

    private var mailbox: Mailbox? { m.db.mailbox(for: draft.from) }
    private var newMessage: Bool { draft.thread == nil && draft.intent == nil }
    private var topic: SubjectInput? { suggestSubjects ? SubjectInput(draft) : nil }
    private var targets: [String] {
        ((try? Address.resolve(draft.to, people: m.db.people)) ?? []).filter { $0 != draft.from }
    }
    private var bcc: Binding<String> {
        Binding(get: { draft.newMessageBcc ?? "" }, set: { draft.newMessageBcc = $0.isEmpty ? nil : $0 })
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    sender
                    Divider()
                    if draft.record.update != nil {
                        LabeledContent("To", value: draft.to).padding(.vertical, 12)
                        if !draft.cc.isEmpty { LabeledContent("Cc", value: draft.cc).padding(.bottom, 12) }
                    } else {
                        addresses
                    }
                    Divider()
                    subject
                    Divider()
                    TextField("Message", text: $draft.text, selection: $caret, axis: .vertical)
                        .focused($focus, equals: .body).textFieldStyle(.plain)
                        .lineLimit(1...).writingToolsBehavior(.complete)
                        .frame(maxWidth: .infinity, minHeight: 108, alignment: .topLeading)
                        .padding(.vertical, 18)
                        .contentShape(.rect).onTapGesture { focus = .body }
                        .accessibilityIdentifier("compose-body")
                    DraftFiles(
                        m: m, files: draft.files, queue: m.composeImport,
                        remove: { file in
                            draft.files.removeAll { $0.id == file.id }
                        })
                    requests
                }
                .frame(maxWidth: 680).padding(.horizontal, 20)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.paper)
            .navigationTitle(draft.record.update?.action.label ?? (newMessage ? "New Message" : "Reply"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") {
                        if draft.isEmpty { m.composing = nil } else { closing = true }
                    }
                    .disabled(m.composeImport.busy)
                    .confirmationDialog("Close message?", isPresented: $closing) {
                        Button("Save draft") { save() }
                        Button("Discard draft", role: .destructive) { discard() }
                        Button("Cancel", role: .cancel) {}
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if mailbox != nil {
                        Button("Send", systemImage: "arrow.up") { send() }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.return, modifiers: .command)
                            .disabled(
                                !draft.hasContent || draft.to.trimmed.isEmpty || m.delivery != nil
                                    || m.composeImport.blocksSend)
                    } else {
                        Button("Save draft") { save() }.disabled(draft.isEmpty || m.composeImport.busy)
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 4) {
                    if focus == .body, draft.record.update == nil {
                        let visible = DraftAddresses(to: draft.to, cc: draft.cc, people: m.db.people)
                        let hidden = (try? Address.resolve(bcc.wrappedValue, people: m.db.people)) ?? []
                        MentionStrip(
                            m: m, account: draft.from, text: draft.text, selection: caret,
                            visible: visible.all, hidden: hidden
                        ) { completion in
                            do {
                                try draft.apply(completion, people: m.db.people)
                                caret = TextSelection(insertionPoint: completion.caret)
                            } catch { issue = error.localizedDescription }
                        }
                        .background(Color.paper).padding(.horizontal, 16)
                    }
                    HStack {
                        AttachButton(add: { m.attachToMessage($0) })
                        if draft.record.update == nil && draft.record.asks.count < 12 {
                            Button {
                                request = Ask(owner: targets.first ?? "", title: "")
                            } label: {
                                Image(systemName: "checklist").font(.title3).frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("Add request").glassEffect(.regular.interactive(), in: .circle)
                        }
                        Spacer()
                        if focus != nil {
                            Button {
                                focus = nil
                            } label: {
                                Image(systemName: "keyboard.chevron.compact.down").frame(width: 44, height: 44)
                            }.accessibilityLabel("Hide keyboard").accessibilityIdentifier("compose-hide-keyboard")
                                .glassEffect(.regular.interactive(), in: .circle)
                        }
                    }.padding(.horizontal, 18).padding(.vertical, 8)
                }
            }
            .sheet(item: $request) { ask in
                RequestEditor(ask: ask, owners: targets, record: $draft.record)
            }
            .alert(
                "Check your message",
                isPresented: Binding(
                    get: { issue != nil }, set: { if !$0 { issue = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(issue ?? "")
            }
        }
        .interactiveDismissDisabled(m.composeImport.busy)
        .mailAlert(m, enabled: issue == nil)
        .task {
            await Task.yield()
            guard !Task.isCancelled else { return }
            if draft.isEmpty { focus = .address(.to) } else if !draft.to.isEmpty && draft.text.isEmpty { focus = .body }
        }
        .task(id: mailbox?.id) {
            history = RecipientHistory()
            if let mailbox {
                let result = await m.db.recipientHistory(for: mailbox)
                if !Task.isCancelled { history = result }
            }
        }
        .task(id: topic) {
            guard let input = topic, let suggestion = await input.suggestion(), !Task.isCancelled else { return }
            input.apply(suggestion, to: &draft)
        }
    }

    @ViewBuilder private var sender: some View {
        HStack {
            Text("From").foregroundStyle(.secondary)
            if m.db.mailboxes.isEmpty {
                Text("Local draft").fontWeight(.medium)
            } else if newMessage && (mailbox == nil || m.db.mailboxes.count > 1) {
                Picker("From", selection: $draft.from) {
                    if mailbox == nil { Text("Choose account").tag(draft.from) }
                    ForEach(m.db.mailboxes) { box in Text(verbatim: box.email).tag(box.email) }
                }.labelsHidden().tint(.primary)
            } else {
                Text(verbatim: draft.from)
            }
        }.frame(minHeight: 53)
        if mailbox == nil {
            Text(m.db.mailboxes.isEmpty ? "Connect Gmail in Settings to send this draft." : "Choose a sending account.")
                .font(.footnote).foregroundStyle(.secondary).padding(.bottom, 12)
        }
    }

    @ViewBuilder private var addresses: some View {
        line(.to, text: $draft.to)
        Divider()
        if copies || !draft.cc.isEmpty || !bcc.wrappedValue.isEmpty {
            line(.cc, text: $draft.cc)
            if newMessage {
                Divider()
                line(.bcc, text: bcc)
            }
        } else {
            Button {
                copies = true
            } label: {
                Text(newMessage ? "Cc / Bcc" : "Cc")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 53, alignment: .leading)
                    .contentShape(.rect)
            }
        }
    }

    private func line(_ field: ReplyField, text: Binding<String>) -> some View {
        let other = [
            field == .to ? "" : draft.to, field == .cc ? "" : draft.cc,
            field == .bcc ? "" : bcc.wrappedValue,
        ].joined(separator: ", ")
        return AddressLine(
            m: m, field: field, from: draft.from, history: history, excluded: other,
            value: text, focus: $focus)
    }

    private var subject: some View {
        HStack(spacing: 10) {
            Text("Subject").foregroundStyle(.secondary)
            TextField("", text: $draft.subject, prompt: Text(verbatim: draft.conversationSubject))
                .focused($focus, equals: .subject).submitLabel(.next).onSubmit { focus = .body }
                .accessibilityLabel("Subject").accessibilityIdentifier("compose-subject")
            if let suggestion = draft.suggestedSubject {
                Button("Use suggestion", systemImage: "sparkles") { draft.subject = suggestion }
                    .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
            }
        }
        .frame(minHeight: 53)
    }

    @ViewBuilder private var requests: some View {
        if let change = draft.record.update {
            Label(change.action.label, systemImage: "checklist").font(.headline)
            Text(draft.record.footer).font(.subheadline).foregroundStyle(.secondary)
        } else if !draft.record.asks.isEmpty {
            Text("Included in your email").font(.footnote).foregroundStyle(.secondary).padding(.top)
            ForEach(draft.record.asks) { ask in
                Button {
                    request = ask
                } label: {
                    HStack {
                        Image(systemName: "checklist")
                        VStack(alignment: .leading) {
                            Text(ask.title)
                            Text(ask.owner).foregroundStyle(.secondary).font(.footnote)
                            if let date = ask.due { Text("Due \(date)").font(.footnote) }
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption)
                    }.padding(.vertical, 10).contentShape(.rect)
                }.buttonStyle(.plain)
            }
        }
    }

    private func save() {
        m.db.keep(draft)
        m.save()
        m.composing = nil
        if m.db.drafts.contains(where: { $0.id == draft.id }) { m.notify("Draft saved", symbol: "doc") }
    }

    private func discard() {
        if newMessage {
            m.discardNewMessage(draft.id)
        } else {
            m.discardDraft(draft)
            m.composing = nil
        }
    }

    private func send() {
        do {
            var message = draft
            if newMessage && draft.suggestedSubject == nil { message.subject = draft.conversationSubject }
            try m.queueSend(message)
            m.composing = nil
        } catch { issue = error.localizedDescription }
    }
}
