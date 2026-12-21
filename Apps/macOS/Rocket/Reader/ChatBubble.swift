import RocketCore
import SwiftUI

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
