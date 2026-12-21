import Combine
import Sparkle
import SwiftUI

/// Only packaged builds with a configured feed start the updater.
/// Sparkle owns scheduling, signature verification, staging and installation.
@MainActor @Observable final class Updates {
    private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observations = Set<AnyCancellable>()
    private(set) var canCheck = false
    private(set) var checks = false
    private(set) var downloads = false
    var configured: Bool { Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil }

    func start() {
        guard configured, controller == nil else { return }
        let driver = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
        controller = driver
        let updater = driver.updater
        if let previous = UserDefaults.standard.object(forKey: "checkUpdates") as? Bool {
            updater.automaticallyChecksForUpdates = previous
            UserDefaults.standard.removeObject(forKey: "checkUpdates")
        }
        driver.startUpdater()
        updater.publisher(for: \.canCheckForUpdates).sink { [weak self] in self?.canCheck = $0 }.store(
            in: &observations)
        updater.publisher(for: \.automaticallyChecksForUpdates).sink { [weak self] in self?.checks = $0 }.store(
            in: &observations)
        updater.publisher(for: \.automaticallyDownloadsUpdates).sink { [weak self] in self?.downloads = $0 }.store(
            in: &observations)
    }

    func check() { controller?.checkForUpdates(nil) }
    func enableChecks(_ enabled: Bool) { controller?.updater.automaticallyChecksForUpdates = enabled }
    func enableDownloads(_ enabled: Bool) { controller?.updater.automaticallyDownloadsUpdates = enabled }
}

struct UpdateSettings: View {
    var updates: Updates
    private enum Policy { case off, check, install }
    private var policy: Policy {
        !updates.checks ? .off : updates.downloads ? .install : .check
    }

    var body: some View {
        Section {
            Picker(
                "Automatic updates",
                selection: Binding(
                    get: { policy },
                    set: { value in
                        updates.enableChecks(value != .off)
                        updates.enableDownloads(value == .install)
                    })
            ) {
                Text("Off").tag(Policy.off)
                Text("Check only").tag(Policy.check)
                Text("Check and install").tag(Policy.install)
            }
        } footer: {
            switch policy {
            case .off: Text("Choose Rocket → Check for Updates to check manually.")
            case .check: Text("Rocket asks before installing an update.")
            case .install: Text("Rocket installs downloaded updates when you quit.")
            }
        }
    }
}
