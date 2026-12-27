import BackgroundTasks
import OSLog
import Observation
import RocketCore
import UIKit

extension Connection {
    // An idle profile check should not rewrite or reindex the inbox.
    // Store only the time and lock state, keyed by the local account UUID.
    var lastBackgroundCheck: (time: Date, locked: Bool)? {
        get {
            guard let check = UserDefaults.standard.dictionary(forKey: "backgroundCheck." + key),
                let time = check["time"] as? Date, let locked = check["locked"] as? Bool
            else { return nil }
            return (time, locked)
        }
        nonmutating set {
            let check: [String: Any]? = newValue.map { ["time": $0.time, "locked": $0.locked] }
            UserDefaults.standard.set(check, forKey: "backgroundCheck." + key)
        }
    }
}

enum BackgroundMail {
    static let identifier = Bundle.main.bundleIdentifier! + ".mail-refresh"
    static let log = Logger(subsystem: identifier, category: "Scheduling")

    static func schedule(enabled: Bool) {
        let scheduler = BGTaskScheduler.shared
        guard enabled else {
            scheduler.cancel(taskRequestWithIdentifier: identifier)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        // Allow the next normal background check. iOS chooses the actual time.
        request.earliestBeginDate = Date.now.addingTimeInterval(RefreshSchedule.automatic.interval(active: false))
        do {
            try scheduler.submit(request)
        } catch {
            // Background App Refresh may be unavailable. Foreground sync is independent.
            log.info("Could not schedule mail refresh (code \((error as NSError).code))")
        }
    }
}

extension RocketDelegate {
    func registerMailRefresh() {
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: BackgroundMail.identifier, using: .main)
        { task in
            let refresh = Task {
                let success = await self.refreshMail()
                task.setTaskCompleted(success: success)
            }
            task.expirationHandler = { refresh.cancel() }
        }
        if !registered { BackgroundMail.log.error("The system rejected the mail refresh identifier") }
    }

    private func refreshMail() async -> Bool {
        // Reschedule before opening the inbox. A lock or transient storage
        // failure must not permanently interrupt automatic refresh.
        BackgroundMail.schedule(enabled: true)
        guard !Task.isCancelled else { return false }
        if !UIApplication.shared.isProtectedDataAvailable {
            // Never instantiate a model or touch the protected inbox here.
            return await LockedMail(folder: LocalPaths.support, access: AccountAccess()).refresh {
                !UIApplication.shared.isProtectedDataAvailable
            }
        }
        load()
        guard let model else { return false }
        if !model.backgroundMailEnabled {
            BackgroundMail.schedule(enabled: false)
            return true
        }
        if model.appActive { return true }
        return await model.runMailRefresh()
    }
}

extension Model {
    var backgroundMailEnabled: Bool {
        canNotifyAboutMail && db.preferences.refreshMinutes > 0
    }

    func scheduleMailRefresh() {
        guard mailNotifications != nil else { return }
        BackgroundMail.schedule(enabled: backgroundMailEnabled)
    }

    func runMailRefresh() async -> Bool {
        guard backgroundMailEnabled, !appActive, !Task.isCancelled else { return false }
        let generation = dbGeneration
        receiveLockedMail()
        tick()
        let success = await refreshBackgroundMail()
        let finished = await finishBackgroundMail(since: generation)
        return success && finished
    }

    func finishBackgroundMail(since generation: Int) async -> Bool {
        // The UI might not exist on a cold launch. Save the cursor and wait
        // for live sorting and local alerts before reporting completion.
        guard UIApplication.shared.isProtectedDataAvailable else { return false }
        if dbGeneration != generation, !saveIfNeeded() { return false }
        guard !Task.isCancelled, !appActive else { return !Task.isCancelled }
        let saved = dbGeneration
        let sorting = Observations { self.appActive || self.decisions.liveGmailIDs.isEmpty }
        for await finished in sorting {
            if finished || Task.isCancelled { break }
        }
        guard !Task.isCancelled, !appActive else { return !Task.isCancelled }
        if dbGeneration != saved, !saveIfNeeded() { return false }
        if let mailNotifications {
            for task in mailNotifications.pending.values { await task.value }
            mailNotifications.removeStale()
            await mailNotifications.updateBadge().value
        }
        return !Task.isCancelled
    }
}
