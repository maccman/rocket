import Foundation
import RocketCore
import SwiftUI
import UserNotifications

extension Model {
    // The first local guess can change in either direction during triage.
    // Exclude only in-flight deliveries, without scanning the entire inbox.
    private var sortingUnread: Int {
        decisions.liveGmailIDs.count { isUnreadPriority($0) }
    }

    var badgeUnread: Int { overview.badgeUnread - sortingUnread }

    func inboxUnread(_ scope: InboxScope) -> Int {
        // The overview includes visible samples and spans all accounts. Don't
        // present global totals as counts for a narrower set of conversations.
        var filters = route.filters
        filters.unreadOnly = false
        guard filters == InboxFilters() else { return 0 }
        return scope == .priority ? overview.priorityUnread - sortingUnread : overview.unread
    }

    fileprivate func isUnreadPriority(_ thread: String) -> Bool {
        guard let root = visibleItem(thread), !root.sample, root.unread, root.inInbox else { return false }
        return inboxFocus.includes(root, at: clock)
    }

    private var mailReady: Bool {
        #if os(macOS)
            writable && setupStep == nil
        #else
            writable && !db.mailboxes.isEmpty
        #endif
    }

    var canNotifyAboutMail: Bool {
        mailReady && !db.activeMailboxes.isEmpty
    }

    var notificationToOpen: String? {
        guard let notificationThread, !composeImport.busy, mailReady else { return nil }
        if let composing, delivery?.draftID == composing.id { return nil }
        return notificationThread
    }

    @discardableResult func openMailNotification(_ thread: String) -> Bool {
        guard mailReady, let item = visibleItem(thread), item.source == .gmail, !item.sample else { return false }
        // A notification can arrive above a detached reply editor. Keep the
        // draft with its original conversation before switching readers.
        if let draft = composing {
            guard !composeImport.busy, delivery?.draftID != draft.id else { return false }
            do { try persistChanges { $0.keep(draft) } } catch {
                self.error = "Couldn’t save the draft. Finish editing before opening the message."
                return false
            }
            composing = nil
        }
        openFromLookup(item)
        return true
    }
}

extension View {
    func mailNotifications(_ model: Model) -> some View {
        self.onChange(of: model.badgeUnread, initial: true) { model.mailNotifications?.updateBadge() }
            .onChange(of: model.canNotifyAboutMail) { model.mailNotifications?.updateBadge() }
            .onChange(of: model.appActive) {
                if model.appActive { model.mailNotifications?.updateBadge() }
            }
            // Reading one thread and receiving another can leave the badge unchanged.
            .onChange(of: model.dbGeneration) { model.mailNotifications?.removeStale() }
            .onChange(of: model.clock) { model.mailNotifications?.removeStale() }
    }
}

/// Only the bundled GUI installs the delegate. The CLI and test inboxes never
/// access the process-wide notification center or prompt for permission.
@MainActor final class MailNotifications: NSObject, UNUserNotificationCenterDelegate {
    struct Access: Equatable {
        var alerts: Bool
        var badges: Bool

        var summary: String {
            switch (alerts, badges) {
            case (true, true): "Alerts and badge"
            case (true, false): "Alerts only"
            case (false, true): "Badge only"
            case (false, false): "Off"
            }
        }
    }

    private weak var model: Model?
    private var launchThread: String?
    private let authorize: (Bool) async throws -> Access
    private let post: (UNNotificationRequest) async throws -> Void
    private let remove: ([String]) -> Void
    private let setBadge: (Int?) async throws -> Void
    private var requesting: Task<Access?, Never>?
    private var updatingBadge: Task<Void, Never>?
    private var needsBadge = false
    private(set) var pending = [String: Task<Void, Never>]()
    // One visible conversation can have several Gmail threads. Only retain
    // the confirmed revision in each, so a sent copy can invalidate just one.
    private var revisions = [String: [String: String]]()
    private var delivered = Set<String>()

    private static var active: Bool {
        #if os(macOS)
            NSApp.isActive
        #else
            UIApplication.shared.applicationState == .active
        #endif
    }

    static func install() -> MailNotifications? {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        let center = UNUserNotificationCenter.current()
        let notifications = MailNotifications(
            authorize: { prompt in
                var settings = await center.notificationSettings()
                if prompt, settings.authorizationStatus == .notDetermined, active {
                    try await center.requestAuthorization(options: [.alert, .badge, .sound])
                    settings = await center.notificationSettings()
                }
                #if os(macOS)
                    // A local-only inbox can have unread agent reports without
                    // ever connecting Gmail or requesting notification access.
                    if settings.authorizationStatus == .notDetermined {
                        return Access(alerts: false, badges: true)
                    }
                #endif
                let allowed =
                    settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
                return Access(
                    alerts: allowed
                        && (settings.alertSetting == .enabled || settings.notificationCenterSetting == .enabled
                            || settings.lockScreenSetting == .enabled || settings.soundSetting == .enabled),
                    badges: allowed && settings.badgeSetting == .enabled)
            },
            post: { try await center.add($0) },
            remove: { center.removeDeliveredNotifications(withIdentifiers: $0) },
            setBadge: setSystemBadge)
        center.delegate = notifications
        center.getDeliveredNotifications { notices in
            let threads = notices.map(\.request.identifier).filter { $0.hasPrefix("gmail:") }
            Task { @MainActor in
                notifications.delivered.formUnion(threads)
                notifications.removeStale()
            }
        }
        return notifications
    }

    static func setSystemBadge(_ count: Int?) async throws {
        #if os(macOS)
            NSApp.dockTile.badgeLabel = count.flatMap { $0 > 0 ? String($0) : nil }
        #else
            if let count { try await UNUserNotificationCenter.current().setBadgeCount(count) }
        #endif
    }

    init(
        authorize: @escaping (Bool) async throws -> Access,
        post: @escaping (UNNotificationRequest) async throws -> Void, remove: @escaping ([String]) -> Void,
        setBadge: @escaping (Int?) async throws -> Void
    ) {
        self.authorize = authorize
        self.post = post
        self.remove = remove
        self.setBadge = setBadge
    }

    // Install before launch completes, even if protected inbox data isn't available yet.
    func attach(to model: Model) {
        self.model = model
        model.mailNotifications = self
        if let launchThread {
            model.notificationThread = launchThread
            self.launchThread = nil
        }
        removeStale()
    }

    func open(_ thread: String) {
        guard thread.hasPrefix("gmail:") else { return }
        if let model { model.notificationThread = thread } else { launchThread = thread }
    }

    // Share an outstanding prompt with the first sync. A background check
    // can use an existing grant but should never initiate a permission prompt.
    private func requestAccess() -> Task<Access?, Never> {
        if let requesting { return requesting }
        let task = Task<Access?, Never> {
            defer { requesting = nil }
            guard let model else { return nil }
            do {
                let access = try await authorize(model.canNotifyAboutMail && model.appActive)
                model.notificationAccess = access
                return access
            } catch {
                model.notify("Couldn’t check notification access")
                return nil
            }
        }
        requesting = task
        return task
    }

    // Set an absolute count separately from each alert. Serializing writes
    // prevents a delayed badge update from undoing a later read or disconnect.
    @discardableResult func updateBadge() -> Task<Void, Never> {
        needsBadge = true
        if let updatingBadge { return updatingBadge }
        let task = Task {
            defer { updatingBadge = nil }
            while needsBadge, let model, model.writable {
                needsBadge = false
                guard let access = await requestAccess().value else { continue }
                do {
                    try await setBadge(access.badges ? model.badgeUnread : nil)
                } catch { model.notify("Couldn’t update the unread badge") }
            }
        }
        updatingBadge = task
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
                await requestAccess().value?.alerts == true, !Task.isCancelled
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
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping @Sendable () -> Void
    ) {
        // A cold launch can restore the scene in the completion handler.
        // The async delegate bridge can call it off the main thread.
        let thread =
            response.actionIdentifier == UNNotificationDefaultActionIdentifier
            ? response.notification.request.identifier : nil
        Task { @MainActor in
            if let thread { open(thread) }
            completionHandler()
        }
    }
}
