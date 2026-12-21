import Foundation
import Observation

/// Use one native classification or CLI process at a time or up to four API requests. Replacing one thread
/// invalidates its old callback, even if the transport completes after cancellation.
@Observable @MainActor package final class DecisionQueue {
    private struct Job {
        let input: DecisionInput
        var transaction: UUID?
        // A listing can become a live delivery while its review is running.
        // It still counts toward the progress of the original import.
        var existing = false
        var live = true
        var isHidden: (@MainActor (DecisionInput) -> Bool)?
        let current: @MainActor (DecisionInput) -> Bool
        let deliver: @MainActor (DecisionInput, InboxDecision) -> Void
        var liveGmailID: String? { live && input.source == .gmail ? input.id : nil }

        // Only OpenAI can scope each question to a separate message.
        var mailGroup: UUID? {
            input.engine == .api && input.source == .gmail ? transaction : nil
        }
    }

    private struct Active {
        var job: Job
        let token: UUID
        let task: Task<Void, Never>
    }

    package struct MailProgress {
        package fileprivate(set) var total: Int
        package fileprivate(set) var stopped = false
        package fileprivate(set) var remaining: Int
        package fileprivate(set) var processing = 0
        package var waiting: Int { remaining - processing }
        package fileprivate(set) var sorted = 0
        package fileprivate(set) var hidden = 0
        package fileprivate(set) var refused = 0
        package var running: Bool { remaining > 0 }
    }
    package private(set) var existingMail: MailProgress?

    private let provider: DecisionProvider
    @ObservationIgnored private var pending: [Job] = []
    @ObservationIgnored private var active: [String: Active] = [:]

    package private(set) var retryAfter = Date.distantPast

    // A rescan after a pause or transient error must not keep submitting
    // the same refused message. A manual pass can still retry it.
    private var appleRefusals: [String: String] = [:]
    package func wasRefused(_ input: DecisionInput) -> Bool {
        input.engine == .appleIntelligence && appleRefusals[input.id] == input.revision
    }

    private var skipped: [String: DecisionInput] = [:]
    package var skippedCount: Int { skipped.count }
    private func remember(_ input: DecisionInput) {
        if skipped.count < 50 || skipped[input.id] != nil { skipped[input.id] = input }
    }
    package func takeSkipped() -> [DecisionInput] {
        defer {
            skipped = [:]
            retryAfter = .distantPast
        }
        return Array(skipped.values)
    }

    package private(set) var count = 0
    package private(set) var processingCount = 0
    package private(set) var liveGmailIDs = Set<String>()
    package private(set) var issue: String?
    package private(set) var lastMilliseconds: Int?

    package init(
        client: Decisions = Decisions(),
        onDevice: @escaping @Sendable (DecisionInput.Evidence) async throws -> InboxDecision = { _ in
            throw Problem("On-device triage is unavailable.")
        },
        appleIntelligence: @escaping @Sendable (DecisionInput.Evidence) async throws -> InboxDecision? = AppleTriage
            .classify,
        credential: @escaping @Sendable (DecisionAPI) async throws -> DecisionCredential
    ) {
        provider = DecisionProvider(
            client: client, onDevice: onDevice, appleIntelligence: appleIntelligence, credential: credential)
    }

    package func submit(
        _ input: DecisionInput, current: @escaping @MainActor () -> Bool,
        deliver: @escaping @MainActor (InboxDecision) -> Void
    ) {
        submit([input], current: { _ in current() }, deliver: { _, decision in deliver(decision) })
    }

    /// Submit one import transaction without holding a lone arrival for a timer.
    package func submit(
        _ inputs: [DecisionInput], current: @escaping @MainActor (DecisionInput) -> Bool,
        deliver: @escaping @MainActor (DecisionInput, InboxDecision) -> Void
    ) {
        let transaction = UUID()
        for input in inputs {
            enqueue(Job(input: input, transaction: transaction, current: current, deliver: deliver))
        }
        startAvailable()
    }

    /// Live jobs stay ahead of history. Only on-device engines can append
    /// automatic batches. Cloud passes stay limited to the confirmed snapshot.
    package func submitExistingMail(
        _ inputs: [DecisionInput], automatic: Bool = false, isHidden: (@MainActor (DecisionInput) -> Bool)? = nil,
        current: @escaping @MainActor (DecisionInput) -> Bool,
        deliver: @escaping @MainActor (DecisionInput, InboxDecision) -> Void
    ) throws {
        if automatic {
            guard existingMail?.stopped != true, inputs.allSatisfy({ $0.engine.runsOnMac }) else { return }
        } else if existingMail?.running == true {
            return
        }
        guard Date.now >= retryAfter else { throw Problem("Wait a minute before trying triage again.") }
        let transaction = UUID()
        var occupied = Set(active.keys)
        occupied.formUnion(pending.map(\.input.id))
        let start = pending.count
        for input in inputs where input.source == .gmail && occupied.insert(input.id).inserted {
            if automatic && wasRefused(input) { continue }
            skipped[input.id] = nil
            pending.append(
                Job(
                    input: input, transaction: transaction, existing: true, live: false, isHidden: isHidden,
                    current: current, deliver: deliver))
        }
        let total = pending.count - start
        guard total > 0 else {
            if automatic { return }
            throw Problem("These conversations are already queued for triage.")
        }
        if automatic && existingMail?.running == true {
            existingMail?.total += total
        } else {
            existingMail = MailProgress(total: total, remaining: total)
        }
        startAvailable()
    }

    package func stopExistingMail() {
        existingMail?.stopped = true
        cancelJobs { $0.existing }
        startAvailable()
    }

    private func enqueue(_ job: Job) {
        let input = job.input
        guard Date.now >= retryAfter else {
            remember(input)
            return
        }
        // History can confirm a delivery while the listing is being sorted.
        // Let the alert wait for that result without starting a second review.
        if active[input.id]?.job.input == input {
            active[input.id]?.job.live = true
            return
        }
        if let i = pending.firstIndex(where: { $0.input == input }) {
            guard !pending[i].live else { return }
            var listing = pending.remove(at: i)
            listing.live = true
            insert(listing)
            return
        }
        remove(id: input.id)
        insert(job)
    }

    private func insert(_ job: Job) {
        // Keep new alerts first, then other live arrivals, then existing mail.
        if job.input.source.agent, let i = pending.firstIndex(where: { !$0.input.source.agent }) {
            pending.insert(job, at: i)
        } else if job.live, let i = pending.firstIndex(where: { !$0.live }) {
            pending.insert(job, at: i)
        } else {
            pending.append(job)
        }
    }

    private func remove(id: String) {
        skipped[id] = nil
        pending.removeAll { $0.input.id == id }
        cancelActive(id: id)
    }

    private func cancelJobs(where matches: (Job) -> Bool) {
        pending.removeAll(where: matches)
        for (id, request) in active where matches(request.job) {
            cancelActive(id: id)
        }
    }

    // Invalidate this callback immediately. A shared transport belongs to its
    // remaining siblings until the last one is canceled.
    private func cancelActive(id: String) {
        guard let request = active.removeValue(forKey: id) else { return }
        if !active.values.contains(where: { $0.token == request.token }) {
            request.task.cancel()
        }
    }

    package func cancel(id: String) {
        remove(id: id)
        startAvailable()
    }

    package func cancel(source: Source? = nil, account: String? = nil) {
        func matches(_ input: DecisionInput) -> Bool {
            (source == nil || source == (input.source.agent ? .local : input.source))
                && (account == nil || account == input.account)
        }
        if account == nil && (source == nil || source == .gmail) { existingMail = nil }
        skipped = skipped.filter { !matches($0.value) }
        cancelJobs { matches($0.input) }
        startAvailable()
    }

    package func reset() {
        cancel()
        appleRefusals = [:]
        retryAfter = .distantPast
        lastMilliseconds = nil
        issue = nil
    }

    private func nextBatch() -> [Job]? {
        guard let next = pending.first else { return nil }
        let limit = next.input.engine.decisionAPI == nil ? 1 : 4
        guard Set(active.values.map(\.token)).count < limit else { return nil }

        var size = 1
        if let group = next.mailGroup {
            while size < min(pending.count, Decisions.groupSize), pending[size].mailGroup == group,
                pending[size].input.account == next.input.account
            {
                size += 1
            }
        }
        let jobs = Array(pending.prefix(size))
        pending.removeFirst(size)
        return jobs.filter { $0.current($0.input) }
    }

    private func startAvailable() {
        while let jobs = nextBatch() {
            guard !jobs.isEmpty else { continue }
            let token = UUID()
            let inputs = jobs.map(\.input)
            let task = Task<Void, Never> { [weak self] in
                await self?.run(inputs, token: token)
            }
            for job in jobs {
                active[job.input.id] = Active(job: job, token: token, task: task)
            }
        }
        updateProgress()
    }

    private func updateProgress() {
        count = active.count + pending.count
        processingCount = active.count
        var live = Set(pending.lazy.prefix(while: \.live).compactMap(\.liveGmailID))
        live.formUnion(active.values.lazy.compactMap(\.job.liveGmailID))
        liveGmailIDs = live
        if existingMail?.running == true {
            let processing = active.values.count(where: \.job.existing)
            existingMail?.processing = processing
            existingMail?.remaining = pending.count(where: \.existing) + processing
        }
    }

    private func run(_ inputs: [DecisionInput], token: UUID) async {
        func currentJob(_ input: DecisionInput) -> Job? {
            guard !Task.isCancelled, let request = active[input.id], request.token == token,
                request.job.current(input)
            else { return nil }
            return request.job
        }
        defer {
            for input in inputs where active[input.id]?.token == token { active[input.id] = nil }
            startAvailable()
        }
        let start = ContinuousClock.now
        do {
            let results = try await provider.classify(inputs) { currentJob($0) != nil }
            for (input, outcome) in results {
                guard let job = currentJob(input) else { continue }
                handle(outcome, for: job, started: start)
            }
        } catch {
            guard let input = inputs.first(where: { currentJob($0) != nil }) else { return }
            pause(after: error, api: input.engine.decisionAPI)
        }
    }

    private func handle(_ outcome: DecisionOutcome, for job: Job, started: ContinuousClock.Instant) {
        switch outcome {
        case .decision(let decision):
            appleRefusals[job.input.id] = nil
            issue = nil
            lastMilliseconds = Int(started.duration(to: .now) / .milliseconds(1))
            job.deliver(job.input, decision)
            if job.existing {
                existingMail?.sorted += 1
                if job.isHidden?(job.input) ?? decision.canHide { existingMail?.hidden += 1 }
            }
        case .retry:
            var single = job
            single.transaction = nil
            insert(single)
        case .refused:
            if job.input.engine == .appleIntelligence && job.input.source == .gmail {
                appleRefusals[job.input.id] = job.input.revision
            }
            if job.existing { existingMail?.refused += 1 }
        }
    }

    private func pause(after error: Error, api: DecisionAPI?) {
        if let api {
            issue = (error as? DecisionError ?? .noKey).message(for: api)
        } else {
            issue = error.localizedDescription
        }
        retryAfter = Date.now.addingTimeInterval(60)
        // History requires a new pass. Retain only live arrivals for manual retry.
        for request in active.values {
            if !request.job.existing { remember(request.job.input) }
            request.task.cancel()
        }
        for job in pending where !job.existing { remember(job.input) }
        pending = []
        active = [:]
    }
}
