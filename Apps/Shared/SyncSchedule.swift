import Foundation
import RocketCore

extension Model {
    func lastSync(_ connection: Connection) -> Date? {
        lastIdleCheck[connection] ?? db.synced[connection]
    }

    private var interval: TimeInterval {
        db.preferences.refreshSchedule.interval(active: appActive)
    }

    // A pull in a filtered iOS inbox checks just that account. Its progress
    // and warnings should describe the same mailbox, even if another is busy.
    var statusMailboxes: [Mailbox] {
        #if os(iOS)
            if let email = route.filters.mailAccount { return db.mailboxes.filter { $0.email == email } }
        #endif
        return db.mailboxes
    }

    var syncWarning: Connection? {
        statusMailboxes.lazy.map(\.id).first { connection in
            issues[connection] != nil || paused(connection)
                || (db.preferences.refreshMinutes > 0 && !syncing.contains(connection)
                    && clock.timeIntervalSince(lastSync(connection) ?? .distantPast) > interval + 90)
        }
    }

    func accountName(_ connection: Connection) -> String {
        if db.mailboxes.count > 1, let box = db.mailbox(for: connection) { return box.email }
        return Source.gmail.rawValue
    }

    func syncStatus(_ connection: Connection) -> String {
        let name = accountName(connection)
        let last =
            lastSync(connection).map { "Last synced " + $0.formatted(.relative(presentation: .named)) }
            ?? "No successful sync"
        if paused(connection) { return "\(name) paused · \(last)" }
        if keychainRequired.contains(connection) { return "\(name) needs Keychain access" }
        if issues[connection] == nil { return "\(name) out of date · \(last)" }
        if retries[connection]?.retryAt == nil { return "\(name) needs attention · \(last)" }
        let reason = retries[connection]?.offline == true ? "offline" : "will retry"
        return "\(name) \(reason) · \(last)"
    }

    func becameActive() {
        appActive = true
        refresh(manual: false, immediateGmail: true)
    }

    func wake(fromSleep: Bool = true) {
        for connection in db.connections where retries[connection]?.offline == true {
            retries[connection]?.retryAt = .now
        }
        tick()
        refresh(manual: false, immediateGmail: fromSleep)
    }

    func tick() {
        clock = .now
        if let nextWake, nextWake <= clock { db.wakeDue(clock) }
    }

    func historyDeadline(_ connection: Connection) -> Date {
        db.synced[connection]?.addingTimeInterval(600) ?? .distantPast
    }

    // A foreground check can bypass the ordinary delay, never a retry or an
    // import checkpoint. The same deadlines drive the timer and event handlers.
    func nextSync(_ connection: Connection, immediateGmail: Bool = false, background: Bool = false) -> Date? {
        guard db.preferences.refreshMinutes > 0, !paused(connection), !syncing.contains(connection),
            !keychainRequired.contains(connection), background || !restoringGmail
        else { return nil }
        let box = db.mailbox(for: connection)
        if let retry = retries[connection] {
            guard let date = retry.retryAt else { return nil }
            return max(date, box?.nextBatch ?? .distantPast)
        }
        if let box, box.importing { return box.nextBatch ?? .distantPast }
        let deadline = lastSync(connection)?.addingTimeInterval(interval) ?? .distantPast
        guard box != nil, db.preferences.refreshSchedule == .automatic else { return deadline }
        return immediateGmail ? .distantPast : min(deadline, historyDeadline(connection))
    }

    var nextRefresh: Date? {
        let sync = db.connections.compactMap { nextSync($0) }.min()
        return [sync, nextWake].compactMap { $0 }.min()
    }

    func waitForRefresh() async {
        guard let deadline = nextRefresh else { return }
        while deadline > .now {
            do {
                try await Task.sleep(
                    for: .seconds(max(0, deadline.timeIntervalSinceNow)), tolerance: .milliseconds(100))
            } catch { return }
        }
        guard !Task.isCancelled else { return }
        if let nextWake, nextWake <= .now { tick() }
        refresh(manual: false)
    }

    func periodicCheck() {
        tick()
        #if os(macOS)
            importReports()
        #endif
        // Recheck wall-clock deadlines if the system clock jumped during a sleep.
        refresh(manual: false)
    }

    func refresh(manual: Bool, only: Connection? = nil, immediateGmail: Bool = false) {
        #if os(macOS)
            // Local reports have a separate timer and distributed notification.
            let imported = (manual || immediateGmail) && importReports()
            if db.connections.isEmpty {
                if manual && !imported {
                    if db.items.contains(where: { $0.isNotification }) {
                        notify("No new agent notifications")
                    } else {
                        showSettings(.connections)
                    }
                }
                return
            }
        #else
            guard !db.connections.isEmpty else { return }
        #endif
        for connection in db.connections where only == nil || only == connection {
            if !manual {
                guard let date = nextSync(connection, immediateGmail: immediateGmail), date <= .now else { continue }
            }
            startSync(connection, mode: manual ? .manual : .automatic)
        }
    }

    func loadEarlierMail(_ window: DateInterval, for connection: Connection) {
        guard writable, let mailbox = db.mailbox(for: connection), !mailbox.importing,
            mailbox.earlierWindow == window, !paused(connection), !syncing.contains(connection)
        else {
            notify("Gmail changed. Check the date range and try again.")
            return
        }
        if let wait = retries[connection]?.blockedUntil, wait > .now {
            notify("Gmail is rate limited. Try again later.")
            return
        }
        startSync(connection, mode: .earlier)
    }
}
