import RocketCore
import SwiftUI

struct RecipientRow: View {
    let title: String
    @Binding var entry: RecipientEntry
    let people: [Identity]
    let name: (String) -> String
    var focus: FocusState<ComposeView.Field?>.Binding
    let field: ComposeView.Field
    let submit: () -> Void
    let step: (Int) -> Bool

    private var input: Binding<String> {
        Binding(get: { entry.input }, set: { entry = entry.replacingInput(with: $0, people: people) })
    }

    private func remove(_ email: String, forEditing: Bool = false) {
        focus.wrappedValue = field
        guard !forEditing || entry.input.isEmpty else { return }
        var changed = entry
        changed.addresses.removeAll { $0 == email }
        if forEditing { changed.input = email }
        entry = changed
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(title).font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary)
                .frame(width: 22, height: 30)
            ScrollViewReader { proxy in
                ScrollView {
                    AddressLayout(includesEditor: true) {
                        ForEach(entry.addresses, id: \.self) { email in
                            chip(email)
                        }
                        TextField(entry.addresses.isEmpty ? "Name, email or @handle" : "Add recipient", text: input)
                            .textFieldStyle(.plain).font(.system(size: 14)).accessibilityLabel(title)
                            .focused(focus, equals: field)
                            .onKeyPress(keys: [.upArrow, .downArrow]) { key in
                                step(key.key == .upArrow ? -1 : 1) ? .handled : .ignored
                            }
                            // A Mac keyboard sends DEL for backward deletion.
                            .onKeyPress(KeyEquivalent("\u{7f}")) {
                                guard entry.input.isEmpty, let email = entry.addresses.last else { return .ignored }
                                remove(email, forEditing: true)
                                return .handled
                            }
                            .onSubmit(submit)
                            .frame(height: 30)
                            .id(field)
                    }
                }
                .onScrollGeometryChange(for: CGFloat.self) {
                    $0.contentSize.height
                } action: { _, _ in
                    if focus.wrappedValue == field { proxy.scrollTo(field, anchor: .bottom) }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 102).fixedSize(horizontal: false, vertical: true)
                .onChange(of: entry) { proxy.scrollTo(field, anchor: .bottom) }
                .onChange(of: focus.wrappedValue) {
                    if focus.wrappedValue == field { proxy.scrollTo(field, anchor: .bottom) }
                }
            }
        }
        .contentShape(.rect)
        .onTapGesture { focus.wrappedValue = field }
    }

    private func chip(_ email: String) -> some View {
        HStack(spacing: 6) {
            Button {
                remove(email, forEditing: true)
            } label: {
                HStack(spacing: 6) {
                    ContactAvatar(name: name(email), email: email, size: 22)
                    Text(verbatim: name(email)).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                }
            }.accessibilityLabel("Edit " + email)
            Button("Remove " + email, systemImage: "xmark") {
                remove(email)
            }.labelStyle(.iconOnly).font(.system(size: 10, weight: .semibold))
        }.buttonStyle(.plain).foregroundStyle(Color.accentColor)
            .padding(.leading, 4).padding(.trailing, 9).frame(height: 30)
            .background(Color.accentColor.opacity(0.1), in: .capsule).help(email)
    }
}

/// Wrap addresses without remounting the focused text field. In To and Cc
/// the last view is an editor that takes the remaining width of its line.
struct AddressLayout: Layout {
    let includesEditor: Bool
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        layout(width: proposal.width ?? .infinity, subviews: subviews)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = layout(width: bounds.width, subviews: subviews, origin: bounds.origin)
    }

    private func layout(width: CGFloat, subviews: Subviews, origin: CGPoint? = nil) -> CGSize {
        var x: CGFloat = 0
        var y: CGFloat = 0
        for (index, view) in subviews.enumerated() {
            let editor = includesEditor && index == subviews.count - 1
            let minimum = min(width, editor ? 130 : view.sizeThatFits(.unspecified).width)
            if x + minimum > width {
                x = 0
                y += 30 + spacing
            }
            let size = ProposedViewSize(width: editor && width.isFinite ? width - x : minimum, height: 30)
            if let origin {
                view.place(at: CGPoint(x: origin.x + x, y: origin.y + y), proposal: size)
            }
            x += minimum + spacing
        }
        return CGSize(width: width.isFinite ? width : max(0, x - spacing), height: y + 30)
    }
}
