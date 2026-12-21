import PhotosUI
import RocketCore
import SwiftUI

enum LocalPaths {
    #if DEBUG
        static var testID: UUID? {
            ProcessInfo.processInfo.environment["ROCKET_TEST_INBOX"].flatMap(UUID.init(uuidString:))
        }
    #endif

    static var support: URL {
        #if DEBUG
            if let testID {
                return URL.temporaryDirectory.appending(path: testID.uuidString, directoryHint: .isDirectory)
            }
        #endif
        return URL.applicationSupportDirectory.appending(path: "Rocket", directoryHint: .isDirectory)
    }

    static func prepare(_ folder: URL) throws {
        var directory = folder
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete])
        var resources = URLResourceValues()
        resources.isExcludedFromBackup = true
        try directory.setResourceValues(resources)
    }
}

extension Color {
    static func paired(_ light: Int, _ dark: Int) -> Color {
        Color(
            uiColor: UIColor { traits in
                let hex = traits.userInterfaceStyle == .dark ? dark : light
                return UIColor(
                    red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                    blue: CGFloat(hex & 255) / 255, alpha: 1)
            })
    }

    static let paper = Color(uiColor: .systemBackground)
    static let letterBlue = Color(uiColor: .systemBlue)
    static let teamGreen = paired(0x00774B, 0x74E6BE)
}

// Read while the picker owns the temporary file. Reuse the same size and name checks as Files.
private struct PickedPhoto: Transferable {
    let file: MailFile
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            PickedPhoto(file: try MailFile.read(received.file, remaining: MailFile.limit))
        }
    }
}

enum AttachmentSource {
    case local(URL)
    case image(PhotosPickerItem)
    case received(MailAttachment)

    @MainActor func load(remaining: Int, store: AttachmentStore) async throws -> [MailFile] {
        switch self {
        case .local(let url):
            return try await Task.detached(priority: .userInitiated) {
                [try MailFile.read(url, remaining: remaining)]
            }.value
        case .image(let item):
            guard let photo = try await item.loadTransferable(type: PickedPhoto.self) else {
                throw Problem("Choose a photo available on this device.")
            }
            return [photo.file]
        case .received(let file):
            try MailFile.checkSize(file.part.size, remaining: remaining, name: file.name)
            return [MailFile(name: file.name, data: try await store.bytes(for: file))]
        }
    }
}

/// Reuse the Mac artwork as loose bundle resources, including the @2x-only images.
enum Artwork {
    static let rocket = png("icon")
    static let dawn = png("Welcome@2x")
    static let dusk = png("WelcomeDark@2x")
    static let signInLight = png("GoogleSignInLight@2x")
    static let signInDark = png("GoogleSignInDark@2x")

    private static func png(_ name: String) -> Image {
        guard let path = Bundle.main.path(forResource: name, ofType: "png"),
            let image = UIImage(contentsOfFile: path)
        else { return Image(systemName: "envelope") }
        return Image(uiImage: image)
    }
}
