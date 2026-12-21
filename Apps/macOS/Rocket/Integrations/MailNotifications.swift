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
        let decisions = model.decisions
        // A linked discussion and its parent can both arrive in one sync.
        // A newer sent copy in either thread is not an incoming candidate.
        var candidates = [String: Item]()
        for id in arrivals {
            let thread = model.conversations.parent[id] ?? id
            guard let arrival = delivery(id, in: thread),
                decisions.liveGmailIDs.contains(thread) || model.isUnreadPriority(thread)
            else { continue }
            if let prior = candidates[thread], prior.date > arrival.item.date { continue }
            candidates[thread] = arrival.item
        }
        for (thread, arrival) in candidates {
            let id = arrival.id
            let revision = arrival.revision
            let reading = model.canReadReply && model.route.thread == thread
            pending[thread]?.cancel()
            pending[thread] = Task { [weak self] in
                guard let self else { return }
                defer { if !Task.isCancelled { pending[thread] = nil } }
                if decisions.liveGmailIDs.contains(thread) {
                    let sorting = Observations { decisions.liveGmailIDs.contains(thread) }
                    for await busy in sorting {
                        if !busy || Task.isCancelled { break }
                    }
                }
                guard !Task.isCancelled, self.model?.isUnreadPriority(thread) == true else { return }
                let access = requestAccess()
                // Let the reader mark a visible reply read. A reply below the
                // fold or behind a sheet still deserves a banner.
                if reading { try? await Task.sleep(for: .milliseconds(700)) }
                guard await access.value, !Task.isCancelled, self.model?.isUnreadPriority(thread) == true,
                    let (item, subject) = delivery(id, in: thread), item.revision == revision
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
                } catch { self.model?.notify("Couldn’t show a new mail notification") }
            }
        }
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
