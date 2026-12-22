import BackgroundTasks
import OSLog
import Observation
import RocketCore
import UIKit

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
        request.earliestBeginDate = Date.now.addingTimeInterval(15 * 60)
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
        // Keep the existing file and Keychain protection. A locked launch
        // must not create a new inbox or turn a lock into a sign-in failure.
        guard UIApplication.shared.isProtectedDataAvailable else {
            BackgroundMail.schedule(enabled: true)
            return false
        }
        load()
        guard let model else { return false }
        model.scheduleMailRefresh()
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
        tick()
        let success = await refreshBackgroundMail()
        // The UI might not exist on a cold launch. Save the cursor and wait
        // for live sorting and local alerts before reporting completion.
        if dbGeneration != generation, !save() { return false }
        let saved = dbGeneration
        let sorting = Observations { self.appActive || self.decisions.liveGmailIDs.isEmpty }
        for await finished in sorting {
            if finished || Task.isCancelled { break }
        }
        guard !Task.isCancelled, !appActive else { return success && !Task.isCancelled }
        if dbGeneration != saved, !save() { return false }
        if let mailNotifications {
            for task in mailNotifications.pending.values { await task.value }
            mailNotifications.removeStale()
            await mailNotifications.updateBadge().value
        }
        return success && !Task.isCancelled
    }
}
