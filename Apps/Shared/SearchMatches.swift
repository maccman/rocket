import RocketCore
import SwiftUI

struct ReaderSearch {
    let thread: String
    let phrase: SearchPhrase
    let matches: [MessageMatch]
    let index: Int

    var current: MessageMatch { matches[index] }

    func adjacent(_ direction: Int) -> MessageMatch.ID {
        matches[(index + direction + matches.count) % matches.count].id
    }
}

struct MatchControls: View {
    let m: Model
    let search: ReaderSearch

    #if os(iOS)
        private let height: CGFloat = 44
        private let hitTarget = CGSize(width: 44, height: 44)
    #else
        private let height: CGFloat = 30
        private let hitTarget = CGSize(width: 28, height: 26)
    #endif

    var body: some View {
        HStack(spacing: 2) {
            Text("\(search.index + 1) of \(search.matches.count)").monospacedDigit()
                .padding(.leading, 10)
                .accessibilityLabel("Matching message")
                .accessibilityValue(
                    "\(search.index + 1) of \(search.matches.count), \(search.current.author), \(search.current.context)"
                )
            if search.matches.count > 1 {
                button("Previous matching message", symbol: "chevron.up", direction: -1)
                button("Next matching message", symbol: "chevron.down", direction: 1)
            }
        }
        .font(.callout.weight(.medium)).padding(.trailing, search.matches.count > 1 ? 3 : 10)
        .frame(height: height).glassEffect(.regular, in: .capsule).fixedSize()
    }

    private func button(_ name: String, symbol: String, direction: Int) -> some View {
        Button {
            m.selectedMatch = search.adjacent(direction)
        } label: {
            Image(systemName: symbol).frame(width: hitTarget.width, height: hitTarget.height).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityLabel(name)
        .help(name + (direction < 0 ? "  ⇧⌘G" : "  ⌘G"))
    }
}

extension MessageMatch {
    var context: String {
        switch audience {
        case .team: "Team only"
        case .privateNote: "Only you"
        case .customer: "Customer email"
        case .email: post.mine ? "Sent email" : "Email"
        case .message: "Message"
        }
    }
}

extension EnvironmentValues {
    @Entry var messageSearch: SearchPhrase?
}

extension SearchPhrase {
    func highlighted(_ content: AttributedString) -> AttributedString {
        var result = content
        let text = String(content.characters)
        var start = text.startIndex
        while let span = range(in: text, from: start),
            let lower = AttributedString.Index(span.lowerBound, within: result),
            let upper = AttributedString.Index(span.upperBound, within: result)
        {
            result[lower..<upper].foregroundColor = Color.black
            result[lower..<upper].backgroundColor = Color(red: 1, green: 0.86, blue: 0.38)
            result[lower..<upper].inlinePresentationIntent = .stronglyEmphasized
            start = span.upperBound
        }
        return result
    }
}

extension Text {
    init(_ string: String, highlighting phrase: SearchPhrase?) {
        if let phrase {
            self.init(phrase.highlighted(AttributedString(string)))
        } else {
            self.init(verbatim: string)
        }
    }
}

extension View {
    func searchTarget(_ id: MessageMatch.ID, current: MessageMatch.ID?) -> some View {
        self
            .background {
                if id == current {
                    RoundedRectangle(cornerRadius: 16).fill(.tint.opacity(0.045)).padding(-6)
                }
            }
            .overlay {
                if id == current {
                    RoundedRectangle(cornerRadius: 16)
                        .strokeBorder(.tint, lineWidth: 1.5)
                        .overlay(alignment: .topTrailing) {
                            Label("Current match", systemImage: "magnifyingglass")
                                .font(.caption.weight(.semibold)).foregroundStyle(.tint)
                                .padding(.horizontal, 5).background(Color.paper, in: .capsule)
                                .padding(.trailing, 16).offset(y: -7)
                        }
                        .padding(-6).allowsHitTesting(false)
                }
            }
            .padding(.top, current == nil ? 0 : 14)
            .id(id)
    }
}
