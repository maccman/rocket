import RocketCore
import SwiftUI

/// Quoted senders are read-only. Only the enclosing message has reply actions.
struct ForwardPreview: View {
    let author: String
    let post: Post
    let messages: [TeamForward.Message]
    @State private var expanded = false

    var body: some View {
        Button {
            expanded = true
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Forwarded by \(post.mine ? "you" : author)", systemImage: "arrowshape.turn.up.right")
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.bold())
                }.font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                ForEach(messages.indices.suffix(2), id: \.self) { index in
                    let message = messages[index]
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(verbatim: message.author).fontWeight(.semibold).lineLimit(1)
                            Spacer(minLength: 0)
                            QuotedDate(date: message.date, short: true)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Text(verbatim: message.preview).lineLimit(2)
                    }.font(.subheadline)
                }
                if messages.count > 2 {
                    Text(messages.count == 3 ? "1 earlier message" : "\(messages.count - 2) earlier messages")
                        .font(.footnote.weight(.medium)).foregroundStyle(.tint)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.leading, 13)
            .overlay(alignment: .leading) { Capsule().fill(.tertiary).frame(width: 3) }
            .padding(.vertical, 7)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("forward-preview")
        .accessibilityHint("Read the full forwarded exchange")
        .sheet(isPresented: $expanded) { ExpandedMail(post: post, messages: messages) }
    }
}

/// Keep a long quote scrollable without moving the reader away from their draft.
struct ExpandedMail: View {
    let post: Post
    let messages: [TeamForward.Message]
    @Environment(\.dismiss) private var dismiss
    @State private var original = false

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if original || messages.isEmpty {
                        Text(verbatim: post.messageText)
                    } else {
                        ForEach(messages.indices, id: \.self) { index in
                            let message = messages[index]
                            if index != 0 { Divider() }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: message.author).font(.headline)
                                if message.author != message.address {
                                    Text(verbatim: message.address).font(.subheadline).foregroundStyle(.secondary)
                                }
                                QuotedDate(date: message.date, short: false)
                                    .font(.subheadline).foregroundStyle(.secondary)
                                Text(verbatim: MailTypography.reflow(message.text)).padding(.top, 6)
                            }
                        }
                    }
                }
                .textSelection(.enabled).lineSpacing(2)
                .frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
            .navigationTitle(original || messages.isEmpty ? "Original message" : "Forwarded messages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !messages.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(
                            original ? "Show conversation" : "Show original",
                            systemImage: original ? "bubble.left.and.bubble.right" : "doc.plaintext"
                        ) {
                            original.toggle()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
    }
}

private struct QuotedDate: View {
    let date: Date
    let short: Bool

    // The parser preserves a calendar day, not an instant in the device's time zone.
    var body: some View {
        Text(date, format: short ? .dateTime.month(.abbreviated).day() : .dateTime.month(.wide).day().year())
            .environment(\.timeZone, .gmt)
    }
}
