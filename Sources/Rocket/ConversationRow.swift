import RocketCore
import SwiftUI

enum ConversationLayout: String, CaseIterable {
    case sender = "Sender first"
    case subject = "Subject first"
    case compact = "Compact"

    static let preference = "conversationLayout"
    static let previews = "showConversationPreviews"

    var titleFont: Font { .system(size: self == .compact ? 13 : 14, weight: .semibold) }
    var subtitleFont: Font { .system(size: self == .compact ? 12 : 13) }
    var avatarSize: CGFloat { self == .compact ? 32 : 44 }
}

struct ConversationLayoutMenu: View {
    @AppStorage(ConversationLayout.preference) private var layout: ConversationLayout = .sender
    @AppStorage(ConversationLayout.previews) private var showPreviews = true

    var body: some View {
        Picker("Layout", selection: $layout) {
            ForEach(ConversationLayout.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.menu)
        Toggle("Show Previews", isOn: $showPreviews)
    }
}

struct ConversationAvatar: View {
    let item: Item
    let name: String
    let size: CGFloat
    @ViewBuilder var body: some View {
        if item.source.agent {
            Mark(source: item.source, size: size * 0.6)
                .frame(width: size, height: size).background(Color.secondary.opacity(0.09), in: .circle)
        } else {
            // A private note at the end of a customer conversation does not change its identity.
            let sender = item.posts.last { !$0.mine && $0.author == item.sender && $0.mail != nil }
            ContactAvatar(
                name: name, email: sender?.mail?.from ?? item.avatarEmail,
                brandDomain: item.brandDomain(for: sender ?? item.posts.last),
                size: size
            )
            .overlay(alignment: .bottomTrailing) {
                if item.source != .gmail {
                    Mark(source: item.source, size: size < 32 ? 10 : 12).padding(2)
                        .background(Color.paper, in: .circle).offset(x: 3, y: 3)
                }
            }
        }
    }

}

struct PriorityButton: View {
    let m: Model
    let item: Item

    var body: some View {
        if let action = m.priorityAction(item) {
            Button(action.rawValue, systemImage: action.symbol) {
                m.correctPriority(item, to: action == .priority)
            }
            .help(action.rawValue + "  ⇧P")
        }
    }
}

extension Inbox {
    func mailboxAddress(for item: Item) -> String? {
        guard mailboxes.count > 1, item.source == .gmail, !item.sample,
            let account = item.mailAccount, !account.isEmpty
        else { return nil }
        return account
    }

    func mailboxLabel(for item: Item) -> String? {
        guard let account = mailboxAddress(for: item) else { return nil }
        guard let at = account.lastIndex(of: "@") else { return account }
        let suffix = account[at...].lowercased()
        let others = mailboxes.lazy.map(\.email).filter { $0 != account }
        guard others.contains(where: { $0.lowercased().hasSuffix(suffix) }) else { return String(suffix.dropFirst()) }
        // Two accounts at one provider are easier to tell apart by username.
        let name = String(account[..<at])
        return others.contains(where: { $0.hasPrefix(name + "@") }) ? account : name
    }
}

struct ConversationRow: View {
    let avatarsOnly: Bool
    let m: Model
    let item: Item
    let last: Post?
    let layout: ConversationLayout
    var previewOnly = false
    let showPreviews: Bool
    var hit: MessageMatch?
    @State private var hovering = false
    @Environment(\.revealMailboxes) private var revealMailboxes

    private var mailbox: String? { revealMailboxes ? m.db.mailboxLabel(for: item) : nil }
    private var showActions: Bool { hovering && !avatarsOnly && !previewOnly && hit == nil && mailbox == nil }

    private var compact: Bool { layout == .compact }
    private var expanded: Bool {
        !avatarsOnly && !compact && !previewOnly && hit == nil && m.route.page != .search
    }
    private static let actionWidth: CGFloat = 29

    private var date: Date { match?.date ?? last?.date ?? item.date }
    private var excerpt: String { Self.excerpt(item: item, last: last, team: m.db.team) }

    static func excerpt(item: Item, last: Post?, team: [Identity]) -> String {
        guard item.usesTimeline, let last else { return item.preview }
        let body = last.readableText.singleLine.fallback(
            last.mail?.visibleAttachments.map(\.name).joined(separator: ", ") ?? "")
        guard !body.isEmpty else { return "" }
        let conversation = Conversation(item: item, linked: [], team: team)
        if conversation.internalPost(last), !conversation.internalOnly {
            return "Team · " + (last.mine ? "You" : last.author) + ": " + body
        }
        if last.mine { return "You: " + body }
        return last.author == item.sender ? body : last.author + ": " + body
    }

    var subtitle: String {
        if let hit { return showPreviews ? hit.excerpt : "" }
        if let phrase = m.searchPhrase {
            // The index also covers metadata, drafts and terms spread across posts.
            // Don't present an unrelated message (or a private draft) as the hit.
            if let address = match?.mail?.from { return address }
            if layout == .subject { return sender }
            if let title = phrase.excerpt(in: item.title) { return title }
            if let subject = item.posts.lazy.compactMap(\.subject).compactMap({ phrase.excerpt(in: $0) }).first {
                return subject
            }
            return item.title
        }
        // Compact rows and the list before a search query still use the second line for the snippet.
        if !expanded && showPreviews && !previewOnly {
            let text = excerpt
            if !text.isEmpty { return layout == .subject ? sender + " · " + text : text }
        }
        return layout == .subject ? sender : item.title
    }

    var preview: String? {
        guard expanded && showPreviews else { return nil }
        let text = excerpt
        return text.isEmpty ? nil : text
    }

    private var hasSuggestion: Bool {
        if item.draftedBy != nil { return true }
        guard item.replyProposal != nil, m.db.replyDraft(for: item) == nil else { return false }
        return Conversation(item: item, linked: m.conversations.discussions[item.id] ?? [], team: m.db.team).suggestion
            != nil
    }

    private var selected: Bool {
        guard m.firstMessage == nil && m.newMessage == nil,
            (m.gmailSearch?.openingID ?? m.route.thread ?? m.selection) == item.id
        else { return false }
        guard let hit else { return true }
        return hit.id == (m.route.thread == item.id ? m.readerSearch?.current.id : m.matches(in: item).first?.id)
    }

    private var match: Post? { m.route.page == .search && hit == nil ? item.matchingSender(m.route.query) : nil }
    var sender: String {
        hit?.author ?? match?.author ?? (previewOnly ? item.sender : m.conversationName(for: item))
    }
    @ViewBuilder private func avatar(_ avatarSize: CGFloat) -> some View {
        if previewOnly {
            // No contact photo or brand lookup for undownloaded Gmail results.
            ContactAvatar(name: sender, size: avatarSize)
        } else if let hit {
            ContactAvatar(
                name: hit.author, email: m.related[item.id] == nil ? hit.post.mail?.from : nil, agent: hit.agent,
                size: avatarSize)
        } else if let match {
            ContactAvatar(name: sender, email: match.mail?.from, size: avatarSize)
        } else {
            ConversationAvatar(item: item, name: sender, size: avatarSize)
        }
    }

    var body: some View {
        let preview = self.preview
        Button {
            m.open(item.id, match: hit?.id)
        } label: {
            if avatarsOnly {
                avatar(44).sidebarAvatar(selected: selected, unread: item.unread)
                    .help(
                        [sender, item.title, m.db.mailboxAddress(for: item)].compactMap { $0 }.joined(separator: " · ")
                    )
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(
                        [sender, hit?.context, item.title, m.db.mailboxAddress(for: item)].compactMap { $0 }
                            .joined(separator: ", ")
                    )
                    .accessibilityValue(item.unread ? "Unread" : "")
            } else {
                ConversationRowLabel(
                    layout: layout, expanded: expanded, hasPreview: preview != nil, unread: item.unread
                ) {
                    avatar(layout.avatarSize).help(details)
                } content: {
                    if let hit {
                        matchContent(hit)
                    } else {
                        content(preview: preview)
                    }
                }.accessibilityHint(details)
            }
        }
        .buttonStyle(
            ConversationButtonStyle(selected: selected && !avatarsOnly, hovering: hovering, expanded: expanded)
        )
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            Button("Open") { m.open(item.id, match: hit?.id) }
            if !previewOnly {
                PriorityButton(m: m, item: item)
                if item.inInbox { Button(item.pinned == true ? "Unpin" : "Pin to Priority") { m.togglePin(item) } }
                Button(readLabel) { m.toggleRead(item) }
                Divider()
                MoveOptions(m: m, item: item)
            }
        }
        .overlay(alignment: .topTrailing) {
            if showActions {
                actions.padding(.top, 3).padding(.trailing, 6)
            }
        }
        .onHover { hovering = $0 }
    }

    private var details: String {
        if previewOnly {
            return [m.db.mailboxAddress(for: item), "Open from Gmail and keep in local search"]
                .compactMap { $0 }.joined(separator: "\n")
        }
        var lines = [item.source.rawValue, "Attention \(item.priority) of 4"]
        if hit == nil, match == nil, sender != item.sender { lines.append(item.sender) }
        if let account = m.db.mailboxAddress(for: item) { lines.append(account) }
        if let decision = item.decision {
            if decision.categorical == true {
                lines.append(decision.category.rawValue)
            } else {
                let confidence = decision.categoryConfidence.formatted(.percent.precision(.fractionLength(0)))
                lines.append("\(decision.category.rawValue) · \(confidence) confidence")
            }
        }
        if let tags = item.tags { lines.append(tags.joined(separator: ", ")) }
        if !item.reason.isEmpty { lines.append(item.reason) }
        if let reason = m.inboxFocus.assess(item, at: m.clock).reason { lines.append(reason) }
        return lines.joined(separator: "\n")
    }

    @ViewBuilder private var timestampOrMailbox: some View {
        if let mailbox {
            Text(verbatim: mailbox)
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: 105, alignment: .trailing).fixedSize()
                .help(item.mailAccount ?? mailbox)
        } else if showActions {
            // Keep the buttons outside the row button while reserving their space on the first line.
            let count = 2 + (canSnooze ? 1 : 0) + (m.priorityAction(item) == nil ? 0 : 1)
            Color.clear.frame(width: CGFloat(count) * Self.actionWidth, height: 1)
        } else {
            Text(age).font(hit == nil ? .system(size: 12) : .caption).fixedSize()
        }
    }

    private func matchContent(_ hit: MessageMatch) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(verbatim: hit.author).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                if hit.audience == .team || hit.audience == .privateNote {
                    Image(systemName: "lock.fill").font(.caption2).accessibilityHidden(true)
                }
                Spacer(minLength: 0)
                timestampOrMailbox.foregroundStyle(.secondary)
            }
            Text(hit.audience == .message ? item.source.rawValue : hit.context)
                .font(.callout.weight(.medium)).foregroundStyle(.secondary)
            if showPreviews {
                Text(subtitle, highlighting: m.searchPhrase)
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                    .lineLimit(2).multilineTextAlignment(.leading)
            }
        }
        .padding(.vertical, 7)
    }

    private func content(preview: String?) -> some View {
        let subtitle = self.subtitle
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(layout == .subject ? item.title : sender, highlighting: m.searchPhrase)
                    .font(layout.titleFont)
                if item.posts.contains(where: { $0.mail?.attachments.contains { $0.decoration != true } == true }) {
                    Image(systemName: "paperclip").accessibilityLabel("Has attachments")
                }
                if item.pinned == true { Image(systemName: "pin.fill").accessibilityLabel("Pinned") }
                if let tags = item.tags, !tags.isEmpty {
                    Image(systemName: "tag").accessibilityLabel(tags.joined(separator: ", "))
                }
                if hasSuggestion {
                    Image(systemName: "sparkles").accessibilityLabel("Suggested reply")
                } else if item.hasConversationDraft || !item.draft.isEmpty {
                    Image(systemName: "pencil").accessibilityLabel("Draft")
                }
                Spacer(minLength: 0)
                if previewOnly { Image(systemName: "cloud").accessibilityLabel("Gmail") }
                timestampOrMailbox.foregroundStyle(.secondary)
            }.font(.caption).lineLimit(1)
            if expanded {
                if !subtitle.isEmpty {
                    Text(verbatim: subtitle).font(.system(size: 13, weight: .medium))
                        .lineLimit(1).help(subtitle)
                }
                if let preview {
                    Text(verbatim: preview).font(.system(size: 13)).foregroundStyle(.primary.opacity(0.68)).lineLimit(1)
                }
            } else {
                Text(subtitle, highlighting: m.searchPhrase)
                    .font(layout.subtitleFont).foregroundStyle(.secondary)
                    .lineLimit(compact || !showPreviews ? 1 : 2)
                    .multilineTextAlignment(.leading)
                    .help(item.title)
            }
        }
    }

    private var readLabel: String { item.unread ? "Mark as Read" : "Mark as Unread" }
    private var canSnooze: Bool { item.inInbox || m.route.page.isMailSection || item.bucket == .later }

    private var actions: some View {
        HStack(spacing: 0) {
            if let choice = m.priorityAction(item) {
                action(choice.rawValue, key: "⇧P", icon: choice.symbol) {
                    m.correctPriority(item, to: choice == .priority)
                }
            }
            action(readLabel, key: "U", icon: item.unread ? "envelope.open" : "envelope") { m.toggleRead(item) }
            if canSnooze {
                SnoozeMenu(m: m, item: item)
                    .menuStyle(.borderlessButton).labelStyle(.iconOnly)
                    .font(.system(size: 12.5, weight: .medium)).frame(width: Self.actionWidth, height: 26)
            }
            if item.inInbox || m.route.page.isMailSection {
                action("Archive", key: "E", icon: "archivebox") { m.move(item, to: .closed) }
            } else {
                action("Move to Inbox", key: "I", icon: "tray") {
                    m.move(item, to: item.bucket.isFiltered ? .inbox : .needs)
                }
            }
        }.padding(2).glassEffect(.regular.interactive(), in: .capsule)
    }

    private func action(_ title: String, key: String, icon: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: icon).font(.system(size: 12.5, weight: .medium))
                .frame(width: Self.actionWidth, height: 26).contentShape(Rectangle())
        }.buttonStyle(.plain).help(title + "  " + key).accessibilityLabel(title)
    }

    private var age: String {
        if hit == nil, let date = item.wake {
            return date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
        }
        if m.route.page == .search {
            if previewOnly && date.timeIntervalSince1970 == 0 { return "" }
            if !Calendar.current.isDate(date, equalTo: m.clock, toGranularity: .year) {
                return date.formatted(.dateTime.month(.abbreviated).day().year())
            }
        }
        return Self.timestamp(date, now: m.clock)
    }

    static func timestamp(_ date: Date, now: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if now.timeIntervalSince(date) < 604800 { return date.formatted(.dateTime.weekday(.wide)) }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

extension View {
    func sidebarAvatar(selected: Bool, unread: Bool = false) -> some View {
        padding(5)
            .overlay { Circle().strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2) }
            .overlay(alignment: .topTrailing) {
                if unread { Circle().fill(.blue).frame(width: 10, height: 10) }
            }
            .frame(width: 64, height: 57).contentShape(.rect)
    }
}

struct ConversationRowLabel<Avatar: View, Content: View>: View {
    let layout: ConversationLayout
    let expanded: Bool
    let hasPreview: Bool
    var unread = false
    @ViewBuilder let avatar: () -> Avatar
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 0) {
            Circle().fill(unread ? Color.blue : Color.clear)
                .frame(width: 8, height: 8).accessibilityHidden(!unread).accessibilityLabel("Unread")
                .frame(width: 15)
            avatar()
            content().padding(.leading, 10)
        }.padding(.trailing, expanded ? 11 : 10)
            .frame(minHeight: layout == .compact ? 55 : (hasPreview ? 76 : 66))
            .contentShape(.rect)
    }
}

struct ConversationButtonStyle: ButtonStyle {
    let selected: Bool
    let hovering: Bool
    let expanded: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var opaque

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: expanded ? 14 : 8, style: .continuous)
        let light = scheme == .light
        let selection = opaque ? Color.highlight : .white.opacity(light ? 0.86 : 0.16)
        let hover = Color.white.opacity(light ? 0.46 : 0.08)
        configuration.label
            .background {
                if selected {
                    shape.fill(selection)
                        .shadow(color: .black.opacity(light ? 0.10 : 0), radius: 3, y: 1.5)
                        .overlay {
                            shape.strokeBorder(
                                contrast == .increased ? Color.primary : .white.opacity(light ? 0.58 : 0.1))
                        }
                } else if hovering {
                    shape.fill(hover)
                }
            }
            .overlay { if configuration.isPressed { shape.fill(.primary.opacity(0.09)) } }
    }
}

/// Keep one conversation in the paginated list and in J/K navigation. Within
/// that group every matching message has its own button and scroll identity.
struct SearchResultGroup: View {
    struct Target: Hashable {
        let thread: String
        let match: MessageMatch.ID
    }

    let m: Model
    let item: Item
    let compact: Bool
    let layout: ConversationLayout
    let showPreviews: Bool

    var body: some View {
        let hits = m.matches(in: item)
        if hits.isEmpty {
            ConversationRow(
                avatarsOnly: compact, m: m, item: item, last: m.conversations.latest(in: item), layout: layout,
                showPreviews: showPreviews)
        } else {
            if !compact {
                HStack(spacing: 4) {
                    Text(item.title, highlighting: m.searchPhrase).lineLimit(1).help(item.title)
                    if m.related[item.id] != nil {
                        Text("· Related").fixedSize().help("Similar meaning on this Mac")
                    } else {
                        Text(hits.count == 1 ? "· 1 match" : "· \(hits.count) matches").fixedSize()
                    }
                }.font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 4)
            }
            ForEach(hits) { hit in
                ConversationRow(
                    avatarsOnly: compact, m: m, item: item, last: hit.post, layout: layout,
                    showPreviews: showPreviews, hit: hit
                ).id(Target(thread: item.id, match: hit.id))
            }
        }
    }
}
