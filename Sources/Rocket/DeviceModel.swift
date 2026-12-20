import AppKit
import Combine
import Foundation
import Observation
import RocketMetal

/// Owned by the app, so closing Settings does not interrupt a large download.
@MainActor @Observable final class DeviceModel {
    let classifier: DeviceClassifier
    private let termination: AnyCancellable
    private(set) var installed = false
    private(set) var hasFile = false
    private(set) var progress: Double?
    private(set) var issue: String?
    private(set) var busy = false
    @ObservationIgnored private var transfer: Task<Void, Never>?
    @ObservationIgnored private var onInstalled: (@MainActor () -> Void)?

    init(classifier: DeviceClassifier) {
        self.classifier = classifier
        // Stay subscribed even with the inbox window closed.
        termination = NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { _ in classifier.shutdown() }
    }

    func refresh() {
        installed = classifier.installed
        hasFile = classifier.exists
    }

    func install(onInstalled: (@MainActor () -> Void)? = nil) {
        // A user can opt in from onboarding while a download started in Settings is running.
        if let onInstalled, !busy || transfer != nil { self.onInstalled = onInstalled }
        guard !busy else { return }
        busy = true
        issue = nil
        progress = 0
        transfer = Task {
            defer {
                self.onInstalled = nil
                progress = nil
                transfer = nil
                busy = false
                refresh()
            }
            do {
                try await classifier.install { value in await self.updated(value) }
                if !Task.isCancelled && classifier.installed { self.onInstalled?() }
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }

    private func updated(_ value: Double) { progress = value }
    func cancel() { transfer?.cancel() }

    func remove() {
        guard !busy else { return }
        busy = true
        issue = nil
        Task {
            do { try await classifier.remove() } catch { issue = error.localizedDescription }
            busy = false
            refresh()
        }
    }
}
