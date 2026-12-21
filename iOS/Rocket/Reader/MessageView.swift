import RocketCore
import SwiftUI

struct MessageView: View {
    let m: Model
    let thread: Conversation
    let entry: ReaderEntry
    let reader: ScrollViewProxy
    let next: ReaderEntry?
    let outgoing: OutgoingMessage?
    let reply: (Audience) -> Void
    @State private var original = false
    @State private var addresses = false

    private var post: Post { entry.post }
    private var team: Bool {
        entry.kind == .outgoing ? outgoing?.message.intent?.audience == .team : thread.internalPost(post)
    }
    private var author: String {
        if post.mine { return "You" }
        if entry.kind == .note { return post.author }
        return thread.contact(post)?.name ?? post.author
    }
    private var audience: Audience? {
        if entry.kind == .outgoing || entry.kind == .note { return nil }
        if team { return .team }
        let mode: Audience = post.mine ? .followUp(postID: post.id) : .customer(postID: post.id)
        return thread.recipients(for: mode) == nil ? nil : mode
    }
    private var files: [MailAttachment] {
        (post.mail?.visibleAttachments ?? []).map {
            MailAttachment(
                account: thread.account, message: post.id, part: $0,
                connection: thread.item.sample ? nil : m.db.mailbox(for: thread.account)?.id)
        }
    }
    private var message: AttributedString {
        MailTypography.readingCopy(
            post.readableText, of: post, mentions: Set(thread.members.map(\.handle)),
            bubble: thread.internalOnly, search: m.searchPhrase)
    }

    @ViewBuilder private func text(_ copy: AttributedString) -> some View {
        if let search = m.readerSearch, search.current.id == entry.id {
            MatchedText(copy: copy, search: search, reader: reader)
        } else {
            Text(copy)
        }
    }

    var body: some View {
        let forward = team && entry.messageIndex != nil ? TeamForward(post, search: m.searchPhrase) : nil
        Group {
            if entry.kind == .note {
                privateNote
            } else if thread.internalOnly && team {
                bubble(forward)
            } else {
                email(forward)
            }
        }
        .contextMenu {
            if let audience {
                Button(team ? "Discuss with Team" : "Reply", systemImage: "arrowshape.turn.up.left") {
                    reply(audience)
                }
            }
            if !post.text.isEmpty {
                Button("Copy text", systemImage: "doc.on.doc") { UIPasteboard.general.string = post.text }
            }
            if post.mail != nil {
                Button("Show addresses", systemImage: "person.text.rectangle") { addresses = true }
                if post.readableText != post.messageText {
                    Button("Show original", systemImage: "text.alignleft") { original = true }
                }
            }
        }
        .sheet(isPresented: $addresses) {
            if let mail = post.mail { EnvelopeDetails(mail: mail, date: post.date) }
        }
        .sheet(isPresented: $original) { ExpandedMail(post: post, messages: []) }
    }

    private var privateNote: some View {
        HStack(alignment: .top, spacing: 10) {
            ContactAvatar(name: author, agent: author == "Rocket", size: 30)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Text(author).fontWeight(.semibold)
                    Label("Only you", systemImage: "lock.fill")
                    Spacer()
                    Text(post.date, style: .time)
                }.font(.caption).foregroundStyle(.secondary)
                let note = AttributedString(post.text)
                text(m.searchPhrase?.highlighted(note) ?? note).font(.subheadline).textSelection(.enabled)
            }
        }.padding(.vertical, 6)
    }

    private func bubble(_ forward: TeamForward?) -> some View {
        let grouped = next.map { $0.kind != .note && thread.groups(post, with: $0.post) } ?? false
        return HStack(alignment: .bottom, spacing: 9) {
            if post.mine {
                Spacer(minLength: 52)
            } else {
                ContactAvatar(name: author, email: post.mail?.from, size: 32)
                    .opacity(grouped ? 0 : 1)
            }
            VStack(alignment: post.mine ? .trailing : .leading, spacing: 5) {
                if case .exchange(let messages) = forward {
                    ForwardPreview(author: author, post: post, messages: messages)
                }
                if !post.mine {
                    HStack(spacing: 6) {
                        Text(author).fontWeight(.medium)
                        Text(post.date, style: .time)
                    }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10)
                }
                let copy = message
                if !copy.characters.isEmpty {
                    text(copy)
                        .textSelection(.enabled)
                        .foregroundStyle(post.mine ? Color.white : .primary)
                        .padding(BubbleShape.padding)
                        .background(
                            post.mine ? Color.paired(0x0877EC, 0x006DE4) : Color.paired(0xEDEDF0, 0x2A2A2D),
                            in: BubbleShape(mine: post.mine, tail: files.isEmpty && !grouped))
                }
                attachments
                disclosure(forward)
                if post.mine && !grouped {
                    Text(post.date, style: .time).font(.caption).foregroundStyle(.secondary)
                        .padding(.trailing, 6)
                }
            }
            .frame(maxWidth: 480, alignment: post.mine ? .trailing : .leading)
            if !post.mine { Spacer(minLength: 34) }
        }
    }

    private func email(_ forward: TeamForward?) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if team {
                Label {
                    Text("\(Text("Team only").fontWeight(.semibold))  \(teamNames)")
                } icon: {
                    Image(systemName: "lock.fill")
                }
                .font(.footnote).foregroundStyle(Color.teamGreen)
            }
            HStack(spacing: 9) {
                ContactAvatar(name: author, email: post.mail?.from, size: 31)
                Button {
                    addresses = true
                } label: {
                    HStack(spacing: 6) {
                        Text(author).font(.subheadline.weight(.semibold)).lineLimit(2)
                        if !team {
                            Text(addressLabel).font(.footnote).lineLimit(1).foregroundStyle(.tint)
                            Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.tint)
                        }
                    }.frame(minHeight: 40)
                }
                .buttonStyle(.plain).accessibilityHint("Show addresses")
                Spacer(minLength: 0)
                Text(post.date, style: .time).font(.caption).foregroundStyle(.secondary)
                if let audience {
                    Button {
                        reply(audience)
                    } label: {
                        Image(systemName: "arrowshape.turn.up.left")
                            .frame(width: 40, height: 44).contentShape(.rect)
                    }
                    .accessibilityLabel(team ? "Discuss with Team" : "Reply to \(author)")
                    .foregroundStyle(team ? Color.teamGreen : .secondary)
                }
            }
            if case .exchange(let messages) = forward {
                ForwardPreview(author: author, post: post, messages: messages)
            }
            let copy = message
            if !copy.characters.isEmpty { text(copy).textSelection(.enabled).lineSpacing(2) }
            attachments
            disclosure(forward)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(team ? 14 : 5)
        .background(team ? Color.teamGreen.opacity(0.075) : Color.clear, in: .rect(cornerRadius: 20))
        .overlay {
            if team { RoundedRectangle(cornerRadius: 20).stroke(Color.teamGreen.opacity(0.2)) }
        }
    }

    @ViewBuilder private func disclosure(_ forward: TeamForward?) -> some View {
        if case .original = forward {
            Button("Show forwarded message", systemImage: "arrowshape.turn.up.right") { original = true }
                .font(.subheadline).frame(minHeight: 44)
        } else if forward == nil && post.readableText != post.messageText {
            Button("Show original") { original = true }
                .font(.subheadline).foregroundStyle(.secondary).frame(minHeight: 44)
        }
    }

    private var addressLabel: String {
        guard let mail = post.mail, !mail.to.isEmpty else { return "Addresses" }
        let first = mail.to[0] == thread.account ? "you" : mail.to[0]
        let copies = mail.cc.count + mail.to.count - 1
        return "to " + first + (copies > 0 ? " +\(copies)" : "")
    }

    private var teamNames: String {
        guard let mail = post.mail else { return "" }
        let people = Set([mail.from] + mail.to + mail.cc).subtracting([thread.account])
        return thread.members.filter { people.contains($0.email) }.map(\.name).joined(separator: ", ")
    }

    @ViewBuilder private var attachments: some View {
        ForEach(files) { file in
            AttachmentPreview(store: m.attachments, file: file)
        }
    }
}

private struct EnvelopeDetails: View {
    let mail: Envelope
    let date: Date
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                LabeledContent("From", value: mail.from)
                if mail.replyTo != [mail.from] {
                    LabeledContent("Reply to", value: mail.replyTo.joined(separator: ", "))
                }
                LabeledContent("To", value: mail.to.joined(separator: ", "))
                if !mail.cc.isEmpty { LabeledContent("Cc", value: mail.cc.joined(separator: ", ")) }
                LabeledContent("Date", value: date.formatted())
                if mail.uncertainAudience == true {
                    Label(
                        "Rocket couldn’t verify all recipients. Check the original message in Gmail.",
                        systemImage: "exclamationmark.triangle")
                }
            }.textSelection(.enabled)
                .navigationTitle("Message details").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Close", systemImage: "xmark") { dismiss() }
                    }
                }
        }.presentationDetents([.medium, .large])
    }
}
