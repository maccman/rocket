import SwiftUI

/// Match by address only. Names are for fallback initials, never identity.
struct ContactAvatar: View {
    let name: String
    var email: String?
    var brandDomain: String?
    var agent = false
    var group = false
    @Environment(Portraits.self) private var portraits
    @State private var image: PortraitImage?
    @State private var loadedKey: String?
    private var key: String { (email ?? "") + "/" + (brandDomain ?? "") + "/" + String(portraits.revision) }

    var size: CGFloat = 34

    private var initials: String {
        let words = name.prefix { $0 != "·" }.split(whereSeparator: \.isWhitespace)
        return String(words.prefix(2).compactMap(\.first)).uppercased()
    }

    private static let colors: [Color] = [
        Color(red: 0.18, green: 0.57, blue: 0.55),
        Color(red: 0.29, green: 0.53, blue: 0.75),
        Color(red: 0.64, green: 0.41, blue: 0.54),
        Color(red: 0.47, green: 0.48, blue: 0.63),
        Color(red: 0.39, green: 0.50, blue: 0.64),
        Color(red: 0.66, green: 0.45, blue: 0.29),
        Color(red: 0.41, green: 0.55, blue: 0.36),
    ]

    private var color: Color {
        if group { return Color.paired(0xC3EBE3, 0x225055) }
        let hash = (email ?? name).utf8.reduce(0) { ($0 * 31 + Int($1)) % 997 }
        return agent ? Color(red: 0.46, green: 0.39, blue: 0.79) : Self.colors[hash % Self.colors.count]
    }

    var body: some View {
        ZStack {
            Circle().fill(color.gradient)
            if loadedKey == key, let image {
                Image(portrait: image).resizable().scaledToFill().frame(width: size, height: size).clipShape(Circle())
            } else if agent {
                Image(systemName: "sparkles").font(.system(size: size * 0.49, weight: .medium))
            } else if group {
                Image(systemName: "person.2").font(.system(size: size * 0.47, weight: .medium))
                    .foregroundStyle(Color.paired(0x177969, 0x82EDCE))
            } else if initials.isEmpty {
                Image(systemName: "person.fill")
            } else {
                Text(initials).font(.system(size: size * 0.41, weight: .medium, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.55).padding(3)
            }
        }
        .foregroundStyle(.white).frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: key) {
            guard let email, !email.isEmpty else {
                image = nil
                return
            }
            let requestKey = key
            let found = await portraits.image(email, brandDomain: brandDomain)
            if !Task.isCancelled {
                loadedKey = requestKey
                image = found
            }
        }
    }
}

extension Image {
    init(portrait: PortraitImage) {
        #if os(macOS)
            self.init(nsImage: portrait)
        #else
            self.init(uiImage: portrait)
        #endif
    }
}
