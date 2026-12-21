import Foundation

/// Only these single-file skills belong to Rocket. A sync never mirrors or deletes a directory.
package enum InboxSkill: String, CaseIterable, Identifiable, Sendable {
    case notify = "rocket-notify"
    case scheduled = "rocket-scheduled-report"
    case inbox = "rocket-inbox"
    case mail = "rocket-mail"
    package var id: String { rawValue }

    package var isReport: Bool {
        switch self {
        case .notify, .scheduled: true
        case .inbox, .mail: false
        }
    }
}

package struct SkillCopy: Identifiable, Equatable, Sendable {
    package enum Status: String, Sendable {
        case missing = "Not installed"
        case current = "Up to date"
        case outdated = "Update available"
        case edited = "Locally edited"
        case different = "Different copy"
        case blocked = "Unavailable"
    }
    package let skill: InboxSkill
    package let status: Status
    package let local: String?
    package let bundled: String?
    package let target: URL
    package let issue: String?
    package var id: String { skill.id }
    package var canSync: Bool {
        status != .blocked && status != .current
    }
    package var overwrites: Bool { canSync && local != nil }
}

package struct SkillLibrary: Sendable {
    package let source: URL
    package let destination: URL
    package let support: URL

    package init(source: URL, destination: URL, support: URL) {
        self.source = source.standardizedFileURL
        self.destination = destination.standardizedFileURL
        self.support = support.standardizedFileURL
    }

    private var manager: FileManager { .default }
    package var backups: URL { support.appendingPathComponent("Skill Backups", isDirectory: true) }
    private func digest(_ data: Data) -> String {
        data.sha256Hex
    }

    private func receipt(_ target: URL) -> URL {
        support.appendingPathComponent("Skill Receipts", isDirectory: true)
            .appendingPathComponent(digest(Data(target.path.utf8)))
    }

    private static func file(_ skill: InboxSkill, at folder: URL) -> URL {
        folder.appendingPathComponent(skill.id, isDirectory: true).appendingPathComponent("SKILL.md")
    }

    /// lstat-style inspection catches even dangling symbolic links.
    private func exists(_ url: URL, type: FileAttributeType) throws -> Bool {
        let attrs: [FileAttributeKey: Any]
        do {
            attrs = try manager.attributesOfItem(atPath: url.path)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return false
        }
        guard attrs[.type] as? FileAttributeType == type else {
            throw Problem("Check \(url.path). Rocket skips symbolic links and unexpected file types.")
        }
        if type == .typeRegular, (attrs[.size] as? NSNumber)?.intValue ?? 0 > 1_000_000 {
            throw Problem("This file exceeds 1 MB. Review it in Finder.")
        }
        return true
    }

    private func localData(_ target: URL) throws -> Data? {
        guard try exists(destination, type: .typeDirectory),
            try exists(target.deletingLastPathComponent(), type: .typeDirectory),
            try exists(target, type: .typeRegular)
        else { return nil }
        return try Data(contentsOf: target)
    }

    private static func bundledData(_ skill: InboxSkill, in source: URL) throws -> Data {
        let url = file(skill, at: source)
        let data = try Data(contentsOf: url)
        guard String(data: data, encoding: .utf8)?.hasPrefix("---\nname: \(skill.id)\n") == true else {
            throw Problem("The bundled skill \(skill.id) is invalid.")
        }
        return data
    }

    /// Clients without a known skills directory can use the instructions as a prompt.
    package static func inboxInstructions(in source: URL) throws -> String {
        let text = String(decoding: try bundledData(.inbox, in: source), as: UTF8.self)
        let incomplete = Problem("The bundled inbox skill is incomplete.")
        guard let end = text.range(of: "\n---\n") else { throw incomplete }
        let body = String(text[end.upperBound...]).trimmed
        guard !body.isEmpty else { throw incomplete }
        return body
    }

    package func inspect(_ skill: InboxSkill) -> SkillCopy {
        let target = Self.file(skill, at: destination)
        do {
            let origin = try Self.bundledData(skill, in: source)
            let local = try localData(target).map(digest)
            let bundled = digest(origin)
            let last = try? String(contentsOf: receipt(target), encoding: .utf8)
            let status: SkillCopy.Status
            if local == nil {
                status = .missing
            } else if local == bundled {
                status = .current
            } else if last == nil {
                status = .different
            } else if local == last {
                status = .outdated
            } else {
                status = .edited
            }
            return SkillCopy(skill: skill, status: status, local: local, bundled: bundled, target: target, issue: nil)
        } catch {
            return SkillCopy(
                skill: skill, status: .blocked, local: nil, bundled: nil, target: target,
                issue: error.localizedDescription)
        }
    }

    package func scan() -> [SkillCopy] {
        InboxSkill.allCases.map(inspect)
    }

    /// Bind approval to the exact folder and bytes shown in the confirmation dialog.
    /// Only changed SKILL.md files get a new version. Backups stay outside agent discovery paths.
    @discardableResult
    package func sync(_ selection: [SkillCopy], overwrite: Bool = false) throws -> URL? {
        let updates = selection.filter { $0.status != .current }
        guard !updates.isEmpty else { return nil }
        let backup = backups.appendingPathComponent(
            "\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString)", isDirectory: true)
        let changed = Problem("A skill changed since you checked it. Refresh and review the current files.")
        for copy in updates {
            guard copy.canSync, inspect(copy.skill) == copy else { throw changed }
            guard overwrite || !copy.overwrites else { throw Problem("Confirm before replacing local skills.") }
        }
        for copy in updates {
            let data = try Self.bundledData(copy.skill, in: source)
            let old = try localData(copy.target)
            guard digest(data) == copy.bundled, old.map(digest) == copy.local else { throw changed }
            if let old {
                let save = Self.file(copy.skill, at: backup)
                try makeFolder(save.deletingLastPathComponent())
                try old.write(to: save, options: .withoutOverwriting)
            }
            try makeFolder(copy.target.deletingLastPathComponent())
            let record = receipt(copy.target)
            try makeFolder(record.deletingLastPathComponent())
            guard try localData(copy.target).map(digest) == copy.local else { throw changed }
            try data.write(to: copy.target, options: old == nil ? .withoutOverwriting : .atomic)
            try Data(digest(data).utf8).write(to: record, options: .atomic)
        }
        return updates.contains(where: { $0.overwrites }) ? backup : nil
    }

    private func makeFolder(_ folder: URL) throws {
        try manager.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
}
