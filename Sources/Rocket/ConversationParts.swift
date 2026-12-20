import RocketCore
import SwiftUI

private let teamInk = Color.paired(0x136948, 0x75dbb3)

extension View {
    fileprivate func discussionCard(_ enabled: Bool = true) -> some View {
        padding(enabled ? 14 : 0)
            .background {
                if enabled {
                    RoundedRectangle(cornerRadius: 16)
                        .fill(teamInk.opacity(0.065))
                        .strokeBorder(teamInk.opacity(0.18))
                }
            }
    }
}

struct EmailMessage: View {
    let m: Model
    let item: Item
    let post: Post
    let canReply: Bool
    let changedAudience: Bool
    let directWorkNote: Bool
    let forward: ForwardDisclosure?
    let mentions: Set<String>
    var outgoingDetails: OutgoingDetails?
    let reply: () -> Void
    private var details: Bool { m.messageDetailsID == post.id }
    @State private var original = false
    @State private var expanded = false

    private var name: String {
        if post.mine { return "You" }
        return m.photos.name(post.mail?.from) ?? post.author
    }

    private func recipient(_ address: String) -> String {
        if address == item.mailAccount { return "you" }
        if let contact = m.photos.name(address) ?? m.db.team.first(where: { $0.email == address })?.name {
            return contact
        }
        if let sender = item.posts.first(where: { $0.mail?.from == address && !$0.mine && !$0.author.contains("@") }) {
            return sender.author
        }
        return address
    }

    private func recipients(_ mail: Envelope) -> String {
        let addresses = mail.to + mail.cc
        guard !addresses.isEmpty else { return "Recipients" }
        let names = addresses.prefix(2).map(recipient)
        let extra = addresses.count > 2 ? " +\(addresses.count - 2)" : ""
        return "to " + names.joined(separator: ", ") + extra
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ContactAvatar(
                name: post.mine ? m.photos.name(item.mailAccount) ?? item.mailAccount ?? name : name,
                email: post.mine ? item.mailAccount : post.mail?.from, brandDomain: item.brandDomain(for: post),
                size: 32)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text(name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        .help(post.mail?.from ?? name).layoutPriority(1)
                    if let mail = post.mail { audience(mail) }
                    Spacer(minLength: 0)
                    Text(post.date, style: .time).font(.callout).foregroundStyle(.secondary).fixedSize()
                        .help(post.date.formatted(date: .long, time: .shortened))
                    if canReply { replyButton }
                }.frame(minHeight: 26)
                if let forward {
                    if !forward.introduction.isEmpty {
                        MessageBody(post: post, mentions: mentions, content: .forwardSection(forward.introduction))
                            .equatable()
                    }
                    Button {
                        expanded.toggle()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrowshape.turn.up.right")
                            Text(expanded ? "Hide forwarded message" : "Show forwarded message")
                            if !forward.repeatedParts.isEmpty {
                                Image(systemName: "paperclip")
                                Text("\(forward.repeatedParts.count)")
                            }
                            Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
                        }.font(.callout).foregroundStyle(.secondary).contentShape(.rect)
                    }.buttonStyle(.plain).help("Show or hide the forwarded email and its attachments")
                        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                    if expanded {
                        MessageBody(
                            post: post, mentions: mentions, content: .forwardSection(String(forward.quotedText))
                        )
                        .equatable()
                    }
                } else {
                    MessageBody(post: post, mentions: mentions, content: .includingForward)
                        .equatable().sendDestination(post)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let outgoingDetails {
                    outgoingDetails
                } else if let mail = post.mail, !mail.attachments.isEmpty {
                    MailAttachments(
                        m: m, account: item.mailAccount ?? "", mail: mail, post: post.id,
                        repeatedParts: expanded ? [] : forward?.repeatedParts ?? [])
                }
            }
        }.discussionCard(directWorkNote)
            .sheet(isPresented: $original) { OriginalMessage(post: post) }
    }

    private func audience(_ mail: Envelope) -> some View {
        let label = directWorkNote ? "Direct to you" : recipients(mail)
        let color = directWorkNote ? teamInk : details || changedAudience ? Color.letterBlue : Color.secondary
        let weight: Font.Weight = changedAudience ? .medium : .regular
        let presented = Binding(
            get: { details },
            set: { show in
                if show { m.messageDetailsID = post.id } else if details { m.messageDetailsID = nil }
            })
        return Button {
            presented.wrappedValue.toggle()
        } label: {
            HStack(spacing: 4) {
                if directWorkNote {
                    Image(systemName: "person.fill")
                } else if changedAudience {
                    Image(systemName: "person.2")
                }
                Text(label).lineLimit(1).truncationMode(.tail)
                Image(systemName: details ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .medium))
            }
            .font(.callout.weight(directWorkNote ? .semibold : weight))
            .foregroundStyle(color)
            .frame(minHeight: 24).contentShape(.rect)
            .background {
                if details {
                    Capsule().fill(color.opacity(0.10))
                        .padding(.horizontal, -5).padding(.vertical, 1)
                }
            }
        }.buttonStyle(.plain)
            .help("Email details and original message\n" + (mail.to + mail.cc).joined(separator: ", "))
            .accessibilityLabel((changedAudience ? "Recipients changed, " : "") + label)
            .accessibilityValue(details ? "Expanded" : "Collapsed")
            .accessibilityHint("Show email details and original message")
            .popover(isPresented: presented) { messageDetails(mail) }
            .onDisappear { if details { m.messageDetailsID = nil } }
    }

    private func messageDetails(_ mail: Envelope) -> some View {
        let info = MailAttachments(m: m, account: item.mailAccount ?? "", mail: mail, post: post.id, details: true)
        return VStack(alignment: .leading, spacing: 1) {
            ViewThatFits(in: .vertical) {
                info.fixedSize(horizontal: false, vertical: true)
                ScrollView { info.frame(maxWidth: .infinity, alignment: .leading) }
            }
            .frame(maxHeight: 260).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10).padding(.top, 8)
            Divider().padding(.horizontal, 8).padding(.vertical, 5)
            detailAction("Show Original", icon: "doc.plaintext") { original = true }
                .help("Show the full message, including the signature and quoted replies")
            detailAction("Copy Full Message", icon: "doc.on.doc") { post.copyFullMessage() }
        }
        .padding(6)
        .frame(width: mail.attachments.isEmpty ? 280 : 360)
    }

    private func detailAction(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button {
            m.messageDetailsID = nil
            action()
        } label: {
            Label(title, systemImage: icon)
                .frame(maxWidth: .infinity, minHeight: 29, alignment: .leading)
                .padding(.horizontal, 10)
        }.buttonStyle(Hover())
    }

    private var replyButton: some View {
        let draft = item.hasDraft(for: .customer(postID: post.id))
        let title = draft ? "Edit reply to \(name)" : "Reply to \(name)"
        return Button(action: reply) {
            Image(systemName: draft ? "pencil" : "arrowshape.turn.up.left")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(draft ? Color.letterBlue : Color.secondary)
                .frame(width: 26, height: 26)
        }
        .buttonStyle(Hover()).help(title).accessibilityLabel(title).accessibilityValue(post.mail?.from ?? name)
    }
}

/// Keep private messages in their real positions and retain the audience of each post.
struct TeamMessage: View {
    let m: Model
    let c: Conversation
    let post: Post
    let outgoingDetails: OutgoingDetails?
    let reply: () -> Void

    private var audience: String {
        guard let mail = post.mail else { return "" }
        let participants = Set(mail.to + mail.cc + [mail.from]).subtracting([c.account])
        return participants.sorted().map { address in
            c.members.first { $0.email == address }?.name ?? address
        }.joined(separator: ", ")
    }

    var body: some View {
        let name = post.mine ? "You" : c.contact(post)?.name ?? post.author
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Label("Team only", systemImage: "lock.fill").fontWeight(.semibold).fixedSize()
                Text(verbatim: audience).lineLimit(1).help(audience)
                Spacer()
                Button("Reply to team", systemImage: "arrowshape.turn.up.left", action: reply)
                    .buttonStyle(.plain).labelStyle(.iconOnly).help("Reply to team")
            }.font(.callout).foregroundStyle(teamInk)
            HStack(alignment: .top, spacing: 10) {
                ContactAvatar(name: name, email: post.mail?.from, agent: c.contact(post)?.kind == .agent, size: 30)
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(verbatim: name).fontWeight(.semibold)
                        Text(post.date, style: .time).foregroundStyle(.secondary)
                    }.font(.callout)
                    MessageBody(post: post, mentions: Mention.sentHandles(in: post, people: c.members)).equatable()
                        .sendDestination(post)
                    if let outgoingDetails {
                        outgoingDetails
                    } else if let mail = post.mail, !mail.attachments.isEmpty {
                        MailAttachments(m: m, account: c.account, mail: mail, post: post.id)
                    }
                }
            }
        }.discussionCard()
    }
}

struct AgentNote: View {
    let note: Post
    var current: MessageMatch.ID?
    @Environment(\.messageSearch) private var phrase
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "sparkles").foregroundStyle(.white)
                .frame(width: 30, height: 30).background(Color.indigo.gradient, in: .circle)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Text(verbatim: note.author).fontWeight(.medium)
                    Label("Only you", systemImage: "lock.fill")
                    Text(note.date, style: .time)
                }.font(.callout).foregroundStyle(.secondary)
                Text(note.text, highlighting: phrase).textSelection(.enabled)
            }
            Spacer()
        }.padding(.vertical, 8)
            .searchTarget(.note(note.id), current: current)
    }
}
