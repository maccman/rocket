import Foundation

/// Names are shared across installations. Gmail assigns different IDs in each
/// mailbox. Only these three user labels belong to Rocket.
enum RocketLabel: String, Codable, CaseIterable, Sendable {
    case pinned = "Rocket/Pinned"
    case priority = "Rocket/Priority"
    case notPriority = "Rocket/Not Priority"
}

struct GmailLabels: Codable, Sendable, Equatable {
    private var ids = [RocketLabel: String]()

    static func isCustom(_ id: String) -> Bool {
        !id.isEmpty && !id.hasPrefix("CATEGORY_")
            && !["INBOX", "UNREAD", "SENT", "STARRED", "IMPORTANT", "DRAFT", "TRASH", "SPAM", "CHAT"].contains(id)
    }

    init() {}

    init(_ response: JSON) {
        for label in response["labels"].items where label["type"].text == "user" {
            guard let marker = RocketLabel(rawValue: label["name"].text) else { continue }
            let id = label["id"].text
            if Self.isCustom(id) { ids[marker] = id }
        }
    }

    subscript(_ marker: RocketLabel) -> String? {
        get { ids[marker] }
        set { ids[marker] = newValue }
    }

    var all: [String] { RocketLabel.allCases.compactMap { ids[$0] } }

    func pinned(in item: Item) -> [String] {
        guard let id = ids[.pinned] else { return [] }
        return item.posts.compactMap { $0.mail?.hints?.labelIDs?.contains(id) == true ? $0.id : nil }
    }

    func priority(in item: Item) -> Bool? {
        guard let labels = item.posts.last?.mail?.hints?.labelIDs else { return nil }
        if let id = ids[.notPriority], labels.contains(id) { return false }
        if let id = ids[.priority], labels.contains(id) { return true }
        return nil
    }
}

extension Item {
    func hasInboxMarker(_ labels: GmailLabels) -> Bool {
        posts.contains { $0.mail?.hints?.inbox == true }
            && (hasGmailStar || !labels.pinned(in: self).isEmpty || labels.priority(in: self) != nil)
    }
}

extension Service {
    func gmailLabels() async throws -> GmailLabels {
        try await GmailLabels(request(Self.google + "/labels", parameters: ["fields": "labels(id,name,type)"]))
    }

    /// Only an explicit action creates a missing label. Resolve by name again
    /// if another installation created the same label between list and create.
    private func ensure(_ marker: RocketLabel, in existing: GmailLabels) async throws -> GmailLabels {
        guard existing[marker] == nil else { return existing }
        do {
            let response = try await request(
                Self.google + "/labels",
                body: ["name": marker.rawValue, "labelListVisibility": "labelHide", "messageListVisibility": "hide"])
            var labels = existing
            let id = try response.required("id")
            guard GmailLabels.isCustom(id) else { throw Problem("Invalid Gmail label.") }
            labels[marker] = id
            return labels
        } catch let error as Problem {
            let refreshed = try await gmailLabels()
            guard refreshed[marker] != nil else { throw error }
            return refreshed
        }
    }

    package func applyGmailChange(
        _ change: GmailChange, stillPending: @Sendable () async -> Bool
    ) async throws -> GmailChangeResult? {
        // Verify the current names before writing. Never modify a renamed label.
        var labels: GmailLabels?
        if change.field == .pin || change.field == .priority {
            try validateGmailIDs(change.messages)
            let current = try await gmailLabels()
            if let marker = change.marker {
                guard await stillPending() else { return nil }
                labels = try await ensure(marker, in: current)
            } else {
                labels = current
            }
        }
        guard await stillPending() else { return nil }
        let (add, remove) = change.ids(in: labels ?? GmailLabels())
        let missing = try await modifyLabels(messages: change.messages, add: add, remove: remove)
        return GmailChangeResult(missing: missing, labels: labels)
    }
}

package struct GmailChangeResult: Sendable {
    package let missing: Set<String>
    let labels: GmailLabels?
}
