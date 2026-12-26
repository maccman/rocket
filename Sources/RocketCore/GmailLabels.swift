import Foundation

/// Names are shared across installations. Gmail assigns IDs per mailbox.
enum RocketLabel: String, Codable, CaseIterable, Sendable {
    case pinned = "Rocket/Pinned"
    case priority = "Rocket/Priority"
    case notPriority = "Rocket/Not Priority"
}

struct GmailLabels: Codable, Sendable, Equatable {
    private var ids = [RocketLabel: String]()
    // Keep automatic results out of the manual marker list. Older clients
    // can ignore this dictionary and still decode the original enum keys.
    private var reviews: [GmailReview: String]? = [:]
    // nil on installations that have never listed timestamp labels.
    private(set) var snoozes: [String: Date]? = [:]
    // Only the installation that created a timestamp label may retire it.
    private var createdSnoozes: Set<String>?

    static func isCustom(_ id: String) -> Bool {
        !id.isEmpty && !id.hasPrefix("CATEGORY_")
            && !["INBOX", "UNREAD", "SENT", "STARRED", "IMPORTANT", "DRAFT", "TRASH", "SPAM", "CHAT"].contains(id)
    }

    init() {}

    init(_ response: JSON, previous: Self? = nil) {
        for label in response["labels"].items where label["type"].text == "user" {
            let id = label["id"].text
            guard Self.isCustom(id) else { continue }
            let name = label["name"].text
            let owned =
                previous?.createdSnoozes?.contains(id) == true
                && previous?.snoozes?[id].map(Self.snoozeName) == name
            record(id, name: name, createdHere: owned)
        }
    }

    private static let prefix = "Rocket/Snoozed/"
    private static let utc = Date.ISO8601FormatStyle(timeSeparator: .omitted)

    static func snoozeName(_ date: Date) -> String { prefix + utc.format(date) }

    mutating func record(_ id: String, name: String, createdHere: Bool) {
        if let marker = RocketLabel(rawValue: name) {
            ids[marker] = id
        } else if let review = GmailReview(rawValue: name) {
            if reviews == nil { reviews = [:] }
            reviews?[review] = id
        } else if name.hasPrefix(Self.prefix),
            let date = try? Self.utc.parse(String(name.dropFirst(Self.prefix.count))),
            Self.snoozeName(date) == name
        {
            // Exact round trip excludes malformed dates, offsets and other user labels.
            snoozes?[id] = date
            if createdHere {
                if createdSnoozes == nil { createdSnoozes = [] }
                createdSnoozes?.insert(id)
            }
        }
    }

    func id(named name: String) -> String? {
        if let marker = RocketLabel(rawValue: name) { return ids[marker] }
        if let review = GmailReview(rawValue: name) { return reviews?[review] }
        return snoozes?.first { Self.snoozeName($0.value) == name }?.key
    }

    subscript(_ marker: RocketLabel) -> String? {
        get { ids[marker] }
        set { ids[marker] = newValue }
    }

    private var manual: [String] { RocketLabel.allCases.compactMap { ids[$0] } }
    var all: [String] { manual + GmailReview.allCases.compactMap { reviews?[$0] } }

    var needsReviewLookup: Bool {
        #if os(iOS)
            // An older client could consume history before it knew these labels.
            reviews == nil
        #else
            false
        #endif
    }

    func inboxMarkers(at now: Date) -> [String] {
        manual + (snoozes?.compactMap { $0.value > now ? $0.key : nil }.sorted() ?? [])
    }

    func review(in item: Item) -> GmailReview? {
        guard let post = item.posts.last, post.id == item.revision, !post.mine,
            post.mail?.hints?.inbox == true, let labels = post.mail?.hints?.labelIDs
        else { return nil }
        let matches = reviews?.filter { labels.contains($0.value) }
        return matches?.count == 1 ? matches?.first?.key : nil
    }

    /// Gmail has a finite label quota. After a successful snooze, reclaim at
    /// most two of our own labels that have been expired for at least a day.
    /// Wake never depends on cleanup. Deleting a label also detaches it from
    /// every message, so recheck the exact name, ID and visibility first.
    mutating func retireExpired(
        using service: Service, now: Date, stillPending: @Sendable () async -> Bool
    ) async {
        guard let createdSnoozes, let dates = snoozes else { return }
        let expired = dates.filter { createdSnoozes.contains($0.key) && $0.value <= now.addingTimeInterval(-86400) }
        for (id, date) in expired.sorted(by: { $0.value < $1.value }).prefix(2) {
            guard !Task.isCancelled, await stillPending() else { return }
            guard id.wholeMatch(of: /Label_[0-9]+/) != nil else { continue }
            let endpoint = Service.google + "/labels/" + id
            do {
                let label = try await service.request(endpoint)
                guard label["id"].text == id, label["type"].text == "user",
                    label["name"].text == Self.snoozeName(date),
                    label["labelListVisibility"].text == "labelHide", label["messageListVisibility"].text == "hide"
                else {
                    self.createdSnoozes?.remove(id)
                    continue
                }
                guard !Task.isCancelled, await stillPending() else { return }
                _ = try await service.fetch(endpoint, method: "DELETE")
                self.createdSnoozes?.remove(id)
                snoozes?[id] = nil
            } catch {
                // Do not retry a successful snooze because optional cleanup failed.
                return
            }
        }
    }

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
    // A reply does not inherit its parent's Gmail labels. Keep snoozing the
    // whole conversation, even when only an earlier message has the marker.
    var gmailWake: Date? { posts.compactMap { $0.mail?.hints?.snoozedUntil }.max() }

    func hasInboxMarker(_ labels: GmailLabels) -> Bool {
        #if os(iOS)
            if Date.now.timeIntervalSince(date) <= GmailReview.window, labels.review(in: self) == .priority {
                return true
            }
        #endif
        return posts.contains { $0.mail?.hints?.inbox == true }
            && (hasGmailStar || !labels.pinned(in: self).isEmpty || labels.priority(in: self) != nil
                || (gmailWake ?? .distantPast) > .now)
    }
}

extension Service {
    func gmailLabels(previous: GmailLabels?) async throws -> GmailLabels {
        try await GmailLabels(
            request(Self.google + "/labels", parameters: ["fields": "labels(id,name,type)"]), previous: previous)
    }

    /// Only a user action or opted-in sharing creates a label. Resolve by name again
    /// if another installation created the same label between list and create.
    func ensure(_ name: String, in existing: GmailLabels) async throws -> GmailLabels {
        guard existing.id(named: name) == nil else { return existing }
        do {
            let response = try await request(
                Self.google + "/labels",
                body: ["name": name, "labelListVisibility": "labelHide", "messageListVisibility": "hide"])
            var labels = existing
            let id = try response.required("id")
            guard GmailLabels.isCustom(id) else { throw Problem("Invalid Gmail label.") }
            labels.record(id, name: name, createdHere: true)
            return labels
        } catch let error as Problem {
            let refreshed = try await gmailLabels(previous: existing)
            guard refreshed.id(named: name) != nil else { throw error }
            return refreshed
        }
    }

    package func applyGmailChange(
        _ change: GmailChange, mailbox: Mailbox, stillPending: @Sendable () async -> Bool
    ) async throws -> GmailChangeResult? {
        guard mailbox.id == change.connection else { throw Problem("Gmail account changed.") }
        // Verify the current names before writing. Never modify a renamed label.
        var labels: GmailLabels?
        if change.field == .pin || change.field == .priority || change.field == .snooze {
            try validateGmailIDs(change.messages)
            let current = try await gmailLabels(previous: mailbox.rocketLabels)
            if let name = change.markerName {
                guard await stillPending() else { return nil }
                labels = try await ensure(name, in: current)
            } else {
                labels = current
            }
        }
        guard await stillPending() else { return nil }
        let (add, candidates) = change.ids(in: labels ?? GmailLabels())
        var remove = candidates
        if change.field == .snooze, !candidates.isEmpty, let id = change.messages.first {
            // Another device may have changed the deadline while we were offline.
            // Replace only Rocket timestamps actually on this message, in one modify.
            do {
                let message = try await request(
                    Self.google + "/messages/" + id, parameters: ["format": "minimal", "fields": "labelIds"])
                let attached = Set(message["labelIds"].items.map(\.text))
                remove = candidates.filter(attached.contains).sorted()
            } catch MailError.missing {
                return GmailChangeResult(missing: [id], labels: labels)
            }
            guard await stillPending() else { return nil }
        }
        let missing = try await modifyLabels(messages: change.messages, add: add, remove: remove)
        if change.field == .snooze, !add.isEmpty, missing.isEmpty {
            await labels?.retireExpired(using: self, now: .now, stillPending: stillPending)
        }
        return GmailChangeResult(missing: missing, labels: labels)
    }
}

package struct GmailChangeResult: Sendable {
    package let missing: Set<String>
    let labels: GmailLabels?
}
