import Foundation
import RocketCore

extension Model {
    func classify(_ ids: Set<String>) {
        guard !ids.isEmpty, db.preferences.triageSources?.isEmpty == false else { return }
        let inputs = db.items.filter { ids.contains($0.id) }.sorted { $0.date > $1.date }.compactMap {
            db.candidate($0)
        }
        decisions.submit(
            inputs, current: { [weak self] input in self?.db.isCurrent(input) == true },
            deliver: { [weak self] input, result in self?.applyDecision(result, for: input) })
    }

    private func applyDecision(_ result: InboxDecision, for input: DecisionInput) {
        let photos = self.photos
        db.apply(result, for: input, contacts: photos.loading ? nil : Set(photos.contacts.map(\.email)))
    }

    func triageExistingMail(_ inputs: [DecisionInput], automatic: Bool = false) throws {
        guard writable else { throw Problem("The inbox must be writable to start triage.") }
        // Reuse the same protection index for all checks against one inbox snapshot.
        var generation = -1
        var protection: MailProtection?
        try decisions.submitExistingMail(
            inputs, automatic: automatic,
            isHidden: { [weak self] in self?.lookup($0.id)?.bucket == .hidden },
            current: { [weak self] input in
                guard let self, self.writable else { return false }
                if self.db.preferences.triage.runsOnMac {
                    return self.db.isCurrent(input) && self.conversations.discussions[input.id] == nil
                        && self.conversations.parent[input.id] == nil
                }
                if generation != self.dbGeneration {
                    protection = MailProtection(conversationsIn: self.db)
                    generation = self.dbGeneration
                }
                guard let protection else { return false }
                return self.db.canStillTriage(input, protectedBy: protection)
            },
            deliver: { [weak self] input, result in self?.applyDecision(result, for: input) })
    }

    #if os(macOS)
        func draftReply(_ item: Item, instruction: String) {
            guard item.source == .gmail, jobs[item.id] == nil, !instruction.trimmed.isEmpty else { return }
            let prefs = db.preferences
            let source = prefs.agent
            let path = prefs.paths[source.rawValue] ?? ""
            let prompt = Agent.draftPrompt(item: item, instruction: instruction, voice: prefs.voice)
            jobs[item.id] = Task {
                defer { jobs[item.id] = nil }
                do {
                    let result = try await Agent.run(source, path: path, prompt: prompt)
                    try Task.checkCancellation()
                    edit(item.id) {
                        if $0.draft == item.draft && $0.revision == item.revision {
                            $0.draft = result
                            $0.draftedBy = source.rawValue
                        } else {
                            $0.notes.append(Post(source.rawValue, result))
                        }
                    }
                    if route.thread != item.id { notify("\(source.rawValue) finished · \(item.title)") }
                } catch {
                    if !Task.isCancelled { self.error = error.localizedDescription }
                }
            }
        }
    #endif
}
