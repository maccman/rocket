import AppKit
import SwiftUI

/// The original nine glyphs share one transparent source sheet and a common stroke width.
/// These optical centers are in the source image's top-left pixel coordinates.
enum SidebarIcon: CaseIterable {
    case inbox, newsletters, updates, people, later, archive, search, connections, settings

    private var center: (Int, Int)? {
        switch self {
        case .inbox: (222, 249)
        case .newsletters, .updates: nil
        case .people: (1030, 240)
        case .later: (626, 642)
        case .archive: (1031, 641)
        case .search: (209, 1039)
        case .connections: (622, 1046)
        case .settings: (1033, 1046)
        }
    }

    @MainActor private static let templates: [Self: NSImage] = {
        let url =
            Bundle.main.url(forResource: "Sidebar", withExtension: "png")
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(
                "Resources/Sidebar.png")
        guard let data = try? Data(contentsOf: url), let sheet = NSBitmapImageRep(data: data)?.cgImage else {
            return [:]
        }
        var result: [Self: NSImage] = [:]
        for icon in allCases {
            guard let (x, y) = icon.center else { continue }
            let tile = CGRect(x: x - 164, y: y - 164, width: 328, height: 328)
            guard let glyph = sheet.cropping(to: tile) else { continue }
            // Cache the two display scales. Directly sampling a large mask at 16 pt
            // can turn a thin line into a broken or uneven stroke on a 1x screen.
            let image = NSImage(size: NSSize(width: 16, height: 16))
            for pixels in [16, 32] {
                guard
                    let context = CGContext(
                        data: nil, width: pixels, height: pixels,
                        bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { continue }
                context.interpolationQuality = .high
                context.draw(glyph, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
                guard let bitmap = context.makeImage() else { continue }
                let representation = NSBitmapImageRep(cgImage: bitmap)
                representation.size = image.size
                image.addRepresentation(representation)
            }
            image.isTemplate = true
            result[icon] = image
        }
        return result
    }()

    @MainActor var image: some View {
        Group {
            switch self {
            case .newsletters: Image(systemName: "newspaper")
            case .updates: Image(systemName: "bell")
            default: Image(nsImage: Self.templates[self] ?? NSImage()).renderingMode(.template)
            }
        }
        .font(.system(size: 14))
        .symbolVariant(.none)
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}
