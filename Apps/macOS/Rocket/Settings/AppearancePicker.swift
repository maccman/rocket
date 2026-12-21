import SwiftUI

struct SidebarAppearance: DynamicProperty {
    @AppStorage("sidebarGradient") var usesGradient = false
    @AppStorage("sidebarGradientColor") var tint = SidebarTint(rawValue: 0x8068ff)
}

/// Store the color separately so switching to Transparent keeps the last choice.
struct SidebarTint: RawRepresentable, Equatable {
    var rawValue: Int

    var color: Color {
        get {
            Color(
                .sRGB, red: Double(rawValue >> 16 & 255) / 255, green: Double(rawValue >> 8 & 255) / 255,
                blue: Double(rawValue & 255) / 255)
        }
        set {
            guard let rgb = NSColor(newValue).usingColorSpace(.sRGB) else { return }
            func byte(_ value: CGFloat) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
            rawValue = byte(rgb.redComponent) << 16 | byte(rgb.greenComponent) << 8 | byte(rgb.blueComponent)
        }
    }
}

struct SidebarBackgroundPicker: View {
    private var appearance = SidebarAppearance()

    var body: some View {
        LabeledContent("Sidebar background") {
            HStack(spacing: 10) {
                Picker("Sidebar background", selection: appearance.$usesGradient) {
                    Text("Transparent").tag(false)
                    Text("Gradient").tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                ColorPicker("Gradient color", selection: appearance.$tint.color, supportsOpacity: false)
                    .labelsHidden().disabled(!appearance.usesGradient)
                    .help("Choose the sidebar gradient color")
            }
        }
    }
}

/// Preview the three stored appearance choices without changing the Mac’s appearance.
struct AppearancePicker: View {
    @Binding var selection: String

    var body: some View {
        LabeledContent("Appearance") {
            HStack(spacing: 16) {
                ForEach(["System", "Light", "Dark"], id: \.self) { option in
                    let selected = option == selection
                    Button {
                        selection = option
                    } label: {
                        VStack(spacing: 7) {
                            preview(option)
                                .frame(width: 84, height: 55)
                                .clipShape(.rect(cornerRadius: 7))
                                .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(.black.opacity(0.1)) }
                                .padding(3)
                                .overlay {
                                    if selected {
                                        RoundedRectangle(cornerRadius: 10).strokeBorder(
                                            Color.accentColor, lineWidth: 2.5)
                                    }
                                }
                            Text(option).font(.callout.weight(selected ? .medium : .regular))
                                .foregroundStyle(selected ? Color.primary : Color.secondary)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(option == "System" ? "Use system appearance" : "\(option) appearance")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }.padding(.vertical, 5)
        }
    }

    @ViewBuilder
    private func preview(_ option: String) -> some View {
        if option == "System" {
            miniature(dark: false)
                .overlay {
                    miniature(dark: true).mask {
                        HStack(spacing: 0) {
                            Color.clear
                            Color.black
                        }
                    }
                }
        } else {
            miniature(dark: option == "Dark")
        }
    }

    private func miniature(dark: Bool) -> some View {
        let surface = dark ? Color(white: 0.18) : .white
        let line = dark ? Color.white.opacity(0.32) : .black.opacity(0.2)
        return ZStack(alignment: .bottom) {
            LinearGradient(
                colors: dark
                    ? [Color(red: 0.08, green: 0.12, blue: 0.35), .indigo, .purple]
                    : [Color(red: 0.32, green: 0.65, blue: 1), .cyan, .orange],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 1.5) {
                        ForEach([Color.red, .yellow, .green], id: \.self) { color in
                            Circle().fill(color).frame(width: 3, height: 3)
                        }
                    }
                    Capsule().fill(.blue).frame(width: 15, height: 4)
                    Capsule().fill(line).frame(width: 12, height: 2)
                    Capsule().fill(line).frame(width: 10, height: 2)
                    Spacer(minLength: 0)
                }.padding(4).background(surface.opacity(0.78))
                VStack(alignment: .leading, spacing: 4) {
                    Capsule().fill(line).frame(width: 17, height: 3)
                    Capsule().fill(line.opacity(0.6)).frame(width: 30, height: 2)
                    Capsule().fill(line.opacity(0.6)).frame(width: 23, height: 2)
                    Spacer(minLength: 0)
                }.padding(6).frame(maxWidth: .infinity, alignment: .leading).background(surface)
            }
            .frame(width: 66, height: 38)
            .clipShape(.rect(cornerRadius: 4))
            .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
            .padding(.bottom, 7)
        }.accessibilityHidden(true)
    }
}
