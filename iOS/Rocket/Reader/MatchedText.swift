import RocketCore
import SwiftUI

/// The thread first scrolls to a message so a lazy row can load. Once the text
/// wraps, target the actual line. A long quote can be taller than the viewport.
struct MatchedText: View {
    let copy: AttributedString
    let search: ReaderSearch
    let reader: ScrollViewProxy
    @State private var positioned: Target?

    private struct Mark: TextAttribute {}
    private struct Target: Hashable {
        let id: MessageMatch.ID
        let phrase: String
    }

    var body: some View {
        let text = String(copy.characters)
        if let hit = search.phrase.range(in: text, from: text.startIndex),
            let lower = AttributedString.Index(hit.lowerBound, within: copy),
            let upper = AttributedString.Index(hit.upperBound, within: copy)
        {
            let before = Text(AttributedString(copy[..<lower]))
            let marked = Text(AttributedString(copy[lower..<upper])).customAttribute(Mark())
            let after = Text(AttributedString(copy[upper...]))
            Text("\(before)\(marked)\(after)")
                .overlayPreferenceValue(Text.LayoutKey.self) { layouts in
                    if let layout = layouts.first,
                        let line = layout.layout.first(where: { $0.contains { $0[Mark.self] != nil } })
                    {
                        let target = Target(id: search.current.id, phrase: search.phrase.text)
                        GeometryReader { geometry in
                            let y = geometry[layout.origin].y + line.typographicBounds.rect.midY
                            VStack(spacing: 0) {
                                Color.clear.frame(height: max(0, y))
                                Color.clear.frame(height: 1).id(target)
                            }
                            .task(id: target) {
                                guard positioned != target else { return }
                                await Task.yield()
                                guard !Task.isCancelled else { return }
                                positioned = target
                                reader.scrollTo(target, anchor: .center)
                            }
                        }
                        .allowsHitTesting(false)
                    }
                }
        } else {
            Text(copy)
        }
    }
}
