import RocketCore
import SwiftUI

struct ForwardButton: View {
    @Binding var expanded: Bool
    var attachments = 0

    var body: some View {
        Button {
            expanded.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrowshape.turn.up.right")
                Text(expanded ? "Hide forwarded message" : "Show forwarded message")
                if attachments > 0 {
                    Image(systemName: "paperclip")
                    Text("\(attachments)")
                }
                Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
            }.font(.callout).foregroundStyle(.secondary).contentShape(.rect)
        }.buttonStyle(.plain)
            .help(
                attachments > 0
                    ? "Show or hide the forwarded email and its attachments" : "Show or hide the forwarded email"
            )
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
    }
}

/// Keep the actual team post, its avatar and its actions together. The quoted mail is read-only.
struct TeamForwardReader: ViewModifier {
    let post: Post
    let name: String
    let forward: TeamForward?
    let chat: Bool
    @State private var expanded = false

    private var outgoing: Bool { chat && post.mine }

    func body(content: Content) -> some View {
        switch forward {
        case .exchange(let messages):
            VStack(alignment: outgoing ? .trailing : .leading, spacing: 14) {
                inset {
                    ForwardedExchange(name: post.mine ? "you" : name, messages: messages)
                }
                content
            }
        case .original(let text):
            VStack(alignment: outgoing ? .trailing : .leading, spacing: 6) {
                content
                inset {
                    VStack(alignment: outgoing ? .trailing : .leading, spacing: 7) {
                        ForwardButton(expanded: $expanded)
                        if expanded {
                            MessageBody(post: post, content: .forwardSection(String(text)))
                                .environment(\.messageSearch, nil)
                                .modifier(ExpandedForward(anchor: .top))
                        }
                    }
                }
            }
        case nil:
            content
        }
    }

    private func inset(@ViewBuilder _ view: () -> some View) -> some View {
        view()
            .frame(maxWidth: 520, alignment: outgoing ? .trailing : .leading)
            .padding(.leading, chat ? (outgoing ? 65 : 45) : 40)
            .padding(.trailing, chat ? (outgoing ? 5 : 65) : 0)
    }
}

/// Keep the note and disclosure within reach, even in a short window.
private struct ExpandedForward: ViewModifier {
    let anchor: UnitPoint
    @State private var contentHeight: CGFloat = 320
    @State private var clipped: Edge.Set = []

    func body(content: Content) -> some View {
        ScrollView {
            content.padding(.trailing, 9)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    contentHeight = $0
                }
        }
        .defaultScrollAnchor(anchor)
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicatorsFlash(onAppear: true)
        .containerRelativeFrame(.vertical) { height, _ in min(320, height * 0.6, contentHeight) }
        .onScrollGeometryChange(for: Edge.Set.self) { geometry in
            var edges: Edge.Set = []
            if geometry.visibleRect.minY > 1 { edges.insert(.top) }
            if geometry.visibleRect.maxY + 1 < geometry.contentSize.height { edges.insert(.bottom) }
            return edges
        } action: { _, edges in
            clipped = edges
        }
        .mask {
            VStack(spacing: 0) {
                if clipped.contains(.top) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 12)
                }
                Rectangle()
                if clipped.contains(.bottom) {
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 12)
                }
            }
        }
    }
}

private struct ForwardedExchange: View {
    let name: String
    let messages: [TeamForward.Message]
    @State private var expanded = false

    private var earlier: Int { max(0, messages.count - 2) }
    private var dateStyle: Date.FormatStyle {
        let style = Date.FormatStyle(timeZone: .gmt).month(.abbreviated).day()
        return expanded ? style.year() : style
    }

    private var title: String {
        if earlier == 0 { return expanded ? "Hide details" : "Show details" }
        if expanded { return "Hide earlier messages" }
        return earlier == 1 ? "1 earlier message" : "\(earlier) earlier messages"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    label.fixedSize()
                    Spacer()
                    disclosure.fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    label
                    disclosure
                }
            }.font(.callout.weight(.medium))
            Group {
                if expanded {
                    quotes.modifier(ExpandedForward(anchor: .bottom))
                } else {
                    quotes
                }
            }
            .padding(.leading, 15)
            .overlay(alignment: .leading) {
                Capsule().fill(.tertiary).frame(width: 2.5)
            }
        }
    }

    private var label: some View {
        let sender = name.contains("@") ? name : name.split(separator: " ").first.map(String.init) ?? name
        return Label("Forwarded by \(sender)", systemImage: "arrowshape.turn.up.right")
            .foregroundStyle(.secondary).lineLimit(1).help(name)
    }

    private var disclosure: some View {
        Button {
            expanded.toggle()
        } label: {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
            }.foregroundStyle(.tint).frame(minHeight: 22).contentShape(.rect)
        }.buttonStyle(.plain)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityHint("Read the messages in the forwarded email")
    }

    private var quotes: some View {
        let start = expanded ? 0 : earlier
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(start..<messages.count, id: \.self) { index in
                let message = messages[index]
                if index != start { Divider() }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: message.author).fontWeight(.semibold).lineLimit(1).help(message.address)
                        Spacer()
                        Text(message.date, format: dateStyle)
                            .font(.callout).foregroundStyle(.secondary).fixedSize()
                    }
                    if expanded {
                        if message.address != message.author {
                            Text(verbatim: message.address).font(.callout).foregroundStyle(.secondary)
                        }
                        Text(verbatim: MailTypography.reflow(message.text))
                    } else {
                        Text(verbatim: message.preview).lineLimit(3)
                    }
                }
                .font(.system(size: 14)).lineSpacing(2).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
        }
    }
}
