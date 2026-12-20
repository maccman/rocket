import RocketCore
import SwiftUI

/// Rounds the text bounds and turns the final corner into a short, curved tail.
struct BubbleShape: Shape {
    static let padding = EdgeInsets(top: 7, leading: 13, bottom: 7, trailing: 13)

    let mine: Bool
    let tail: Bool

    func path(in rect: CGRect) -> Path {
        let r = min(18, rect.height / 2, rect.width / 2)
        guard tail else { return Path(roundedRect: rect, cornerRadius: r, style: .circular) }
        let left = rect.minX
        let right = rect.maxX
        let top = rect.minY
        let bottom = rect.maxY
        var path = Path()
        path.move(to: CGPoint(x: left + r, y: top))
        path.addArc(tangent1End: CGPoint(x: right, y: top), tangent2End: CGPoint(x: right, y: bottom), radius: r)
        path.addLine(to: CGPoint(x: right, y: bottom - r))
        path.addCurve(
            to: CGPoint(x: right + 6, y: bottom),
            control1: CGPoint(x: right, y: bottom - 8), control2: CGPoint(x: right, y: bottom - 4))
        path.addCurve(
            to: CGPoint(x: right - 6, y: bottom - 3.7),
            control1: CGPoint(x: right + 1, y: bottom), control2: CGPoint(x: right - 3, y: bottom - 1))
        path.addQuadCurve(to: CGPoint(x: right - r, y: bottom), control: CGPoint(x: right - 10, y: bottom))
        path.addArc(tangent1End: CGPoint(x: left, y: bottom), tangent2End: CGPoint(x: left, y: top), radius: r)
        path.addArc(tangent1End: CGPoint(x: left, y: top), tangent2End: CGPoint(x: right, y: top), radius: r)
        path.closeSubpath()
        return mine ? path : path.applying(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 2 * rect.midX, ty: 0))
    }
}

extension Color {
    static func outgoingBubble(_ contrast: ColorSchemeContrast) -> Color {
        contrast == .increased ? .paired(0x004faf, 0x0054bb) : .paired(0x0872e6, 0x0971e1)
    }
}

struct ChatBubble: View {
    let post: Post
    let name: String
    let agent: Bool
    var brandDomain: String?
    var first = true
    var last = true
    var mentions: Set<String> = []
    var outgoingDetails: OutgoingDetails?
    @Environment(\.colorSchemeContrast) private var contrast

    private var fill: Color {
        if post.mine {
            return .outgoingBubble(contrast)
        }
        return .paired(0xe9e9eb, 0x39393d)
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 10) {
            if !post.mine {
                ContactAvatar(
                    name: name, email: post.mail?.from, brandDomain: last ? brandDomain : nil,
                    agent: agent, size: 30
                ).opacity(last ? 1 : 0)
            }
            VStack(alignment: post.mine ? .trailing : .leading, spacing: 3) {
                if first && !post.mine {
                    HStack(spacing: 6) {
                        Text(name).fontWeight(.medium).lineLimit(1)
                        if agent { Text("Agent").fontWeight(.medium).foregroundStyle(.indigo) }
                        Text(post.date.formatted(date: .omitted, time: .shortened))
                            .fixedSize()
                    }.font(.callout).foregroundStyle(.secondary).padding(.leading, 12)
                }
                if !post.text.trimmed.isEmpty || post.mail?.visibleAttachments.isEmpty != false {
                    MessageBody(post: post, speaker: post.mine ? "You" : name, mentions: mentions)
                        .foregroundStyle(post.mine ? Color.white : Color.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(BubbleShape.padding)
                        .background(fill, in: BubbleShape(mine: post.mine, tail: last))
                        .sendDestination(post, bubble: true)
                        .help(post.date.formatted(date: .abbreviated, time: .shortened))
                }
                if let outgoingDetails {
                    outgoingDetails.padding(.top, 3)
                }
                if last && post.mine {
                    Text(post.date.formatted(date: .omitted, time: .shortened)).font(.caption)
                        .foregroundStyle(.secondary).padding(.trailing, 6)
                }
            }
            .frame(maxWidth: 520, alignment: post.mine ? .trailing : .leading)
        }
        .padding(post.mine ? .leading : .trailing, 65)
        .padding(post.mine ? .trailing : .leading, 5)
        .frame(maxWidth: .infinity, alignment: post.mine ? .trailing : .leading)
    }
}
