import Foundation
import Observation
import RocketCore

/// Form state belongs to one Settings window. Only verified credentials and explicit
/// source choices are committed to the app's shared model.
@MainActor @Observable final class TriageSetup {
    let model: Model
    private let access: TriageAccess
    private var login: (any GoogleSigningIn)?
    private(set) var test: Task<Void, Never>?
    private(set) var testResult: String?
    private(set) var failure: String?
    private(set) var saved = false
    private(set) var desktop: DesktopClient?
    var replacing = false
    var key = ""
    var project = ""

    init(model: Model, access: TriageAccess = TriageAccess()) {
        self.model = model
        self.access = access
    }

    var engine: TriageEngine { model.db.preferences.triage }
    var enabled: Set<Source> { model.db.preferences.triageSources ?? [] }
    var cliPath: String { engine.agent.flatMap { model.db.preferences.paths[$0.rawValue] } ?? "" }
    var testing: Bool { test != nil }
    var signingIn: Bool { login != nil }
    var canSignIn: Bool { desktop != nil && GoogleAccess.validProject(project.trimmed) }

    func load() {
        if engine == .onDevice { model.deviceModel.refresh() }
        if engine == .geminiOAuth {
            project = model.db.preferences.geminiProject ?? ""
            desktop = access.desktopClient()
        }
        saved = engine.decisionAPI.map(access.contains) ?? false
        if engine == .geminiOAuth && !GoogleAccess.validProject(project) { saved = false }
    }

    func select(_ new: TriageEngine) {
        guard engine != new else { return }
        close()
        model.decisions.reset()
        if engine == .onDevice {
            let device = model.deviceModel
            device.cancel()
            Task { await device.classifier.unload() }
        }
        model.db.preferences.selectTriage(new)
        model.save()
        clearFeedback()
        load()
    }

    func setEnabled(_ value: Bool, for source: Source) {
        var updated = enabled
        if value {
            updated.insert(source)
        } else {
            updated.remove(source)
            model.decisions.cancel(source: source)
        }
        if updated.isEmpty {
            model.decisions.reset()
            if engine == .onDevice { Task { await model.deviceModel.classifier.unload() } }
        }
        model.db.preferences.triageSources = updated
        model.save()
    }

    func importClient(_ read: () throws -> DesktopClient?) {
        do {
            guard let client = try read() else { return }
            desktop = client
            if project.trimmed.isEmpty { project = client.projectID ?? "" }
            failure = nil
        } catch { failure = error.localizedDescription }
    }

    func cancelReplacement() {
        cancelTest()
        key = ""
        replacing = false
        failure = nil
        if engine == .geminiOAuth { load() }
    }

    func close() {
        cancelTest()
        key = ""
        project = ""
        desktop = nil
        replacing = false
    }

    func clearFeedback() {
        failure = nil
        testResult = nil
    }

    func cancelTest() {
        test?.cancel()
        login?.cancel()
        login = nil
        test = nil
    }

    func check(save: Bool) {
        guard !testing, engine != .local else { return }
        if save {
            guard engine.decisionAPI != nil, engine == .geminiOAuth ? canSignIn : !key.trimmed.isEmpty else { return }
        }
        clearFeedback()
        let selected = engine
        let projectID = project.trimmed
        let enteredKey = key.trimmed
        test = Task {
            // A canceled check can finish after the next one has started.
            defer {
                if !Task.isCancelled {
                    login = nil
                    test = nil
                }
            }
            guard !Task.isCancelled, engine == selected else { return }
            do {
                var replacement: Credential?
                if save && selected == .geminiOAuth {
                    guard let desktop else { return }
                    let auth = access.makeLogin()
                    login = auth
                    var grant = try await auth.signIn(id: desktop.id, secret: desktop.secret, purpose: .gemini)
                    try Task.checkCancellation()
                    guard engine == selected else { return }
                    login = nil
                    grant.projectID = projectID
                    replacement = grant
                } else if save {
                    replacement = Credential(token: enteredKey)
                }

                let start = ContinuousClock.now
                let decision = try await sample(selected, replacement: replacement, project: projectID)
                let elapsed = Int(start.duration(to: .now) / .milliseconds(1))
                try Task.checkCancellation()
                guard engine == selected else { return }
                if let replacement, let api = selected.decisionAPI {
                    try store(replacement, for: api)
                }
                if save || model.decisions.issue != nil { model.decisions.reset() }
                testResult = "Sample · \(decision.category.rawValue) · \(decision.label) · \(elapsed) ms"
            } catch {
                guard !Task.isCancelled, engine == selected else { return }
                failure = message(for: error, saving: save)
            }
        }
    }

    private func sample(_ selected: TriageEngine, replacement: Credential?, project: String) async throws
        -> InboxDecision
    {
        if selected == .appleIntelligence { return try await AppleTriage.test() }
        if selected == .onDevice { return try await model.deviceModel.classifier.test() }
        if let agent = selected.agent {
            return try await CLITriage(agent: agent, path: cliPath).test()
        }
        guard let api = selected.decisionAPI else { throw DecisionError.noKey }
        return try await access.test(api, replacement: replacement, project: project)
    }

    private func message(for error: any Error, saving: Bool) -> String {
        if let api = engine.decisionAPI, let issue = error as? DecisionError {
            return saving && api != .geminiOAuth && issue == .noKey
                ? "Enter an API key without spaces or line breaks."
                : issue.message(for: api)
        }
        if engine == .geminiOAuth && error is SyncFailure {
            return "Google couldn’t complete sign-in. Check your desktop client and try again."
        }
        return error.localizedDescription
    }

    private func store(_ replacement: Credential, for api: DecisionAPI) throws {
        try access.save(api, replacement)
        if api == .geminiOAuth { model.db.preferences.geminiProject = replacement.projectID }
        // A new credential can belong to a different project or account.
        model.db.preferences.triageSources = nil
        model.save()
        saved = true
        replacing = false
        key = ""
    }

    func remove() {
        guard !testing, let api = engine.decisionAPI else { return }
        do {
            try access.remove(api)
            model.decisions.reset()
            if api == .geminiOAuth {
                model.db.preferences.geminiProject = nil
                project = ""
                desktop = access.desktopClient()
                Task { [session = access.session] in await session.reset() }
            }
            model.db.preferences.triageSources = nil
            model.save()
            saved = false
            replacing = false
            clearFeedback()
            key = ""
        } catch { failure = error.localizedDescription }
    }
}
