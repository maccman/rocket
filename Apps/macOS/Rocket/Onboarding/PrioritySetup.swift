import RocketCore
import RocketMetal
import SwiftUI

extension Model {
    /// Downloading or checking progress is independent of the choice to start using d3.
    /// Only apply the pending choice if a mailbox from that setup is still connected.
    func activateDownloadedModel(for accounts: Set<Connection>) {
        guard writable, db.preferences.triage == .onDevice, !accounts.isDisjoint(with: db.connections) else { return }
        TriageSetup(model: self).setEnabled(true, for: .gmail)
    }

    /// This flow can only enable local processing. Cloud providers require separate setup in Settings.
    func setupPriority(_ engine: TriageEngine, summaries enabled: Bool?) {
        guard writable, engine == .local || engine.runsOnMac else { return }
        let setup = TriageSetup(model: self)
        setup.select(engine)
        if let enabled, summaries.available() {
            if enabled || summaryMode != .onRequest { automaticSummaries = enabled }
        } else if db.preferences.onboarding?.firstRun == true && db.preferences.automaticSummaries == nil {
            automaticSummaries = false
        }
        if engine == .onDevice && !deviceModel.installed {
            // No attempt to classify with a partial model. The app owns the download across steps.
            setup.setEnabled(false, for: .gmail)
            let accounts = Set(db.connections)
            deviceModel.install { [weak self] in
                self?.activateDownloadedModel(for: accounts)
            }
        } else {
            setup.setEnabled(engine.runsOnMac, for: .gmail)
        }
        save()
    }
}

struct PrioritySetup: View {
    let m: Model
    @State private var choice: TriageEngine = .local
    @State private var summarize = false
    @State private var reason: String?
    @State private var explaining = false
    @State private var downloading = false

    private var device: DeviceModel { m.deviceModel }
    private var summaryChoice: Bool? { reason == nil ? summarize : nil }
    private var primary: String {
        switch choice {
        case .appleIntelligence: "Use Apple Intelligence"
        case .onDevice: "Use on-device AI"
        default: "Use local rules"
        }
    }

    var body: some View {
        SetupPane(
            title: "Set up Priority",
            subtitle:
                "Priority shows conversations that need your attention. Choose how Rocket finds them across your accounts.",
            back: { m.showSetup(.gmail) }
        ) {
            VStack(spacing: 11) {
                SetupOption(
                    title: "Apple Intelligence", detail: "Finds requests and important replies on this Mac.",
                    tag: reason == nil ? "Available" : "Unavailable", selected: choice == .appleIntelligence,
                    select: { choice = .appleIntelligence }
                ) {
                    Image(systemName: "apple.intelligence").setupIcon(.purple)
                }
                SetupOption(
                    title: "On-device AI", detail: "Works offline after downloading d3 from Hugging Face.",
                    tag: device.installed ? "Installed" : device.busy ? "Downloading" : "3.7 GB",
                    selected: choice == .onDevice, select: { choice = .onDevice }
                ) {
                    Image(systemName: "cpu").setupIcon(.blue)
                }
                SetupOption(
                    title: "Local rules only", detail: "Uses stars, past replies and Gmail labels without AI.",
                    selected: choice == .local,
                    select: {
                        choice = .local
                        if reason == nil { summarize = false }
                    }
                ) {
                    Image(systemName: "slider.horizontal.3").setupIcon(.secondary)
                }
            }
            if let recipient = m.db.preferences.triage.cloudRecipient,
                m.db.preferences.triageSources?.isEmpty == false
            {
                SetupHint(
                    "cloud",
                    "Choosing a local method replaces \(recipient) for triage. Skip this step to keep your settings.")
            }
            if reason != nil, choice == .appleIntelligence {
                SetupHint("info.circle", "Choose another option or skip this step.")
            } else if choice == .onDevice, !DeviceClassifier.supported {
                SetupHint("info.circle", "The d3 model needs an Apple silicon Mac with Metal.")
            } else if let issue = device.issue, choice == .onDevice {
                SetupHint("exclamationmark.triangle", issue, warning: true)
            }
            Toggle(isOn: $summarize) {
                SetupLabel("Summarize automatically", reason ?? "Uses Apple Intelligence on this Mac.")
            }.toggleStyle(.switch).disabled(reason != nil)
            Button("How Priority works", systemImage: "chevron.right") { explaining = true }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .alert("How Priority works", isPresented: $explaining) {
                    Button("Done") {}
                } message: {
                    Text(
                        "Rocket learns from the conversations you star, reply to and mark as Priority. Apple Intelligence and d3 can also check subjects and excerpts from your synced mail, including the last 30 days, on this Mac. You can change this in Settings → Triage."
                    )
                }
        } actions: {
            Button("Skip for now") { m.skipSetupStep() }.buttonStyle(SetupLink())
            if choice == .onDevice && (!device.installed || device.busy) {
                let viewing = device.busy
                Button(viewing ? "View download" : "Download model") {
                    if !viewing && !device.busy && !device.installed { device.install() }
                    downloading = true
                }
                .buttonStyle(SetupPrimary()).keyboardShortcut(.defaultAction).disabled(!allowed)
            } else {
                Button(primary) {
                    refresh()
                    guard allowed, choice != .onDevice || device.installed else { return }
                    m.setupPriority(choice, summaries: summaryChoice)
                    m.showSetup(.assistant)
                }
                .buttonStyle(SetupPrimary()).keyboardShortcut(.defaultAction).disabled(!allowed)
            }
        }
        .onAppear {
            summarize = m.automaticSummaries
            refresh()
            let current = m.db.preferences.triage
            choice = current == .local || current.runsOnMac ? current : (reason == nil ? .appleIntelligence : .local)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
        .sheet(isPresented: $downloading) {
            VStack(alignment: .leading, spacing: 16) {
                Text("On-device AI").font(.title2.bold())
                Text(
                    "Choose whether to use d3 for Priority across your Gmail accounts. You can continue setup while it downloads."
                ).foregroundStyle(.secondary)
                if let progress = device.progress {
                    ProgressView(value: progress) {
                        Text(progress == 1 ? "Verifying d3…" : "d3 mini · 3.7 GB")
                    } currentValueLabel: {
                        Text(progress, format: .percent).monospacedDigit()
                    }
                } else if let issue = device.issue {
                    SetupHint("exclamationmark.triangle", issue, warning: true)
                } else {
                    Text(device.installed ? "Installed" : "Download cancelled")
                }
                HStack {
                    if device.busy {
                        Button("Cancel download") {
                            device.cancel()
                            downloading = false
                        }
                    }
                    Spacer()
                    Button("Back") { downloading = false }.keyboardShortcut(.cancelAction)
                    Button(device.busy ? "Use d3 when ready" : "Use on-device AI") {
                        guard m.setupStep == .priority else { return }
                        m.setupPriority(.onDevice, summaries: summaryChoice)
                        downloading = false
                        m.showSetup(.assistant)
                    }.keyboardShortcut(.defaultAction).disabled(device.progress == nil && !device.installed)
                }
            }.padding(24).frame(width: 485).interactiveDismissDisabled()
        }
    }

    private var allowed: Bool {
        switch choice {
        case .appleIntelligence: reason == nil
        case .onDevice: DeviceClassifier.supported && (!device.busy || device.progress != nil)
        default: true
        }
    }

    private func refresh() {
        let unavailable = AppleTriage.unavailableReason
        if unavailable != nil {
            summarize = m.db.preferences.automaticSummaries ?? false
        } else if reason != nil {
            summarize = m.automaticSummaries
        }
        reason = unavailable
        device.refresh()
    }
}
