import AppKit
import RocketCore
import SwiftUI
import UniformTypeIdentifiers

enum AttachmentSource {
    case local(URL)
    case drop(NSItemProvider)
    case promises([NSFilePromiseReceiver])
    case image(Data, UTType)
    case received(MailAttachment)

    @MainActor static func choose() -> [Self] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Attach"
        return panel.runModal() == .OK ? panel.urls.map(Self.local) : []
    }

    @MainActor static func paste(from board: NSPasteboard) -> [Self] {
        if board.availableType(from: [.fileURL]) != nil,
            let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
            !urls.isEmpty
        {
            return urls.map(Self.local)
        }
        // HTML and rich text can also advertise a rendered image. Leave those to the editor.
        guard board.availableType(from: [.string, .rtf, .html, .URL]) == nil else { return [] }
        for type in [UTType.png, .jpeg, .tiff] {
            if let data = board.data(forType: .init(type.identifier)) { return [.image(data, type)] }
        }
        return []
    }

    @MainActor func load(remaining: Int, store: AttachmentStore) async throws -> [MailFile] {
        switch self {
        case .promises(let receivers):
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: folder) }
            let (stream, continuation) = AsyncThrowingStream<URL, Error>.makeStream()
            defer { continuation.finish() }
            for receiver in receivers {
                receiver.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: .main) {
                    url, error in
                    if let error { continuation.finish(throwing: error) } else { continuation.yield(url) }
                }
            }
            var files = [MailFile]()
            var available = remaining
            let count = receivers.reduce(0) { $0 + max(1, $1.fileTypes.count) }
            for try await url in stream.prefix(count) {
                let file = try await Self.read(url, remaining: available)
                files.append(file)
                available -= file.data.count
            }
            try Task.checkCancellation()
            return files
        case .local(let url):
            return [try await Self.read(url, remaining: remaining)]
        case .image(let bytes, let type):
            return [try await Self.pastedImage(bytes, type: type)]
        case .received(let file):
            try MailFile.checkSize(file.part.size, remaining: remaining, name: file.name)
            return [MailFile(name: file.name, data: try await store.bytes(for: file))]
        case .drop(let provider):
            return [try await Self.dropped(provider, remaining: remaining)]
        }
    }

    @MainActor private static func dropped(_ provider: NSItemProvider, remaining: Int) async throws -> MailFile {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            let data: Data = try await withCheckedThrowingContinuation { continuation in
                provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, error in
                    if let data {
                        continuation.resume(returning: data)
                    } else {
                        continuation.resume(throwing: error ?? Problem("Couldn’t read the dropped file."))
                    }
                }
            }
            guard let url = URL(dataRepresentation: data, relativeTo: nil) else {
                throw Problem("Couldn’t read the dropped file.")
            }
            return try await Self.read(url, remaining: remaining)
        }
        let type = UTType.image
        let name = provider.suggestedName
        // The URL for a promised file is only valid inside the completion handler.
        return try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                continuation.resume(
                    with: Result {
                        guard let url else { throw error ?? Problem("Couldn’t load the dropped attachment.") }
                        var file = try MailFile.read(url, remaining: remaining)
                        if let name, !name.isEmpty, !(name as NSString).pathExtension.isEmpty { file.name = name }
                        return file
                    })
            }
        }
    }

    @concurrent private static func read(_ url: URL, remaining: Int) async throws -> MailFile {
        try MailFile.read(url, remaining: remaining)
    }

    @concurrent private static func pastedImage(_ bytes: Data, type: UTType) async throws -> MailFile {
        if type == .tiff {
            guard let rep = NSBitmapImageRep(data: bytes), let png = rep.representation(using: .png, properties: [:])
            else { throw Problem("Couldn’t paste this image. Try saving it as a file first.") }
            return MailFile(name: "Pasted Image.png", data: png)
        }
        return MailFile(name: type == .jpeg ? "Pasted Image.jpg" : "Pasted Image.png", data: bytes)
    }
}
