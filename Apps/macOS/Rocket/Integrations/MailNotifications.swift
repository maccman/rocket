import Foundation
import Observation
import RocketCore
import UserNotifications

extension Model {
    // The first local guess can change in either direction during triage.
    // Exclude only in-flight deliveries, without scanning the entire inbox.
    var dockUnread: Int {
        overview.dockUnread - decisions.liveGmailIDs.count { isUnreadPriority($0) }
    }

    fileprivate func isUnreadPriority(_ thread: String) -> Bool {
        guard let root = visibleItem(thread), !root.sample, root.unread else { return false }
        return inboxFocus.includes(root, at: clock)
    }

    var canNotifyAboutMail: Bool {
        writable && setupStep == nil && !db.activeMailboxes.isEmpty
    }

    var notificationToOpen: String? {
        guard let notificationThread, !composeImport.busy, setupStep == nil else { return nil }
        if let composing, delivery?.draftID == composing.id { return nil }
        return notificationThread
    }

    func openMailNotification(_ thread: String) {
        guard setupStep == nil, let item = visibleItem(thread), item.source == .gmail, !item.sample else { return }
        // A notification can arrive above a detached reply editor. Keep the
        // draft with its original conversation before switching readers.
        if let draft = composing {
            guard !composeImport.busy, delivery?.draftID != draft.id else { return }
            do { try persistChanges { $0.keep(draft) } } catch {
                self.error = "Couldn’t save the draft. Finish editing before opening the message."
                return
            }
            composing = nil
        }
        openFromLookup(item)
    }
}

/// Only the bundled GUI installs the delegate. The CLI and test inboxes never
/// access the process-wide notification center or prompt for permission.
@MainActor final class MailNotifications: NSObject, UNUserNotificationCenterDelegate {
    private weak var model: Model?
    private let authorize: () async throws -> Bool
    private let post: (UNNotificationRequest) async throws -> Void
    private let remove: ([String]) -> Void
    private var requesting: Task<Bool, Never>?
    private(set) var pending = [String: Task<Void, Never>]()
    // One visible conversation can have several Gmail threads. Only retain
    // the confirmed revision in each, so a sent copy can invalidate just one.
    private var revisions = [String: [String: String]]()
    private var delivered = Set<String>()

    static func install(in model: Model) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let center = UNUserNotificationCenter.current()
        let notifications = MailNotifications(
            model: model,
            authorize: {
                let status = await center.notificationSettings().authorizationStatus
                if status == .notDetermined {
                    return try await center.requestAuthorization(options: [.alert, .badge, .sound])
                }
                return status == .authorized || status == .provisional
            },
            post: { try await center.add($0) },
            remove: { center.removeDeliveredNotifications(withIdentifiers: $0) })
        model.mailNotifications = notifications
        center.delegate = notifications
        center.getDeliveredNotifications { notices in
            let threads = notices.map(\.request.identifier).filter { $0.hasPrefix("gmail:") }
            Task { @MainActor in
                notifications.delivered.formUnion(threads)
                notifications.removeStale()
            }
        }
    }

    init(
        model: Model, authorize: @escaping () async throws -> Bool,
        post: @escaping (UNNotificationRequest) async throws -> Void, remove: @escaping ([String]) -> Void
    ) {
        self.model = model
        self.authorize = authorize
        self.post = post
        self.remove = remove
    }

    // Share an outstanding prompt with the first sync. Later batches pick up
    // changes made in System Settings without asking again.
    @discardableResult func requestAccess() -> Task<Bool, Never> {
        if let requesting { return requesting }
        let task = Task {
            defer { requesting = nil }
            do { return try await authorize() } catch {
                model?.notify("Couldn’t check notification access")
                return false
            }
        }
        requesting = task
        return task
    }

    func enqueue(_ arrivals: [String]) {
        guard let model, model.canNotifyAboutMail else { return }
        for id in arrivals {
            let thread = model.conversations.parent[id] ?? id
            guard let arrival = delivery(id, in: thread),
                model.decisions.liveGmailIDs.contains(thread) || model.isUnreadPriority(thread)
            else { continue }
            revisions[thread, default: [:]][id] = arrival.item.revision
            guard pending[thread] == nil else { continue }
            pending[thread] = Task { [weak self] in await self?.deliverPending(in: thread) }
        }
    }

    private func deliverPending(in thread: String) async {
        defer {
            if !Task.isCancelled {
                pending[thread] = nil
                revisions[thread] = nil
            }
        }
        guard let decisions = model?.decisions else { return }
        while !Task.isCancelled, revisions[thread] != nil {
            if decisions.liveGmailIDs.contains(thread) {
                let sorting = Observations { decisions.liveGmailIDs.contains(thread) }
                for await busy in sorting {
                    if !busy || Task.isCancelled { break }
                }
            }
            guard !Task.isCancelled, model?.isUnreadPriority(thread) == true,
                await requestAccess().value, !Task.isCancelled
            else { return }
            // The reader can regain focus while sorting or requesting access.
            // Give it time to mark a visible reply read before posting.
            if model?.canReadReply == true, model?.route.thread == thread {
                let reading = revisions[thread]
                try? await Task.sleep(for: .milliseconds(700))
                if revisions[thread] != reading { continue }
            }
            // A new delivery or a retry can have started another review.
            if decisions.liveGmailIDs.contains(thread) { continue }
            guard !Task.isCancelled, model?.isUnreadPriority(thread) == true,
                let (item, subject) = takeLatest(in: thread)
            else { return }
            let content = UNMutableNotificationContent()
            content.title = String(item.sender.singleLine.prefix(100))
            content.body = subject
            content.sound = .default
            let request = UNNotificationRequest(identifier: thread, content: content, trigger: nil)
            do {
                try await post(request)
                delivered.insert(thread)
                removeStale()
            } catch { model?.notify("Couldn’t show a new mail notification") }
        }
    }

    private func takeLatest(in thread: String) -> (item: Item, subject: String)? {
        var newest: (item: Item, subject: String)?
        for (id, revision) in revisions.removeValue(forKey: thread) ?? [:] {
            guard let next = delivery(id, in: thread), next.item.revision == revision else { continue }
            if let newest, newest.item.date > next.item.date { continue }
            newest = next
        }
        return newest
    }

    private func delivery(_ id: String, in thread: String) -> (item: Item, subject: String)? {
        guard let model, model.canNotifyAboutMail, let item = model.lookup(id),
            let box = model.db.mailbox(for: item.mailAccount), !model.paused(box.id),
            let subject = item.mailNotificationSubject, let root = model.visibleItem(thread),
            root.unread, root.inInbox, (model.conversations.parent[id] ?? id) == thread
        else { return nil }
        return (item, subject)
    }

    func removeStale() {
        guard let model, model.writable, !delivered.isEmpty else { return }
        let stale = delivered.filter { !model.isUnreadPriority($0) }
        guard !stale.isEmpty else { return }
        delivered.subtract(stale)
        remove(Array(stale))
    }

    func stop() {
        for task in pending.values { task.cancel() }
        pending.removeAll()
        revisions.removeAll()
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let thread = response.notification.request.identifier
        await MainActor.run { self.model?.notificationThread = thread }
    }
}
