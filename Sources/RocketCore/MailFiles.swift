import Foundation
import UniformTypeIdentifiers

extension Envelope {
    package var visibleAttachments: [MailPart] { attachments.filter { $0.decoration != true } }
}

extension MailFile {
    package static let limit = 18_000_000

    package var part: MailPart {
        MailPart(id: id.uuidString, name: name, size: data.count, bytes: data, contentType: contentType)
    }

    // Never interpolate an untrusted incoming MIME header into a new message.
    var contentType: String {
        if let type = UTType(filenameExtension: (name as NSString).pathExtension)?.preferredMIMEType,
            type.matches(#"^[a-zA-Z0-9.+_-]+/[a-zA-Z0-9.+_-]+$"#),
            !type.hasPrefix("multipart/"), !type.hasPrefix("message/")
        {
            return type
        }
        return "application/octet-stream"
    }

    func encodedName() throws -> String {
        guard !name.trimmed.isEmpty, name.utf8.count <= 255, name != ".", name != "..",
            !name.unicodeScalars.contains(where: { $0.properties.isBidiControl }),
            name.rangeOfCharacter(from: .controlCharacters.union(.newlines).union(.init(charactersIn: "/\\"))) == nil,
            let encoded = name.addingPercentEncoding(
                withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "._-")))
        else { throw Problem("Rename the attachment using a short, single-line filename and try again.") }
        return encoded
    }

    package static func validate(_ files: [Self]) throws {
        var remaining = limit
        for file in files {
            _ = try file.encodedName()
            try checkSize(file.data.count, remaining: remaining, name: file.name)
            remaining -= file.data.count
        }
    }

    package static func checkSize(_ size: Int, remaining: Int, name: String) throws {
        guard size >= 0, size <= remaining else {
            throw Problem("“\(name)” won’t fit. Attach up to 18 MB per message, or share a link instead.")
        }
    }

    /// Snapshot the bytes, never a path or a mapped view into a mutable file. Bound the
    /// read even if another process is appending to the file during the import.
    package static func read(_ url: URL, remaining: Int) throws -> Self {
        guard url.isFileURL, url.host().map({ $0 == "localhost" || $0.isEmpty }) ?? true else {
            throw Problem("Choose a local file.")
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let name = url.lastPathComponent
        var url = url
        url.removeAllCachedResourceValues()
        let attributes = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey])
        if attributes.isDirectory == true {
            throw Problem("Compress “\(name)”, then attach the ZIP file.")
        }
        guard attributes.isRegularFile == true, let size = attributes.fileSize else {
            throw Problem("“\(name)” isn’t a regular file. Choose the original file instead.")
        }
        try checkSize(size, remaining: remaining, name: name)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: remaining + 1) ?? Data()
        guard data.count == size else { throw Problem("“\(name)” changed while being attached. Try again.") }
        return Self(name: name, data: data)
    }
}
