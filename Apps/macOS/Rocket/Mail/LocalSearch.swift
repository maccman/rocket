import Foundation
import RocketCore
import RocketMetal

extension Model {
    func downloadSearch() {
        guard writable, searchTransfer == nil, !removingSearch, searchRemovalFailure == nil, semantic == nil else {
            return
        }
        searchFailure = nil
        searchDownload = 0
        searchTransfer = Task {
            defer {
                searchDownload = nil
                searchTransfer = nil
                searchInstalled = searchFile.installed
            }
            do {
                try await searchFile.download { fraction in await self.downloadProgress(fraction) }
                try Task.checkCancellation()
                setSemanticSearch(true)
            } catch {
                if !Task.isCancelled {
                    searchFailure = "Couldn’t download MiniLM. Check your connection and disk space."
                }
            }
        }
    }

    private func downloadProgress(_ fraction: Double) { searchDownload = fraction }

    func setSemanticSearch(_ enabled: Bool) {
        guard !removingSearch else { return }
        indexJob?.cancel()
        indexing = nil
        related = [:]
        searchReady = false
        searchRevision &+= 1
        searchFailure = nil
        searchInstalled = searchFile.installed
        semantic = enabled && searchInstalled ? SemanticSearch { [file = searchFile.url] in MiniLM(file: file) } : nil
        db.preferences.semanticSearch = semantic != nil
        if enabled && !searchInstalled { searchFailure = "MiniLM is missing. Download it again to search by meaning." }
    }

    // Also offer removal after a manually deleted or damaged model file.
    var canRemoveSearch: Bool {
        searchInstalled || FileManager.default.fileExists(atPath: searchFile.url.path) || store.hasEmbeddings
    }

    func removeSearch() async {
        guard writable, searchTransfer == nil, !removingSearch else { return }
        setSemanticSearch(false)
        searchRemovalFailure = nil
        removingSearch = true
        defer {
            searchInstalled = searchFile.installed
            removingSearch = false
        }
        // An interrupted pass can still enqueue its last batch. Drain it before
        // clearing the cache on the same serial queue that writes those batches.
        await indexJob?.value
        do {
            try await writer.clearEmbeddings()
            try searchFile.remove()
        } catch { searchRemovalFailure = "Couldn’t remove MiniLM. \(error.localizedDescription)" }
    }

}
