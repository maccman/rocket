import AppKit
import RocketCore
import SwiftUI

extension Color {
    static let letterBlue = Color(nsColor: .systemBlue)
    static let discussionInk = Color(nsColor: .systemOrange)
}

struct ConversationView: View {
    let m: Model
    let item: Item
    @State private var replyTarget: Audience?
    @State private var expanded = false
    @State private var history: ReaderHistory?
    @State private var showingEarlier = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var conversation: Conversation {
        Conversation(item: item, linked: m.conversations.discussions[item.id] ?? [], team: m.db.team)
    }

    var body: some View {
        let conversation = self.conversation
        timeline(conversation)
            .toolbar {
                ToolbarItemGroup(placement: .automatic) {
                    PriorityButton(m: m, item: item)
                    SnoozeMenu(m: m, item: item).imageScale(.large).fontWeight(.medium)
                    Button(
                        item.bucket == .closed ? "Reopen" : "Archive",
                        systemImage: item.bucket == .closed ? "arrow.uturn.backward" : "archivebox"
                    ) {
                        m.move(item, to: item.bucket == .closed ? .needs : .closed)
                    }.help(item.bucket == .closed ? "Reopen  E" : "Archive in Rocket  E")
                    Menu {
                        Button(item.unread ? "Mark as Read" : "Mark as Unread") { m.toggleRead(item) }
                        if let reason = m.inboxFocus.assess(item, at: m.clock).reason {
                            Text(reason)
                        }
                        if item.inInbox {
                            Button(item.pinned == true ? "Unpin" : "Pin to Priority") { m.togglePin(item) }
                        }
                        if !item.sample {
                            if conversation.forwardableEmail != nil {
                                Button("Forward Latest Email…") { m.forwardEmail(item) }
                            }
                            let saved = m.db.replyDraft(for: item)
                            if saved == nil || saved?.id != m.posting {
                                Button(saved == nil ? "Open Full Email Editor…" : "Continue Saved Email…") {
                                    m.compose(reply: item)
                                }
                            }
                            if case .gmail(let thread, _, _, _) = item.destination {
                                Menu("Gmail Read Status") {
                                    Button("Mark Read in Gmail") { m.markMail(item, thread: thread, read: true) }
                                    Button("Mark Unread in Gmail") { m.markMail(item, thread: thread, read: false) }
                                }
                            }
                            if let link = item.link { Link("Open in Gmail", destination: link) }
                        }
                        Divider()
                        Menu("Move") { MoveOptions(m: m, item: item) }
                    } label: {
                        Label("More actions", systemImage: "ellipsis")
                    }.menuIndicator(.hidden).imageScale(.large).help("More actions")
                        .accessibilityLabel("More actions")

                }
            }
    }

    private func timeline(_ c: Conversation) -> some View {
        let posts = c.posts
        let searching = m.route.page == .search || !m.route.query.isEmpty
        let window =
            history
            ?? ReaderHistory(
                posts: posts, unread: m.unreadRange(for: item)?.first,
                showAll: searching || item.hasConversationDraft)
        let outgoing = m.outgoing(in: item)
        let entries = c.readerEntries(outgoing: outgoing?.post)
        let earlier = searching ? 0 : window.earlier(in: entries)
        let start = showingEarlier ? 0 : earlier
        return VStack(spacing: 0) {
            ReaderBar(m: m, conversation: c, earlier: earlier, showingEarlier: $showingEarlier)
            messages(
                c, entries: entries, outgoing: outgoing, start: start,
                messageStart: start == 0 ? 0 : window.earlier(in: posts), searching: searching)
        }
        .onAppear { history = window }
    }

    private func messages(
        _ c: Conversation, entries: [ReaderEntry], outgoing: OutgoingMessage?, start: Int, messageStart: Int,
        searching: Bool
    ) -> some View {
        let search = m.readerSearch
        let current = search?.current.id
        let sender = m.searchPhrase.flatMap { item.matchingSender($0.text) }
        let unread = m.unreadRange(for: item)
        let reply = UnreadReply(m, in: c)
        let details = outgoing.flatMap(OutgoingDetails.init)
        let directNotes = c.directWorkNoteIDs
        return ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 1).id("beginning")
                    if !item.requests.isEmpty {
                        DisclosureGroup(isExpanded: $expanded) {
                            ThreadRequests(m: m, item: item, requests: item.requests)
                        } label: {
                            Label(summary, systemImage: "checklist").font(.callout.weight(.medium))
                        }.padding(.horizontal, 12).padding(.vertical, 8).background(
                            Color.shell, in: .rect(cornerRadius: 9))
                    }
                    ForEach(entries.enumerated().dropFirst(start), id: \.element.id) { i, entry in
                        let post = entry.post
                        let preview = entry.kind == .outgoing
                        let previous = i == start ? nil : entries[i - 1]
                        let team = c.internalPost(post)
                        let forward = team && !preview ? TeamForward(post, search: search?.phrase) : nil
                        let direct = directNotes.contains(post.id)
                        let newDay =
                            previous.map { !Calendar.current.isDate($0.post.date, inSameDayAs: post.date) } ?? true
                        if newDay {
                            HStack(spacing: 12) {
                                line
                                Text(day(post.date)).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                    .fixedSize()
                                line
                            }.padding(.top, i == start ? 6 : 24)
                        } else if let previous, entry.kind != .note, previous.kind != .note,
                            !team && !direct && !c.internalPost(previous.post)
                                && !directNotes.contains(previous.post.id)
                        {
                            line.padding(.leading, 44).padding(.top, 20)
                        }
                        if entry.messageIndex != nil && unread?.first == post.id { UnreadDivider() }
                        if entry.kind == .note {
                            AgentNote(note: post, current: current)
                                .padding(.top, newDay || previous?.kind == .note ? 0 : 20)
                        } else if team && !c.internalOnly {
                            TeamMessage(
                                m: m, c: c, post: post, forward: forward, outgoingDetails: preview ? details : nil
                            ) {
                                replyTarget = .team
                            }.readerPost(post.id, current: current, unread: reply)
                                .padding(.top, 12)
                                .transition(preview ? .outgoingMessage : .identity)
                        } else if team {
                            let person = c.contact(post)
                            let first =
                                i == start || unread?.first == post.id || !c.groups(entries[i - 1].post, with: post)
                            let last =
                                i + 1 == entries.count || unread?.first == entries[i + 1].post.id
                                || !c.groups(post, with: entries[i + 1].post)
                            ChatBubble(
                                post: post, name: person?.name ?? post.author, agent: person?.kind == .agent,
                                brandDomain: item.brandDomain(for: post), first: first, last: last,
                                mentions: Mention.sentHandles(in: post, people: c.members),
                                outgoingDetails: preview ? details : nil
                            )
                            .modifier(
                                TeamForwardReader(
                                    post: post, name: person?.name ?? post.author, forward: forward, chat: true)
                            )
                            .readerPost(post.id, current: current, unread: reply)
                            .padding(.top, first ? 16 : 3)
                            .transition(preview ? .outgoingMessage : .identity)
                            if !preview, let mail = post.mail, !mail.attachments.isEmpty {
                                MailAttachments(m: m, account: item.mailAccount ?? "", mail: mail, post: post.id)
                                    .padding(.leading, 40)
                            }
                        } else {
                            let target = Audience.customer(postID: post.id)
                            EmailMessage(
                                m: m, item: item, post: post,
                                canReply: outgoing?.message.intent?.audience != target
                                    && c.customer(for: target) != nil,
                                changedAudience: entry.messageIndex.map { c.audienceChanged(at: $0) } ?? false,
                                directWorkNote: direct,
                                forward: searching
                                    ? nil
                                    : entry.messageIndex.flatMap {
                                        c.forwardDisclosure(at: $0, startingAt: messageStart)
                                    },
                                mentions: Mention.sentHandles(
                                    in: post, people: item.sample ? Samples.members : m.db.people,
                                    teamCopies: preview ? outgoing?.message.bcc ?? [] : c.teamCopies),
                                outgoingDetails: preview ? details : nil
                            ) {
                                replyTarget = target
                            }.readerPost(post.id, current: current, unread: reply)
                                .padding(.top, direct ? 12 : (newDay ? 14 : 19))
                                .transition(preview ? .outgoingMessage : .identity)
                        }
                    }
                    .animation(reduceMotion || outgoing == nil ? nil : .messageArrival, value: outgoing?.post.id)
                    if let draft = m.db.replyDraft(for: item), draft.id != m.posting {
                        Button("Continue saved email…") { m.compose(reply: item) }.padding(.top, 16)
                    }
                    Color.clear.frame(height: entries.last?.kind == .note ? 48 : 29).sendAnchor(.end).id("end")
                }.frame(maxWidth: 750).padding(.horizontal, 32).padding(.top, 8).frame(
                    maxWidth: .infinity
                )
                .modifier(ShortThreadLift(outgoingID: outgoing?.post.id))
            }
            .environment(\.messageSearch, search?.phrase)
            .defaultScrollAnchor(.bottom, for: .alignment)
            .modifier(
                ReadingPosition(
                    reader: reader, entries: entries, searchMatch: current ?? sender.map { .post($0.id) },
                    outgoingID: outgoing?.post.id)
            )
            .onChange(of: showingEarlier) { _, _ in
                reader.scrollTo("beginning", anchor: .top)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                InlineComposer(m: m, c: c, target: $replyTarget) {
                    reader.scrollTo("end", anchor: .bottom)
                }
            }.background(Color.paper)
            // A reply sent from the full editor has no inline text to lift.
            .modifier(SendTransition(post: outgoing?.message.intent == nil ? nil : outgoing?.post))
        }
    }
    private var line: some View { Rectangle().fill(.separator).frame(height: 0.5) }

    private var summary: String {
        let requests = item.requests
        let ready = requests.filter { $0.status == .review }.count
        let waiting = requests.filter { $0.status == .waiting }.count
        return [
            ready > 0 ? "\(ready) ready for review" : nil, waiting > 0 ? "\(waiting) waiting" : nil,
            ready + waiting == 0 ? "View outcomes" : nil,
        ].compactMap { $0 }.joined(separator: "  ·  ")
    }
    private func day(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}

extension View {
    /// Keep scrolling text readable as it passes beneath the pinned composer.
    func composerMargins() -> some View {
        self
            .padding(.horizontal, 30).padding(.bottom, 18)
            .frame(maxWidth: .infinity)
            .sendAnchor(.footer)
            .background {
                Color.paper.overlay(alignment: .top) {
                    LinearGradient(
                        colors: [Color.paper.opacity(0), Color.paper], startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: 40).offset(y: -40).allowsHitTesting(false)
                }
            }
    }
}
