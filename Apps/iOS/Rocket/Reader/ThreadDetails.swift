import RocketCore
import SwiftUI

struct ThreadDetails: View {
    let m: Model
    let thread: Conversation
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(verbatim: thread.item.title).font(.headline).textSelection(.enabled)
                    LabeledContent("Account", value: thread.account)
                    if thread.item.sample { Label("Sample conversation", systemImage: "tray.full") }
                    if !thread.item.reason.isEmpty {
                        LabeledContent("Sorting", value: thread.item.reason)
                    }
                    if let link = thread.item.link, link.scheme == "https", link.host == "mail.google.com" {
                        Link("Open in Gmail", destination: link)
                    }
                }
                if !thread.customers.isEmpty {
                    Section("Email participants") {
                        ForEach(thread.customers, id: \.self) { email in
                            NavigationLink {
                                List(thread.visible(to: email)) { post in
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(post.author).font(.headline)
                                        Text(post.date, format: .dateTime).font(.caption).foregroundStyle(.secondary)
                                        Text(post.readableText).textSelection(.enabled)
                                    }
                                }.navigationTitle("Shared emails")
                            } label: {
                                Text(verbatim: email)
                            }
                        }
                    }
                }
                if !thread.teamRecipients.isEmpty {
                    Section("Team discussion") {
                        ForEach(thread.teamRecipients, id: \.self) { email in
                            Label {
                                Text(verbatim: email)
                            } icon: {
                                Image(systemName: "lock.fill").foregroundStyle(Color.teamGreen)
                            }
                        }
                    }
                }
                if !thread.item.notes.isEmpty {
                    Section("Private notes") {
                        ForEach(thread.item.notes) { note in
                            Text(verbatim: note.text).textSelection(.enabled)
                        }.onDelete { indices in
                            var notes = thread.item.notes
                            notes.remove(atOffsets: indices)
                            m.change(thread.item, \.notes, to: notes, notice: "Note removed")
                        }
                    }
                }
                if let tags = thread.item.tags, !tags.isEmpty {
                    Section("Tags") { Text(tags.joined(separator: ", ")) }
                }
            }
            .navigationTitle("Conversation").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
        }
    }
}

struct PrivateNote: View {
    let m: Model
    let item: Item
    @Environment(\.dismiss) private var dismiss
    @State private var bodyText = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading) {
                Label("Only you can see this note on this device.", systemImage: "lock.fill")
                    .font(.subheadline).foregroundStyle(.secondary).padding(.leading, 5)
                TextEditor(text: $bodyText).focused($focused).accessibilityLabel("Note")
            }
            .padding()
            .navigationTitle("Private note").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save note", systemImage: "checkmark") {
                        guard let current = m.lookup(item.id) else { return }
                        let note = Post("You", bodyText.trimmed, mine: true)
                        m.change(current, \.notes, to: current.notes + [note], notice: "Private note saved")
                        dismiss()
                    }.disabled(bodyText.trimmed.isEmpty)
                }
            }
            .onAppear { focused = true }
        }
        .interactiveDismissDisabled(!bodyText.isEmpty)
    }
}

struct RequestsSheet: View {
    let m: Model
    let item: Item
    @Environment(\.dismiss) private var dismiss
    @State private var resolving: TrackedRequest?
    @State private var decision = ""

    var body: some View {
        NavigationStack {
            Form {
                ForEach(item.requests) { request in
                    Section {
                        Text(request.ask.title).font(.headline)
                        Text(verbatim: request.ask.owner).foregroundStyle(.secondary)
                        if let due = request.ask.due { LabeledContent("Due", value: due) }
                        if let outcome = request.outcome {
                            Text(outcome)
                        } else if let response = request.response {
                            Text(response.readableText)
                        }
                        if request.open && request.outgoing {
                            ForEach(request.candidates) { post in
                                Button("Link reply · \(post.readableText.prefix(50))") {
                                    var links = item.linkedResponses ?? [:]
                                    links[post.id] = request.id
                                    m.change(item, \.linkedResponses, to: links, notice: "Reply linked")
                                }
                            }
                            if item.sample {
                                Button("Resolve") {
                                    decision = ""
                                    resolving = request
                                }
                            } else {
                                Button("Resolve") { start(.resolve, request) }
                                Button("Cancel request", role: .destructive) { start(.cancel, request) }
                            }
                        } else if request.open && !item.sample && request.ask.owner == item.mailAccount {
                            Button("Answer") { start(.answer, request) }
                        }
                    } header: {
                        Text(request.status.rawValue)
                    }
                }
            }
            .navigationTitle("Requests").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
            .alert(
                "Record a decision",
                isPresented: Binding(
                    get: { resolving != nil }, set: { if !$0 { resolving = nil } }), presenting: resolving
            ) { request in
                TextField("What did you decide?", text: $decision)
                Button("Cancel", role: .cancel) {}
                Button("Resolve") {
                    m.edit(item.id) { current in
                        do { try current.resolveSample(request, text: decision) } catch {
                            m.error = error.localizedDescription
                        }
                    }
                }.disabled(decision.trimmed.isEmpty)
            } message: { _ in
                Text("The sample decision stays on this device.")
            }
        }
    }

    private func start(_ action: RequestAction, _ request: TrackedRequest) {
        dismiss()
        m.act(action, on: request, in: item)
    }
}
