import Foundation

extension Persistence {
    package var rejectedReports: URL { url.deletingLastPathComponent().appendingPathComponent("Rejected Reports") }

    package func retryRejected() throws {
        let fm = FileManager.default
        let folder = url.deletingLastPathComponent().appendingPathComponent("Reports")
        guard try rejectedReports.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
            try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true
        else { throw Problem("Use local report folders.") }
        for file in try fm.contentsOfDirectory(at: rejectedReports, includingPropertiesForKeys: nil) {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                file.lastPathComponent.matches(
                    #"^(notice-[0-9a-fA-F-]{36}\.json|(claude|codex)-[0-9a-fA-F-]{36}\.txt)$"#)
            else { continue }
            try fm.moveItem(at: file, to: folder.appendingPathComponent(file.lastPathComponent))
        }
    }

    /// Import text only. Never pass a report to a CLI as a command or auto-draft it.
    package func reports(rejected: () -> Void = {}) throws -> [URL: Item] {
        let folder = url.deletingLastPathComponent().appendingPathComponent("Reports")
        guard FileManager.default.fileExists(atPath: folder.path) else { return [:] }
        guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw Problem("Rocket can’t read a linked Reports folder.")
        }
        let files = try FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .creationDateKey],
            options: .skipsHiddenFiles)
        var found = [URL: Item]()
        for file in files {
            func reject() throws {
                let fm = FileManager.default
                try fm.createDirectory(
                    at: rejectedReports, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                guard try rejectedReports.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                    throw Problem("Rocket can't move a report into a linked folder.")
                }
                try fm.moveItem(at: file, to: rejectedReports.appendingPathComponent(file.lastPathComponent))
                rejected()
            }
            let name = file.lastPathComponent
            let notice = name.matches(#"^notice-[0-9a-fA-F-]{36}\.json$"#)
            guard notice || name.matches(#"^(claude|codex)-[0-9a-fA-F-]{36}\.txt$"#),
                let values = try? file.resourceValues(forKeys: [
                    .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .creationDateKey,
                ]),
                values.isRegularFile == true, values.isSymbolicLink != true
            else { continue }
            guard (values.fileSize ?? .max) <= 1_000_000,
                let content = try? String(contentsOf: file, encoding: .utf8)
            else {
                try reject()
                continue
            }
            if notice {
                if let envelope = try? JSONDecoder().decode(AgentNotice.self, from: Data(content.utf8)) {
                    found[file] = try? envelope.item()
                }
                if found[file] == nil { try reject() }
                continue
            }
            let parts = content.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, !String(parts[0]).trimmed.isEmpty, !String(parts[1]).trimmed.isEmpty else {
                try reject()
                continue
            }
            let source: Source = name.hasPrefix("claude-") ? .claude : .codex
            let post = Post(source.rawValue, String(parts[1]).trimmed, at: values.creationDate ?? .now, id: name)
            var item = Item(
                id: "report:\(name)", source: source, sender: source.rawValue, title: String(parts[0].prefix(180)),
                context: "Report", posts: [post], destination: .agent)
            item.reason = "Local report for review"
            item.priority = 3
            found[file] = item
        }
        return found
    }
}
