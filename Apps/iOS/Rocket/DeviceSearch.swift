import NaturalLanguage
import RocketCore

/// SemanticSearch creates and uses this encoder on its own actor.
private final class DeviceEncoder: SearchEncoder {
    private let embedding: NLEmbedding
    var dimensions: Int { embedding.dimension }
    var modelID: String { "NL-en-sentence-\(embedding.revision)" }

    init?() {
        guard let embedding = NLEmbedding.sentenceEmbedding(for: .english) else { return nil }
        self.embedding = embedding
    }

    func vector(for text: String) -> [Float]? {
        embedding.vector(for: text)?.map(Float.init)
    }
}

extension Model {
    func setSemanticSearch(_ enabled: Bool) {
        guard !removingSearch else { return }
        indexJob?.cancel()
        indexing = nil
        related = [:]
        searchReady = false
        searchRevision &+= 1
        searchFailure = nil
        semantic = enabled ? SemanticSearch { DeviceEncoder() } : nil
        db.preferences.semanticSearch = enabled
    }

    func removeSearch() async {
        guard writable, !removingSearch else { return }
        setSemanticSearch(false)
        removingSearch = true
        defer { removingSearch = false }
        await indexJob?.value
        do { try await writer.clearEmbeddings() } catch {
            searchFailure = "Couldn’t remove the search index. \(error.localizedDescription)"
        }
    }
}
