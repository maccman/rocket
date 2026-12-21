import RocketCore
import SwiftUI

struct ReaderBar: View {
    let m: Model
    let conversation: Conversation
    var earlier = 0
    @Binding var showingEarlier: Bool

    var body: some View {
        let request = m.summaryRequest(for: conversation)
        if let tags = conversation.item.tags, !tags.isEmpty {
            HStack {
                Menu {
                    ForEach(tags, id: \.self) { tag in
                        Button("Remove “\(tag)”") {
                            let remaining = tags.filter { $0 != tag }
                            m.change(
                                conversation.item, \.tags, to: remaining.isEmpty ? nil : remaining,
                                notice: "Tag removed")
                        }
                    }
                } label: {
                    Label(tags.joined(separator: " · "), systemImage: "tag")
                        .lineLimit(1).truncationMode(.tail)
                }
                .fixedSize(horizontal: false, vertical: true)
                .menuStyle(.borderlessButton).font(.callout)
                Spacer()
            }.frame(maxWidth: 750).padding(.horizontal, 32).padding(.vertical, 4)
                .frame(maxWidth: .infinity).background(Color.paper)
        }
        if earlier > 0 || request != nil {
            VStack(alignment: .leading, spacing: 0) {
                if let request {
                    ConversationSummary(m: m, request: request)
                }
                if earlier > 0 {
                    Button {
                        showingEarlier.toggle()
                    } label: {
                        let count = earlier == 1 ? "1 earlier message" : "\(earlier) earlier messages"
                        Label(
                            showingEarlier ? "Hide earlier messages" : count,
                            systemImage: showingEarlier ? "chevron.up" : "chevron.down")
                    }
                    .buttonStyle(.plain).font(.callout.weight(.medium)).foregroundStyle(.secondary)
                    .frame(minHeight: 30)
                }
            }
            .frame(maxWidth: 750, alignment: .leading).padding(.horizontal, 32).frame(maxWidth: .infinity)
            .background(Color.paper)
        }
    }
}
