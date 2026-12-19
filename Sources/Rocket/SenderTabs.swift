import SwiftUI

struct SenderTabs: View {
    let addresses: [String]
    let selection: String
    let select: (String) -> Void
    @Namespace private var positions
    @State private var hovered: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var toolbarItem: some View { fixedSize().padding(.trailing, 12) }

    var wrapped: some View {
        ScrollViewReader { proxy in
            ScrollView { self }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 102).fixedSize(horizontal: false, vertical: true)
                .onChange(of: selection, initial: true) { proxy.scrollTo(selection) }
        }
    }

    var body: some View {
        if addresses.count == 1, let address = addresses.first {
            Text(verbatim: address).font(.callout).foregroundStyle(.secondary)
                .accessibilityLabel("From \(address)")
        } else {
            AddressLayout(includesEditor: false, spacing: 2) {
                ForEach(addresses, id: \.self) { address in
                    Button {
                        select(address)
                    } label: {
                        Text(verbatim: address)
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1).truncationMode(.middle)
                            .padding(.horizontal, 12).frame(height: 30).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.primary.opacity(address == selection || address == hovered ? 1 : 0.68))
                    .background(.primary.opacity(hovered == address && address != selection ? 0.05 : 0), in: .capsule)
                    .onHover { hovered = $0 ? address : nil }
                    .matchedGeometryEffect(id: address, in: positions)
                    .accessibilityLabel("Send from \(address)")
                    .accessibilityAddTraits(address == selection ? .isSelected : [])
                    .help(
                        "Send from \(address)\nNext sender  \(Shortcut.nextSender.label)    Previous  \(Shortcut.previousSender.label)"
                    )
                }
            }
            .background {
                if addresses.contains(selection) {
                    SelectedTab().matchedGeometryEffect(id: selection, in: positions, isSource: false)
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: selection)
            .padding(2).background(.primary.opacity(0.07), in: .rect(cornerRadius: 17))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("From")
        }
    }
}
