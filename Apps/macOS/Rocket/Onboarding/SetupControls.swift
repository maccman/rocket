import RocketCore
import SwiftUI

extension Color {
    static let rocket = Color.paired(0xB2071C, 0xFF8992)
    static let setupControl = Color.paired(0xB2071C, 0xC3233D)
    static let setupSuccess = Color.paired(0x08754B, 0x5BDC98)
}

struct SetupPrimary: ButtonStyle {
    var large = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: large ? 17 : 14, weight: .semibold))
            .foregroundStyle(.white).padding(.horizontal, large ? 28 : 19)
            .frame(height: large ? 49 : 38)
            .background(
                LinearGradient(
                    colors: [Color(red: 0.91, green: 0.07, blue: 0.14), Color(red: 0.69, green: 0.02, blue: 0.11)],
                    startPoint: .top, endPoint: .bottom), in: .capsule
            )
            .shadow(color: .red.opacity(large ? 0.21 : 0.10), radius: large ? 10 : 5, y: large ? 5 : 2)
            .opacity(!enabled ? 0.46 : configuration.isPressed ? 0.78 : 1)
            .contentShape(Capsule())
    }
}

struct SetupLink: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(Color.rocket)
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
    }
}

struct SetupPane<Content: View, Actions: View>: View {
    let title: String
    let subtitle: String
    var backLabel = "Back"
    let back: () -> Void
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(title).font(.system(size: 31, weight: .bold)).tracking(-0.9).accessibilityAddTraits(
                            .isHeader)
                        Text(subtitle).font(.system(size: 15.5)).lineSpacing(2).foregroundStyle(.secondary)
                    }
                    content
                }.fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 5).padding(.top, 5).padding(.bottom, 16)
            }.scrollBounceBehavior(.basedOnSize)
            Divider()
            HStack(spacing: 18) {
                Button(action: back) {
                    Label(backLabel, systemImage: "chevron.left")
                }.buttonStyle(.plain).foregroundStyle(.secondary).keyboardShortcut(.cancelAction)
                Spacer()
                actions
            }.font(.system(size: 14, weight: .medium)).padding(.horizontal, 5).frame(height: 76)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).font(.system(size: 14))
    }
}

struct SetupLabel: View {
    let title: String
    let detail: String

    init(_ title: String, _ detail: String) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: title).font(.system(size: 15, weight: .semibold)).lineLimit(2).truncationMode(.middle)
            Text(verbatim: detail).font(.system(size: 13.5)).lineSpacing(2).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SetupHint: View {
    let symbol: String
    let text: String
    var warning = false

    init(_ symbol: String, _ text: String, warning: Bool = false) {
        self.symbol = symbol
        self.text = text
        self.warning = warning
    }

    var body: some View {
        Label {
            Text(text).lineSpacing(2).textSelection(.enabled)
        } icon: {
            Image(systemName: symbol).foregroundStyle(warning ? Color.orange : Color.secondary)
        }.font(.system(size: 13)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    func setupCard(selected: Bool = false) -> some View {
        background(selected ? Color.rocket.opacity(0.055) : Color.clear, in: .rect(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(
                        selected ? Color.rocket : Color.secondary.opacity(0.23), lineWidth: selected ? 1.5 : 1
                    )
                    .allowsHitTesting(false)
            }
    }

    func setupIcon(_ color: Color = .rocket) -> some View {
        font(.system(size: 18, weight: .medium)).foregroundStyle(color)
            .frame(width: 36, height: 36).background(color.opacity(0.09), in: .rect(cornerRadius: 11))
            .accessibilityHidden(true)
    }
}

struct SetupOption<Icon: View>: View {
    let title: String
    let detail: String
    var tag: String = ""
    let selected: Bool
    let select: () -> Void
    @ViewBuilder var icon: Icon

    var body: some View {
        Button(action: select) {
            HStack(spacing: 13) {
                icon
                SetupLabel(title, detail)
                if !tag.isEmpty {
                    Text(tag).font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(selected ? Color.rocket : Color.secondary).fixedSize()
                }
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 19)).foregroundStyle(selected ? Color.rocket : Color.secondary)
            }
            .padding(.horizontal, 16).padding(.vertical, 11).contentShape(Rectangle()).setupCard(selected: selected)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
