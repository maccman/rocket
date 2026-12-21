import RocketCore
import SwiftUI

extension Animation {
    // Make room before the bubble settles, regardless of how far back the reader was.
    static var messageArrival: Animation { .timingCurve(0.2, 0.6, 0.16, 1, duration: 0.29) }
}

extension AnyTransition {
    static var outgoingMessage: AnyTransition {
        .asymmetric(insertion: .opacity, removal: .identity)
    }
}

struct UnreadDivider: View {
    var body: some View {
        HStack(spacing: 10) {
            line
            Text("New messages").font(.caption.weight(.medium)).fixedSize()
            line
        }
        .foregroundStyle(.tint)
        .padding(.top, 12)
    }

    private var line: some View { Rectangle().frame(height: 1).opacity(0.35) }
}

/// Wait for a reply to stay in view, even when it arrived while the reader was inactive.
struct UnreadReply: View {
    let model: Model
    let thread: String
    let postID: String
    @Environment(\.appearsActive) private var active
    @Environment(\.isEnabled) private var enabled
    @State private var visible = false

    init?(_ model: Model, in conversation: Conversation) {
        guard let id = conversation.item.unreadReply(in: conversation.posts) else { return nil }
        self.model = model
        thread = conversation.item.id
        postID = id
    }

    var body: some View {
        let reading = visible && active && enabled && model.canReadReply
        GeometryReader { geometry in
            // Require most of a short reply or a few lines of a long one.
            let threshold = min(0.8, 96 / max(geometry.size.height, 1))
            Color.clear.onScrollVisibilityChange(threshold: threshold) { visible = $0 }
        }
        .task(id: reading) {
            guard reading else { return }
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            if !Task.isCancelled { model.readVisibleReply(in: thread, postID: postID) }
        }
    }
}

extension View {
    func readerPost(_ id: String, current: MessageMatch.ID?, unread: UnreadReply?) -> some View {
        background {
            if unread?.postID == id { unread }
        }
        .searchTarget(.post(id), current: current)
    }
}

/// Respect a reader who has scrolled back. The button sits just above the pinned composer.
struct ReadingPosition: ViewModifier {
    let reader: ScrollViewProxy
    let entries: [ReaderEntry]
    var searchMatch: MessageMatch.ID?
    var outgoingID: String?
    @State private var following = true
    @State private var additions = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Viewport: Equatable {
        let size: CGSize
        let atBottom: Bool
        let nearBottom: Bool

        init(_ geometry: ScrollGeometry) {
            size = geometry.containerSize
            // visibleRect includes the area behind the pinned composer.
            let gap = geometry.contentSize.height + geometry.contentInsets.bottom - geometry.visibleRect.maxY
            atBottom = gap <= 1
            nearBottom = gap < 54
        }
    }

    func body(content: Content) -> some View {
        content
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .task(id: searchMatch) {
                guard let searchMatch else { return }
                // Let the safe-area inset and any newly revealed history lay out first.
                await Task.yield()
                if !Task.isCancelled { reader.scrollTo(searchMatch, anchor: .top) }
            }
            .onChange(of: outgoingID) { _, id in
                guard id != nil else { return }
                additions = 0
                withAnimation(reduceMotion ? nil : .messageArrival) {
                    reader.scrollTo("end", anchor: .bottom)
                }
            }
            .onScrollGeometryChange(for: Viewport.self, of: { Viewport($0) }) { old, new in
                if searchMatch == nil, old.size != new.size, old.atBottom {
                    // A short thread has a negative offset for bottom alignment. Let the new
                    // viewport and composer inset settle before targeting the last line.
                    Task { @MainActor in
                        await Task.yield()
                        reader.scrollTo("end", anchor: .bottom)
                    }
                }
                following = new.nearBottom
                if new.nearBottom { additions = 0 }
            }
            // Capture the position before the new row itself increases the distance to the bottom.
            .onChange(of: entries.map(\.id)) { [following] old, new in
                guard let last = entries.last, old.last != last.id, last.id != outgoingID.map(MessageMatch.ID.post),
                    new.count > old.count
                else { return }
                if searchMatch == nil && (following || last.post.mine) {
                    reader.scrollTo("end", anchor: .bottom)
                } else {
                    additions += new.count - old.count
                }
            }
            .overlay(alignment: .bottom) {
                if additions > 0 {
                    Button {
                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) {
                            reader.scrollTo("end", anchor: .bottom)
                        }
                    } label: {
                        Label(additions == 1 ? "1 new message" : "\(additions) new messages", systemImage: "arrow.down")
                    }
                    .buttonStyle(.glass).padding(.bottom, 10)
                }
            }
    }
}

extension Model {
    func unreadRange(for item: Item) -> UnreadRange? {
        guard openingUnread?.thread == item.id else { return nil }
        return openingUnread
    }
}
