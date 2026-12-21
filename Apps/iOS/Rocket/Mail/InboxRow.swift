import RocketCore
import SwiftUI

struct InboxRow: View {
    let m: Model
    let item: Item
    let hit: MessageMatch?
    let preview: Bool
    @AppStorage("showPreviews") private var previews = true
    @AppStorage("compactRows") private var compact = false
    @Environment(\.dynamicTypeSize) private var type

    private var latest: Post? { hit?.post ?? m.conversations.latest(in: item) }
    private var name: String { hit?.author ?? m.conversationName(for: item) }
    private var sender: String? {
        if let hit { return hit.post.mail?.from }
        return item.posts.last { !$0.mine && $0.author == item.sender && $0.mail != nil }?.mail?.from
            ?? item.avatarEmail
    }
    private var timestamp: String {
        if hit == nil, let wake = item.wake { return wake.formatted(.dateTime.month().day().hour().minute()) }
        let date = latest?.date ?? item.date
        if preview && date.timeIntervalSince1970 == 0 { return "" }
        if Calendar.current.isDate(date, inSameDayAs: m.clock) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        if Calendar.current.isDate(date, equalTo: m.clock, toGranularity: .year) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(date: .numeric, time: .omitted)
    }

    var body: some View {
        let diameter: CGFloat = compact ? 37 : hit == nil ? 50 : 43
        HStack(alignment: hit == nil ? .center : .top, spacing: 11) {
            HStack(spacing: 5) {
                Circle().fill(item.unread && hit == nil ? Color.accentColor : .clear).frame(width: 9, height: 9)
                    .accessibilityHidden(true)
                ContactAvatar(
                    name: name, email: hit?.audience == .privateNote ? nil : sender,
                    agent: hit?.agent == true, size: diameter)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(name, highlighting: m.searchPhrase).font(compact ? .body.weight(.semibold) : .headline)
                        .lineLimit(type.isAccessibilitySize ? 2 : 1)
                    if hit == nil { indicators }
                    Spacer(minLength: 0)
                    if m.gmailSearch?.openingID == item.id {
                        ProgressView().controlSize(.small)
                    } else if !type.isAccessibilitySize {
                        Text(timestamp).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                            .minimumScaleFactor(0.76).layoutPriority(1)
                    }
                }
                subject
                if let hit {
                    Text(hit.excerpt, highlighting: m.searchPhrase)
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                } else if previews && !compact {
                    Text(item.excerpt(last: latest, team: m.db.team), highlighting: m.searchPhrase)
                        .foregroundStyle(.secondary).font(.subheadline).lineLimit(type.isAccessibilitySize ? 3 : 1)
                }
                if type.isAccessibilitySize { Text(timestamp).font(.footnote).foregroundStyle(.secondary) }
                if item.sample && !m.db.mailboxes.isEmpty {
                    Label("Sample", systemImage: "tray.full").font(.caption).foregroundStyle(.secondary)
                } else if m.db.mailboxes.count > 1, m.route.filters.mailAccount == nil, let account = item.mailAccount {
                    Text(verbatim: account).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .padding(.vertical, compact ? 9 : 13)
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 9 + 5 + diameter + 11 }
        .accessibilityElement(children: .combine)
        .accessibilityValue(item.unread ? "Unread" : "Read")
    }

    @ViewBuilder private var indicators: some View {
        Group {
            if item.posts.contains(where: { $0.mail?.visibleAttachments.isEmpty == false }) {
                Image(systemName: "paperclip").accessibilityLabel("Has attachments")
            }
            if item.pinned == true { Image(systemName: "pin.fill").accessibilityLabel("Pinned") }
            if item.replyProposal != nil {
                Image(systemName: "sparkles").foregroundStyle(.tint).accessibilityLabel("Suggested reply")
            } else if item.hasConversationDraft || !item.draft.isEmpty {
                Image(systemName: "pencil").accessibilityLabel("Draft")
            }
            if preview { Image(systemName: "cloud").accessibilityLabel("Gmail") }
        }.font(.caption).foregroundStyle(.secondary)
    }

    private var subject: some View {
        HStack(spacing: 5) {
            if let hit, hit.audience == .team || hit.audience == .privateNote {
                Image(systemName: "lock.fill").font(.caption2)
                Text(hit.context + " · " + item.title, highlighting: m.searchPhrase)
            } else {
                Text(item.title.fallback("(No subject)"), highlighting: m.searchPhrase)
            }
        }
        .font(.subheadline.weight(.medium)).lineLimit(type.isAccessibilitySize ? 3 : 1)
        .foregroundStyle(hit?.audience == .team ? Color.teamGreen : hit?.audience == .privateNote ? .purple : .primary)
    }
}

struct GmailSearchRows: View {
    let m: Model

    var body: some View {
        Group {
            if m.hasMore {
                Button("More results") { m.searchLimit += 100 }
            }
            if let search = m.gmailSearch {
                if search.loading != nil {
                    ProgressView("Searching Gmail…")
                } else if search.hasMore {
                    Button("More from Gmail") { search.load(in: m) }
                }
                if !search.failures.isEmpty {
                    ForEach(search.query.accounts) { connection in
                        if let reason = search.failures[connection] {
                            Text(reason).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    Button("Try Gmail again") { search.load(in: m, retry: true) }.disabled(search.loading != nil)
                }
                if let issue = search.openError { Text(issue).foregroundStyle(.secondary) }
            } else if let query = m.gmailQuery() {
                Button {
                    m.searchGmail(query)
                } label: {
                    Label("Search Gmail for “\(query.text)”", systemImage: "cloud").lineLimit(2)
                }
            }
        }
        .listRowBackground(Color.clear)
    }
}

struct MailDraftRows: View {
    let m: Model
    @State private var discard: MailDraft?
    @State private var review: MailDraft?

    var body: some View {
        ForEach(m.visibleDrafts) { draft in
            let busy = m.delivery?.draftID == draft.id
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    if let root = draft.intent?.root { m.open(root) } else { m.composing = draft }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: draft.attempted == nil ? "doc.text" : "exclamationmark.triangle")
                            .font(.title2).foregroundStyle(.secondary).frame(width: 40)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: draft.to.trimmed.fallback("New message")).font(.headline).lineLimit(1)
                            Text(verbatim: draft.conversationSubject.fallback("(No subject)")).lineLimit(1)
                            Text(verbatim: draft.text.singleLine).font(.subheadline).foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if busy { ProgressView() }
                    }.contentShape(.rect)
                }.disabled(busy || draft.attempted != nil).buttonStyle(.plain)
                if draft.attempted != nil && !busy {
                    Text("Delivery unconfirmed. Check Sent before trying again.").font(.footnote)
                    HStack {
                        Button("Check Sent") { m.checkSent(draft) }
                        if draft.missingFromSentAt != nil && draft.accepted == nil {
                            Button("Review again") { review = draft }
                        }
                    }.buttonStyle(.bordered)
                }
            }
            .padding(.vertical, 6).listRowBackground(Color.clear)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button("Discard", systemImage: "trash", role: .destructive) { discard = draft }.disabled(busy)
            }
        }
        .alert(
            "Discard draft?",
            isPresented: Binding(
                get: { discard != nil }, set: { if !$0 { discard = nil } }), presenting: discard
        ) { draft in
            Button("Discard", role: .destructive) { m.discardDraft(draft) }
            Button("Cancel", role: .cancel) {}
        }
        .alert(
            "Review this message again?",
            isPresented: Binding(
                get: { review != nil }, set: { if !$0 { review = nil } }), presenting: review
        ) { draft in
            Button("Review again") { m.reviewAgain(draft) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Gmail may still deliver the first copy. Sending again could create a duplicate.")
        }
    }
}
