import Foundation
import FoundationModels
import RocketCore

extension Model {
    struct OutreachScan: Equatable {
        let cursors: [String: String]
        let engine: TriageEngine
    }

    var outreachScan: OutreachScan? {
        guard canPrepareMail, db.canTriageExistingMail,
            decisions.existingMail?.stopped != true
        else { return nil }
        let ready = db.activeMailboxes.filter { !$0.importing && !keychainRequired.contains($0.id) }
        guard !ready.isEmpty else { return nil }
        return OutreachScan(
            cursors: Dictionary(uniqueKeysWithValues: ready.map { ($0.email, $0.cursor) }),
            engine: db.preferences.triage)
    }

    func reviewOutreach(
        available: Bool = SystemLanguageModel.default.isAvailable,
        check: @Sendable (String) async throws -> Bool = PitchFilter.isPitch
    ) async {
        guard available, let scan = outreachScan else { return }
        let inputs = await db.outreachCandidates(
            since: clock.addingTimeInterval(-30 * 86400), contacts: Set(photos.contacts.map(\.email)))
        for input in inputs where scan.cursors[input.account] != nil {
            guard !Task.isCancelled, scan == outreachScan else { return }
            let match: Bool
            do {
                match = try await check(input.text)
            } catch is CancellationError {
                return
            } catch let error where AppleTriage.isMessageIssue(error) {
                // Leave it visible without retrying the same refusal on every sync.
                match = false
            } catch {
                continue
            }
            guard !Task.isCancelled, scan == outreachScan else { return }
            let photos = self.photos
            db.applyOutreach(match, for: input, contacts: Set(photos.contacts.map(\.email)))
        }
    }
}
