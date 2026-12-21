import RocketCore
import SwiftUI

enum SendAnchor: Hashable {
    case footer, end, body, bubble
}

private struct SendBounds: PreferenceKey {
    static let defaultValue: [SendAnchor: Anchor<CGRect>] = [:]

    static func reduce(value: inout [SendAnchor: Anchor<CGRect>], nextValue: () -> [SendAnchor: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

extension EnvironmentValues {
    @Entry fileprivate var movingPost: String?
    @Entry fileprivate var sendEditor: Binding<CGRect>?
}

extension View {
    func sendAnchor(_ anchor: SendAnchor) -> some View {
        anchorPreference(key: SendBounds.self, value: .bounds) { [anchor: $0] }
    }

    func sendDestination(_ post: Post, bubble: Bool = false) -> some View {
        modifier(SendDestination(id: post.id, bubble: bubble))
    }
}

private enum SendSpace: Hashable { case reader }

/// Glass can isolate anchor preferences. Measure the editor in the reader's
/// coordinate space, outside any audience-specific editor identity.
struct SendSource: ViewModifier {
    @Environment(\.sendEditor) private var editor

    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(SendSpace.reader))
        } action: { frame in
            editor?.wrappedValue = frame
        }
    }
}

private struct SendDestination: ViewModifier {
    let id: String
    let bubble: Bool
    @Environment(\.movingPost) private var movingPost

    func body(content: Content) -> some View {
        let moving = movingPost == id
        content
            // Fade the overlay over an opaque destination so the blue never flashes lighter.
            .opacity(moving ? 0 : 1)
            .animation(nil, value: moving)
            .background {
                if moving {
                    Color.clear.sendAnchor(bubble ? .bubble : .body)
                        .padding(bubble ? BubbleShape.padding : EdgeInsets())
                }
            }
    }
}

/// The real message reserves space immediately. Only its text travels above
/// the scroll view and pinned composer, leaving the next draft fully editable.
struct SendTransition: ViewModifier {
    let post: Post?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var departure: Departure?
    @State private var editor = CGRect.zero

    private struct Departure: Identifiable {
        let id = UUID()
        let postID: String
        let editor: CGRect
        let text: String
    }

    private struct Snapshot: Equatable {
        let id: String?
        let editor: CGRect
    }

    func body(content: Content) -> some View {
        content
            .coordinateSpace(name: SendSpace.reader)
            .environment(\.sendEditor, $editor)
            .environment(\.movingPost, departure?.postID)
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { departure = nil }
            }
            .onChange(of: Snapshot(id: post?.id, editor: editor)) { old, new in
                guard old.id != new.id else { return }
                // The editor can shrink by several lines in the same update as Send.
                guard let post, !reduceMotion, !old.editor.isEmpty else {
                    departure = nil
                    return
                }
                // Bound layout work for long pasted messages. The last lines land above the composer.
                departure = Departure(postID: post.id, editor: old.editor, text: String(post.messageText.suffix(4096)))
            }
            .overlayPreferenceValue(SendBounds.self) { anchors in
                GeometryReader { proxy in
                    if let post, let flight = departure, flight.postID == post.id,
                        let body = anchors[.body] ?? anchors[.bubble]
                    {
                        let end = anchors[.end].map { proxy[$0].maxY }
                        let footer = anchors[.footer].map { proxy[$0].minY }
                        let target = Self.landing(body: proxy[body], end: end, footer: footer)
                        MovingMessage(
                            text: flight.text, origin: flight.editor, target: target,
                            mail: anchors[.body] != nil && post.mail != nil
                        ) {
                            guard departure?.id == flight.id else { return }
                            withAnimation(.easeOut(duration: 0.1)) { departure = nil }
                        }
                        .id(flight.id)
                    }
                }
                .clipped().allowsHitTesting(false).accessibilityHidden(true)
            }
    }

    /// The body and end marker move together. Their distance stays constant even
    /// when sending from many screens back. New Message is already bottom aligned.
    static func landing(body: CGRect, end: CGFloat?, footer: CGFloat?) -> CGRect {
        guard let end, let footer else { return body }
        return body.offsetBy(dx: 0, dy: min(0, footer - end))
    }
}

private struct MovingMessage: View {
    let text: String
    let origin: CGRect
    let target: CGRect
    let mail: Bool
    let finish: () -> Void
    @State private var lifted = false

    var body: some View {
        FlyingBubble(text: text, origin: origin, target: target, mail: mail, progress: lifted ? 1 : 0)
            .onAppear {
                withAnimation(.timingCurve(0.22, 0.64, 0.2, 1, duration: 0.36)) {
                    lifted = true
                } completion: {
                    finish()
                }
            }
    }
}

private struct FlyingBubble: View, Animatable {
    let text: String
    let origin: CGRect
    let target: CGRect
    let mail: Bool
    nonisolated var progress: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let inset = BubbleShape.padding
        let extra = inset.leading + inset.trailing
        let width = origin.width + (target.width - origin.width) * progress
        let height = origin.height + (target.height - origin.height) * progress
        // Lift away from the controls slightly ahead of the horizontal movement.
        let lift = progress + 0.35 * progress * (1 - progress)
        let x = origin.minX + (target.minX - origin.minX) * progress
        let bottom = origin.maxY + (target.maxY - origin.maxY) * lift
        Text(verbatim: text)
            .font(.system(size: mail ? 15 + progress : 15))
            .lineSpacing(3 + (mail ? 2 : -2) * progress)
            .foregroundStyle(.white)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxHeight: height, alignment: .bottomLeading)
            .clipped()
            .padding(inset)
            .background {
                GeometryReader { proxy in
                    BubbleShape(mine: true, tail: false)
                        .fill(Color.outgoingBubble(contrast))
                        .frame(width: (origin.width + extra) * (1 - progress) + proxy.size.width * progress)
                }
            }
            .shadow(color: .black.opacity(0.12 * (1 - progress)), radius: 5, y: 2)
            .frame(width: width + extra, height: height + inset.top + inset.bottom, alignment: .bottomLeading)
            .offset(x: x - inset.leading, y: bottom - height - inset.top)
    }
}

/// Bottom alignment jumps when a conversation is too short to scroll.
/// Ease just that change in padding, leaving real scrolling to the reader.
struct ShortThreadLift: ViewModifier {
    let outgoingID: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var offset: CGFloat = 0

    private struct Position: Equatable {
        let id: String?
        let padding: CGFloat
    }

    func body(content: Content) -> some View {
        let id = outgoingID
        content
            .offset(y: offset)
            .onGeometryChange(for: Position.self) { proxy in
                Position(id: id, padding: max(0, proxy.frame(in: .named(SendSpace.reader)).minY))
            } action: { old, new in
                guard !reduceMotion, new.id != nil, old.id != new.id, old.padding > 0 else { return }
                offset = old.padding - new.padding
            }
            .onChange(of: offset) { _, value in
                if value != 0 { withAnimation(.messageArrival) { offset = 0 } }
            }
    }
}
