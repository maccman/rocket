import Foundation
import RocketCore
import UniformTypeIdentifiers

#if os(macOS)
    import CoreServices
#endif

struct MailAttachment: Identifiable, Sendable {
    let account: String
    let message: String
    let part: MailPart
    var connection: Connection?

    var id: String { Data([account, message, part.id, part.name].joined(separator: "\0").utf8).sha256Hex }
    var name: String {
        let leaf = (part.name as NSString).lastPathComponent
            .components(separatedBy: CharacterSet.controlCharacters.union(.init(charactersIn: ":/\\"))).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !leaf.isEmpty, !leaf.hasPrefix("."), leaf.utf8.count <= 240 else { return "Attachment" }
        return leaf
    }
    var type: UTType {
        UTType(filenameExtension: (name as NSString).pathExtension)
            ?? part.contentType.flatMap { UTType(mimeType: $0) } ?? .data
    }
    var photo: Bool { type.conforms(to: .image) && !type.conforms(to: .svg) }
    var automatic: Bool { (photo || type == .pdf) && (1...8_000_000).contains(part.size) && part.decoration != true }
    var size: String { ByteCountFormatter.string(fromByteCount: Int64(part.size), countStyle: .file) }

    func checked(_ data: Data) throws -> Data {
        guard part.size == 0 || data.count == part.size else {
            throw Problem("Couldn’t download all of “\(name)”. Try again.")
        }
        return data
    }
}

/// Private, session-only LRU. A thumbnail, a preview and a drag share one download.
@MainActor final class AttachmentStore {
    typealias Loader = @Sendable (MailAttachment) async throws -> Data
    static let defaultLimit = 100_000_000
    private let limit: Int
    private let load: Loader
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("Rocket-" + UUID().uuidString)
    private var pending = [String: (account: String, task: Task<URL, Error>)]()
    private var entries: [(id: String, account: String, url: URL, size: Int)] = []
    private var generations = [String: UUID]()
    private var thumbnails = 0

    convenience init(access: AccountAccess, limit: Int = AttachmentStore.defaultLimit) {
        self.init(limit: limit) { attachment in
            if let bytes = attachment.part.bytes { return bytes }
            guard let connection = attachment.connection else { throw Problem("Account disconnected.") }
            let api = try await access.service(for: connection)
            return try await api.download(attachment.part, post: attachment.message)
        }
    }

    init(limit: Int = AttachmentStore.defaultLimit, load: @escaping Loader) {
        self.limit = limit
        self.load = load
    }

    func generation(for account: String) -> UUID {
        if let current = generations[account] { return current }
        let current = UUID()
        generations[account] = current
        return current
    }

    func clear(account: String? = nil) {
        for (id, download) in pending where account == nil || download.account == account {
            download.task.cancel()
            pending[id] = nil
        }
        if let account {
            generations[account] = nil
            entries.removeAll { entry in
                guard entry.account == account else { return false }
                try? FileManager.default.removeItem(at: entry.url.deletingLastPathComponent())
                return true
            }
        } else {
            generations.removeAll()
            entries.removeAll()
            try? FileManager.default.removeItem(at: root)
        }
    }

    func url(for file: MailAttachment, automatic: Bool = false, generation expected: UUID? = nil) async throws -> URL {
        let key = file.id
        let version = expected ?? generation(for: file.account)
        if automatic {
            guard file.automatic else { throw CancellationError() }
            while thumbnails >= 3 { try await Task.sleep(for: .milliseconds(80)) }
        }
        try Task.checkCancellation()
        guard version == generations[file.account] else { throw CancellationError() }
        if let i = entries.firstIndex(where: { $0.id == key }) {
            let entry = entries.remove(at: i)
            if FileManager.default.fileExists(atPath: entry.url.path) {
                entries.append(entry)
                return entry.url
            }
        }
        if let download = pending[key] { return try await download.task.value }
        guard file.part.size <= limit else {
            throw Problem("This attachment is too large to preview. Use Save As instead.")
        }
        if automatic { thumbnails += 1 }
        let folder = root.appendingPathComponent(UUID().uuidString)
        let task = Task {
            let bytes = try await file.checked(load(file))
            try Task.checkCancellation()
            guard bytes.count <= limit else { throw Problem("This file is too large to preview.") }
            let url = folder.appendingPathComponent(file.name)
            do {
                try await Self.write(bytes, to: url, temporary: true)
                try Task.checkCancellation()
                while entries.reduce(bytes.count, { $0 + $1.size }) > limit, !entries.isEmpty {
                    try? FileManager.default.removeItem(at: entries.removeFirst().url.deletingLastPathComponent())
                }
                entries.append((key, file.account, url, bytes.count))
                return url
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
        }
        pending[key] = (file.account, task)
        defer {
            if generations[file.account] == version { pending[key] = nil }
            if automatic { thumbnails -= 1 }
        }
        return try await task.value
    }

    /// Reserve names by writing without replacement, including when another process
    /// creates a matching file while Gmail is downloading.
    func saveAll(_ files: [MailAttachment], to directory: URL) async throws {
        let versions = files.map { generation(for: $0.account) }
        for (index, file) in files.enumerated() {
            guard generation(for: file.account) == versions[index] else { throw CancellationError() }
            let name = file.name as NSString
            var destination = directory.appendingPathComponent(file.name)
            var number = 1
            do {
                let data = try await bytes(for: file)
                while true {
                    try Task.checkCancellation()
                    guard generation(for: file.account) == versions[index] else { throw CancellationError() }
                    do {
                        try await Self.write(data, to: destination, temporary: false, replace: false)
                        break
                    } catch CocoaError.fileWriteFileExists {
                        number += 1
                        destination = directory.appendingPathComponent(name.deletingPathExtension + " \(number)")
                        if !name.pathExtension.isEmpty { destination.appendPathExtension(name.pathExtension) }
                    }
                }
            } catch is CancellationError { throw CancellationError() } catch {
                throw Problem(
                    "Saved \(index) of \(files.count) files. Couldn’t save “\(file.name)”. \(error.localizedDescription)"
                )
            }
        }
    }

    func bytes(for file: MailAttachment) async throws -> Data {
        if let bytes = file.part.bytes { return try file.checked(bytes) }
        let version = generation(for: file.account)
        let data: Data
        if file.part.size > limit {
            data = try await load(file)
        } else {
            let url = try await url(for: file)
            data = try await Self.read(url)
        }
        guard version == generations[file.account] else { throw CancellationError() }
        return try file.checked(data)
    }

    func save(_ file: MailAttachment, to destination: URL) async throws {
        let data = try await bytes(for: file)
        try await Self.write(data, to: destination, temporary: false)
    }

    @concurrent private static func read(_ url: URL) async throws -> Data {
        try Data(contentsOf: url)
    }

    @concurrent private static func write(_ bytes: Data, to url: URL, temporary: Bool, replace: Bool = true)
        async throws
    {
        try Task.checkCancellation()
        if temporary {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        }
        var options: Data.WritingOptions = replace ? .atomic : .withoutOverwriting
        #if os(iOS)
            options.insert(.completeFileProtection)
        #endif
        try bytes.write(to: url, options: options)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #if os(macOS)
            try (url as NSURL).setResourceValue(
                [
                    kLSQuarantineAgentNameKey as String: "Rocket",
                    kLSQuarantineTypeKey as String: kLSQuarantineTypeEmailAttachment,
                ],
                forKey: .quarantinePropertiesKey)
        #endif
    }
}
