import RocketCore

// Refresh a running query as the index fills without clearing its current selection.
struct SearchRefresh<Request: Equatable>: Equatable {
    let request: Request
    let revision: Int
}

extension Model {
    struct LocalResults {
        var items: [Item]
        var related: [String: RelatedMessage] = [:]
    }

    /// Append only after all literal results fit. A semantic hit never takes
    /// a sender's place, changes the order of paged results or repeats a thread.
    func localSearch(
        _ query: String, filters: InboxFilters, limit: Int, scope: InboxSearch.Scope? = nil
    ) async throws -> LocalResults {
        let inbox = db
        let index = conversations
        let generation = dbGeneration
        let words = try await finder.find(
            query, in: inbox, generation: generation, filters: filters, index: index, limit: limit, scope: scope,
            edits: literalEdits)
        guard generation == dbGeneration else { throw CancellationError() }
        literalEdits = .init(since: generation)
        var result = LocalResults(items: words)
        // Model startup must never hold up a literal lookup.
        guard let semantic, searchReady, !query.isEmpty, words.count < limit else { return result }
        let additional = try await semantic.related(
            query, in: inbox, index: index, filters: filters, scope: scope ?? .all,
            excluding: Set(words.map(\.id)), limit: limit - words.count)
        guard generation == dbGeneration else { throw CancellationError() }
        guard self.semantic === semantic else { return result }
        for (item, match) in additional {
            result.items.append(item)
            result.related[item.id] = match
        }
        return result
    }

    func scheduleIndex() {
        // Local-only edits leave the running pass and its progress callbacks valid.
        semanticGeneration &+= 1
        guard semantic != nil else { return }
        #if INBOX_BENCHMARK
            indexSchedules += 1
        #endif
        let previous = indexJob
        previous?.cancel()
        indexJob = Task(priority: .utility) { [weak self] in
            await previous?.value
            // Coalesce imports and edits, and let the debounced save run first.
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            await self?.indexMessages()
        }
    }

    func indexMessages() async {
        guard let semantic else { return }
        let generation = semanticGeneration
        do {
            guard await semantic.available else {
                guard !Task.isCancelled, self.semantic === semantic else { return }
                setSemanticSearch(false)
                #if os(macOS)
                    searchFailure = "MiniLM couldn’t be verified or opened. Download it again."
                #else
                    searchFailure =
                        "The English language model isn’t available on this device. You can still search by keyword."
                #endif
                return
            }
            try await semantic.update(db, writer: writable ? writer : nil) { [weak self] done, total in
                await self?.indexProgress(done, total, generation: generation)
            }
            guard !Task.isCancelled, generation == semanticGeneration, self.semantic === semantic else { return }
            indexing = nil
            if !searchReady {
                searchReady = true
                searchRevision &+= 1
            }
        } catch is CancellationError {} catch {
            guard self.semantic === semantic else { return }
            setSemanticSearch(false)
            searchFailure = error.localizedDescription
        }
    }

    private func indexProgress(_ done: Int, _ total: Int, generation: Int) {
        guard !Task.isCancelled, generation == semanticGeneration else { return }
        indexing = done < total ? (done, total) : nil
        if done > 0 {
            searchReady = true
            searchRevision &+= 1
        }
    }
}
