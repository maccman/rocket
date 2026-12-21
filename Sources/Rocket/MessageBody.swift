import AppKit
import RocketCore
import SwiftUI

struct MessageBody: View, Equatable {
    enum Content: Equatable {
        case compact
        case includingForward
        case forwardSection(String)
    }

    let post: Post
    var speaker: String?
    var mentions: Set<String> = []
    var content: Content = .compact
    @State private var original = false
    @Environment(\.messageSearch) private var phrase

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.post == rhs.post && lhs.speaker == rhs.speaker && lhs.mentions == rhs.mentions
            && lhs.content == rhs.content
    }

    private var readingCopy: String {
        switch content {
        case .forwardSection(let text): text
        case .compact, .includingForward: post.readableText(includingForward: content == .includingForward)
        }
    }

    var body: some View {
        let compact = readingCopy
        let styled = speaker == nil && post.mail != nil
        let text = MailTypography.readingCopy(compact, of: post, mentions: mentions, bubble: !styled, search: phrase)
        // A selectable SwiftUI Text can show its own system menu instead of ours.
        // Keep the message actions on the text itself when the reading copy omits content.
        let folded = post.mail != nil && compact != post.messageText
        let native = folded || (styled && MailTypography.needsTextKit(text))
        Group {
            if native {
                MailText(
                    content: text, style: styled ? .email : .bubble(mine: post.mine),
                    showOriginal: { original = true }, copyFull: { post.copyFullMessage() })
            } else {
                Text(text)
                    .font(.system(size: styled ? 16 : 15)).lineSpacing(styled ? 5 : 1)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: styled ? 600 : nil, alignment: .leading)
        .accessibilityLabel(speaker.map { "\($0), \(compact)" } ?? compact, isEnabled: speaker != nil)
        .contextMenu {
            if !native { actions }
        }
        .accessibilityActions { actions }
        .sheet(isPresented: $original) { OriginalMessage(post: post) }
    }

    @ViewBuilder private var actions: some View {
        if post.mail != nil {
            Button("Show Original", systemImage: "doc.plaintext") { original = true }
            Button("Copy Full Message", systemImage: "doc.on.doc") { post.copyFullMessage() }
        }
    }
}

extension Post {
    @MainActor func copyFullMessage(to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

struct OriginalMessage: View {
    let post: Post
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Original message").font(.headline)
                Spacer()
                Button("Copy Full Message") { post.copyFullMessage() }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }.padding()
            Divider()
            ScrollView {
                Text(verbatim: post.text).textSelection(.enabled).lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
        }.frame(minWidth: 420, idealWidth: 620, minHeight: 260, idealHeight: 450)
    }
}
