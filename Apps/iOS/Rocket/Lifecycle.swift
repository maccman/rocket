import SwiftUI

/// Request time only for a send the user explicitly started. This never schedules a future send.
@MainActor final class SendLifetime {
    private var id = UIBackgroundTaskIdentifier.invalid

    func begin(expired: @escaping @MainActor () -> Void) {
        id = UIApplication.shared.beginBackgroundTask(withName: "Finish Gmail delivery") { [weak self] in
            expired()
            self?.finish()
        }
    }

    func finish() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// Attach above the window's presented controllers so drafts, Quick Look and Settings are covered too.
struct AppSwitcherPrivacy: UIViewRepresentable {
    let enabled: Bool

    func makeUIView(context: Context) -> Observer { Observer() }
    func updateUIView(_ view: Observer, context: Context) {
        view.enabled = enabled
        view.updateCover()
    }

    static func dismantleUIView(_ view: Observer, coordinator: Void) { view.detach() }

    final class Observer: UIView {
        var enabled = true
        private let cover = UIHostingController(rootView: PrivacyCover())

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            guard let scene = window?.windowScene else { return }
            let center = NotificationCenter.default
            for name in [UIScene.willDeactivateNotification, UIScene.didEnterBackgroundNotification] {
                center.addObserver(self, selector: #selector(hideMail), name: name, object: scene)
            }
            center.addObserver(
                self, selector: #selector(showMail), name: UIScene.didActivateNotification, object: scene)
            updateCover()
        }

        func detach() {
            NotificationCenter.default.removeObserver(self)
            showMail()
        }

        func updateCover() {
            if enabled && window?.windowScene?.activationState != .foregroundActive { hideMail() } else { showMail() }
        }

        @objc private func hideMail() {
            guard enabled, let window else { return }
            cover.view.frame = window.bounds
            cover.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            cover.view.backgroundColor = .systemBackground
            window.addSubview(cover.view)
            cover.view.layoutIfNeeded()
        }

        @objc private func showMail() { cover.viewIfLoaded?.removeFromSuperview() }
    }
}
