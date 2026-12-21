import RocketCore
import SwiftUI

struct ThreadView: View {
    @Bindable var m: Model
    let item: Item
    @Binding var rule: Item?
    @State private var history: ReaderHistory?
    @State private var selection = ComposerSelection()
    @State private var details = false
    @State private var note = false
    @State private var requestList = false
    @State private var expanded = false
    @State private var atEnd = true
    @State private var latestVisible = false
    @State private var fitsJumpButton = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var conversation: Conversation {
        Conversation(
            item: m.lookup(item.id) ?? item, linked: m.conversations.discussions[item.id] ?? [], team: m.db.team)
    }

    var body: some View {
        let thread = conversation
        let outgoing = m.outgoing(in: thread.item)
        let entries = thread.readerEntries(outgoing: outgoing?.post)
        let start = initialHistory(thread).earlier(in: entries)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: thread.internalOnly ? 12 : 20) {
                    if !thread.item.requests.isEmpty {
                        Button {
                            requestList = true
                        } label: {
                            Label("Requests (\(thread.item.requests.count))", systemImage: "checklist")
                        }.buttonStyle(.bordered)
                    }
                    if start > 0 {
                        Button("Show \(start) earlier messages", systemImage: "chevron.up") {
                            expanded = true
                        }.font(.subheadline).frame(minHeight: 44)
                    }
                    ForEach(Array(entries.dropFirst(start).enumerated()), id: \.element.id) { offset, entry in
                        let index = start + offset
                        VStack(spacing: 12) {
                            separators(entry, previous: offset == 0 ? nil : entries[index - 1])
                            MessageView(
                                m: m, thread: thread, entry: entry, reader: proxy,
                                next: index + 1 < entries.count ? entries[index + 1] : nil,
                                outgoing: outgoing,
                                reply: { target in
                                    selection.select(target)
                                    m.focusCompose = .init(thread: item.id, audience: target)
                                }
                            )
                            .searchTarget(entry.id, current: m.readerSearch?.current.id)
                        }
                        .id(entry.id)
                        .onScrollVisibilityChange(threshold: 0.85) { visible in
                            if entry.id == entries.last?.id { atEnd = visible }
                        }
                        .onScrollVisibilityChange(threshold: 0.15) { visible in
                            guard entry.kind != .note, entry.post.id == thread.posts.last?.id else { return }
                            latestVisible = visible
                            if visible { m.readVisibleReply(in: item.id, postID: entry.post.id) }
                        }
                    }
                    Color.clear.frame(height: 10).id("bottom")
                        .onScrollVisibilityChange(threshold: 0.1) { visible in
                            if visible { atEnd = true }
                        }
                }
                .frame(maxWidth: 740)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 16).padding(.top, 12)
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(atEnd && m.readerSearch == nil ? .bottom : nil, for: .sizeChanges)
            .defaultScrollAnchor(.top, for: .alignment)
            .onScrollGeometryChange(for: ReaderViewport.self, of: { ReaderViewport($0) }) { before, after in
                fitsJumpButton = after.height > 96
                guard m.readerSearch == nil, before.height != after.height,
                    before.atBottom, !after.atBottom
                else { return }
                proxy.scrollTo("bottom", anchor: .bottom)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .top, spacing: 0) {
                if let search = m.readerSearch, search.matches.count > 1 {
                    MatchControls(m: m, search: search).padding(.top, 4).padding(.bottom, 8)
                } else if m.readerSearch == nil, let request = m.summaryRequest(for: thread) {
                    ConversationSummary(m: m, request: request)
                        .frame(maxWidth: 740).padding(.horizontal, 16).padding(.vertical, 6)
                        .frame(maxWidth: .infinity).background(Color.paper)
                        .overlay(alignment: .bottom) {
                            LinearGradient(
                                colors: [Color.paper, Color.paper.opacity(0)], startPoint: .top, endPoint: .bottom
                            )
                            .frame(height: 12).offset(y: 12).allowsHitTesting(false)
                        }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ReplyBar(m: m, conversation: thread, selection: $selection) { end(proxy) }
                    .frame(maxWidth: 760)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { before, after in
                        guard before != after, atEnd, m.readerSearch == nil else { return }
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                    .overlay(alignment: .topTrailing) {
                        if !atEnd && fitsJumpButton {
                            Button {
                                end(proxy)
                            } label: {
                                Image(systemName: "arrow.down").frame(width: 44, height: 44)
                            }
                            .glassEffect(.regular.interactive(), in: .circle)
                            .accessibilityLabel("Jump to latest")
                            .padding(.horizontal).offset(y: -52)
                        }
                    }
            }
            .onAppear { if history == nil { history = initialHistory(thread) } }
            .task(id: m.readerSearch?.current.id) {
                guard let target = m.readerSearch?.current.id else {
                    await Task.yield()
                    if !Task.isCancelled { proxy.scrollTo("bottom", anchor: .bottom) }
                    return
                }
                expanded = true
                await Task.yield()
                if !Task.isCancelled { proxy.scrollTo(target, anchor: .center) }
            }
            .onChange(of: outgoing?.message.id) { _, id in if id != nil { end(proxy) } }
            .onChange(of: thread.posts.last?.id) { _, id in
                if id != nil && (atEnd || thread.posts.last?.mine == true) { end(proxy) }
            }
            .onChange(of: thread.item.notes.last?.id) { end(proxy) }
            .onChange(of: m.canReadReply) {
                if latestVisible, let last = thread.posts.last { m.readVisibleReply(in: item.id, postID: last.id) }
            }
        }
        .background(Color.paper)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Button {
                    details = true
                } label: {
                    VStack(spacing: 2) {
                        Text(m.conversationName(for: thread.item)).font(.headline)
                        Text(verbatim: thread.item.title).font(.caption).foregroundStyle(.secondary)
                    }.lineLimit(1).truncationMode(.tail)
                }.buttonStyle(.plain).accessibilityHint("View conversation details")
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if thread.item.inInbox {
                    Button("Archive", systemImage: "archivebox") { m.move(thread.item, to: .closed) }
                }
                Menu {
                    Button("Conversation details", systemImage: "info.circle") { details = true }
                    Button("Add private note", systemImage: "note.text") { note = true }
                    if !thread.item.requests.isEmpty {
                        Button("Requests", systemImage: "checklist") { requestList = true }
                    }
                    if let search = m.readerSearch, search.matches.count > 1 {
                        Button("Next match", systemImage: "arrow.down") { m.selectedMatch = search.adjacent(1) }
                        Button("Previous match", systemImage: "arrow.up") { m.selectedMatch = search.adjacent(-1) }
                    }
                    MessageActions(m: m, item: thread.item, rule: $rule)
                } label: {
                    Image(systemName: "ellipsis")
                }.accessibilityLabel("More actions")
            }
        }
        .sheet(isPresented: $details) { ThreadDetails(m: m, thread: thread) }
        .sheet(isPresented: $note) { PrivateNote(m: m, item: thread.item) }
        .sheet(isPresented: $requestList) { RequestsSheet(m: m, item: thread.item) }
    }

    private func end(_ proxy: ScrollViewProxy) {
        withAnimation(reduceMotion ? nil : .snappy) { proxy.scrollTo("bottom", anchor: .bottom) }
    }

    private func initialHistory(_ thread: Conversation) -> ReaderHistory {
        if !expanded, let history { return history }
        return ReaderHistory(
            posts: thread.posts, unread: m.openingUnread?.first,
            showAll: expanded || m.readerSearch != nil)
    }

    @ViewBuilder private func separators(_ entry: ReaderEntry, previous: ReaderEntry?) -> some View {
        if previous == nil || !Calendar.current.isDate(entry.post.date, inSameDayAs: previous!.post.date) {
            Text(entry.post.date.formatted(.dateTime.month(.abbreviated).day().weekday(.wide)))
                .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
        }
        if entry.kind != .note, m.openingUnread?.first == entry.post.id, previous != nil {
            HStack {
                Rectangle().frame(height: 0.5)
                Text("Unread").font(.caption.weight(.medium)).fixedSize()
                Rectangle().frame(height: 0.5)
            }.foregroundStyle(.tint)
        }
    }
}

/// A new summary can shrink the visible area before row visibility callbacks fire.
/// Follow the bottom only if it was visible before the resize.
private struct ReaderViewport: Equatable {
    let height: CGFloat
    let atBottom: Bool

    init(_ geometry: ScrollGeometry) {
        height = geometry.containerSize.height
        let bottom = geometry.visibleRect.maxY - geometry.contentInsets.bottom
        atBottom = bottom >= geometry.contentSize.height - 1
    }
}
