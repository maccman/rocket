import RocketCore
import SwiftUI

/// Serialize drops (including one Open URL event per Dock file). Commit a batch only
/// after all of its copies pass validation and the destination is still editable.
@MainActor @Observable final class AttachmentImport {
    private(set) var job: Task<Void, Never>?
    private var queue: [() async -> Void] = []
    private(set) var issue: String?
    var busy: Bool { job != nil }
    var blocksSend: Bool { busy || issue != nil }

    func cancel() {
        queue.removeAll()
        job?.cancel()
        job = nil
        issue = nil
    }

    func add(
        _ sources: [AttachmentSource], store: AttachmentStore, files: @escaping () -> [MailFile],
        commit: @escaping ([MailFile]) throws -> Void
    ) {
        guard !sources.isEmpty else { return }
        if !busy { issue = nil }
        queue.append { [self] in
            do {
                let original = files()
                var result = original
                var remaining = MailFile.limit - original.reduce(0) { $0 + $1.data.count }
                for source in sources {
                    try Task.checkCancellation()
                    for var file in try await source.load(remaining: remaining, store: store) {
                        try MailFile.checkSize(file.data.count, remaining: remaining, name: file.name)
                        if case .image = source {
                            let ext = (file.name as NSString).pathExtension
                            var number = 1
                            while result.contains(where: { $0.name == file.name }) {
                                number += 1
                                file.name = "Pasted Image \(number).\(ext)"
                            }
                        } else if original.contains(where: { $0.name == file.name && $0.data == file.data }) {
                            // A second drop of the same copy should not send it twice.
                            continue
                        }
                        remaining -= file.data.count
                        result.append(file)
                    }
                }
                try Task.checkCancellation()
                if result.count == original.count { return }
                try MailFile.validate(result)
                guard files() == original else { throw Problem("The attachments changed. Try adding the files again.") }
                try commit(result)
            } catch {
                if !Task.isCancelled { issue = "No files added. " + error.localizedDescription }
            }
        }
        guard !busy else { return }
        job = Task {
            while !Task.isCancelled, !queue.isEmpty {
                let next = queue.removeFirst()
                await next()
            }
            if !Task.isCancelled { job = nil }
        }
    }
}
