import RocketCore
import SwiftUI

typealias SetupStep = OnboardingProgress.Step

extension Model {
    var setupStep: SetupStep? {
        guard writable, let progress = db.preferences.onboarding, !progress.deferred else { return nil }
        if db.mailboxes.isEmpty && progress.step != .welcome { return .gmail }
        return progress.step
    }

    var canResumeSetup: Bool {
        writable && setupStep == nil && composing == nil && delivery == nil && pendingSend == nil && quickLookup == nil
            && !showSamples && !showKeys && customSnooze == nil
    }

    func resumeSetup() {
        guard canResumeSetup else { return }
        let next = db.mailboxes.isEmpty ? .gmail : db.preferences.onboarding?.step ?? .gmail
        showSetup(next)
    }

    func showSetup(_ step: SetupStep) {
        db.preferences.onboarding = db.preferences.onboarding?.moving(to: step) ?? .init(step)
        save()
    }

    /// On a fresh install, skipping an optional feature keeps it off. Returning via Help
    /// leaves the user's existing choices alone, including choices made in Settings.
    func skipSetupStep() {
        guard let progress = db.preferences.onboarding, !progress.deferred else { return }
        switch setupStep {
        case .priority:
            if progress.firstRun, db.preferences.automaticSummaries == nil { automaticSummaries = false }
            showSetup(.assistant)
        case .assistant:
            if progress.firstRun, db.preferences.showAgentNotifications == nil { showsAgentNotifications = false }
            showSetup(.inbox)
        default: break
        }
    }

    func deferSetup() {
        guard let step = setupStep, let progress = db.preferences.onboarding else { return }
        let empty = db.mailboxes.isEmpty
        // Only the explicit “Try the sample inbox” action may reveal previously hidden samples.
        if empty && step == .welcome { db.preferences.showSample = true }
        let samples = empty && db.preferences.showSample && (step == .welcome || progress.firstRun)
        db.preferences.onboarding = progress.moving(to: empty ? .gmail : step, deferred: true)
        showInbox(scope: samples ? .priority : inboxScope)
        if samples, let example = rows.first(where: \.sample) { open(example.id) }
    }

    func finishSetup(scope: InboxScope, opening item: Item? = nil) {
        guard !db.mailboxes.isEmpty else { return }
        db.preferences.onboarding = nil
        db.preferences.preferAll = scope == .all
        showInbox(scope: scope)
        if let item, visibleItem(item.id) != nil { open(item.id) }
    }

    private func showInbox(scope: InboxScope) {
        selection = nil
        route = Route(scope: scope)
        backStack = []
        forwardStack = []
        save()
    }
}

struct Onboarding: View {
    let m: Model
    let step: SetupStep
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var gmail: AccountSetup?

    var body: some View {
        Group {
            if step == .welcome {
                Welcome(m: m)
            } else {
                HStack(spacing: 0) {
                    SetupSidebar(m: m, current: step)
                    Divider()
                    VStack(spacing: 0) {
                        HStack {
                            Text("Step \(step.number) of 4")
                            Spacer()
                            if step != .inbox {
                                Button("Finish later") {
                                    gmail?.cancel()
                                    m.deferSetup()
                                }.buttonStyle(.plain)
                            }
                        }.font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                            .padding(.top, 20).frame(height: 70)
                        Group {
                            switch step {
                            case .welcome: EmptyView()
                            case .gmail:
                                if let gmail { GmailSetup(m: m, setup: gmail) }
                            case .priority: PrioritySetup(m: m)
                            case .assistant: AssistantSetup(m: m)
                            case .inbox: InboxPreview(m: m)
                            }
                        }.id(step).transition(.opacity)
                    }
                    .frame(maxWidth: 640, maxHeight: 650)
                    .padding(.horizontal, 48)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .onChange(of: step, initial: true) { _, next in
            // Load a Mac's optional desktop client once, only while showing the Gmail step.
            gmail?.cancel()
            gmail = next == .gmail ? AccountSetup() : nil
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: step)
        .tint(.setupControl)
        .background(Color.paper)
        .frame(minWidth: 880, minHeight: 600)
        .ignoresSafeArea()
        .navigationTitle("")
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbar(removing: .title)
    }
}

extension SetupStep {
    fileprivate var number: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    fileprivate var title: String {
        switch self {
        case .welcome: "Welcome"
        case .gmail: "Gmail"
        case .priority: "Priority"
        case .assistant: "Assistant"
        case .inbox: "Your inbox"
        }
    }
}

private struct Welcome: View {
    let m: Model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 205, height: 205)
                .shadow(color: .red.opacity(0.22), radius: 17, y: 12)
                .accessibilityHidden(true)
                .offset(y: appeared ? 0 : 9)
                .opacity(appeared ? 1 : 0)
            HStack(spacing: 12) {
                Text("Welcome to")
                Text("Rocket").foregroundStyle(
                    LinearGradient(colors: [.rocket, .red], startPoint: .leading, endPoint: .trailing))
            }
            .font(.system(size: 54, weight: .bold)).tracking(-1.8)
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            .padding(.top, 18)
            Text("Email that feels like chat.").font(.system(size: 23)).foregroundStyle(
                Color.paired(0x605055, 0xD7CAD8)
            )
            .padding(.top, 10)
            Button {
                m.showSetup(.gmail)
            } label: {
                HStack(spacing: 12) {
                    Text("Get started")
                    Image(systemName: "arrow.right")
                }
            }.buttonStyle(SetupPrimary(large: true)).keyboardShortcut(.defaultAction).padding(.top, 38)
            Button(m.db.mailboxes.isEmpty ? "Try the sample inbox" : "Return to inbox") { m.deferSetup() }
                .buttonStyle(SetupLink())
                .font(.system(size: 15, weight: .medium)).padding(.top, 20)
        }
        .padding(.top, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SetupArtwork(name: "Welcome"))
        .onAppear {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.38)) { appeared = true }
        }
    }
}

private struct SetupSidebar: View {
    let m: Model
    let current: SetupStep

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 54, height: 54)
                Text("Rocket").font(.system(size: 23, weight: .bold)).tracking(-0.6)
            }.padding(.leading, 26).padding(.top, 64).padding(.bottom, 53)
            ForEach(SetupStep.allCases.dropFirst(), id: \.self) { step in
                let past = step.number < current.number
                let active = step == current
                let label =
                    HStack(spacing: 13) {
                        ZStack {
                            if active {
                                Circle().fill(Color.setupControl.gradient)
                                Text("\(step.number)").foregroundStyle(.white)
                            } else if past {
                                Circle().fill(Color.rocket.opacity(0.11))
                                Image(systemName: "checkmark").foregroundStyle(Color.rocket)
                            } else {
                                Circle().stroke(.secondary.opacity(0.35))
                                Text("\(step.number)")
                            }
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 27, height: 27)
                        .background(Circle().fill(Color.rocket.opacity(active ? 0.10 : 0)).padding(-4))
                        Text(step.title).font(.system(size: 15, weight: active ? .semibold : .medium))
                    }
                    .foregroundStyle(active ? Color.rocket : past ? Color.primary : Color.paired(0x675C61, 0xC8C0CB))
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Step \(step.number), \(step.title)")
                    .accessibilityValue(active ? "Current" : past ? "Completed" : "")
                if past {
                    Button {
                        m.showSetup(step)
                    } label: {
                        label
                    }.buttonStyle(.plain)
                } else {
                    label
                }
                if step != .inbox {
                    Rectangle().fill(.secondary.opacity(0.25))
                        .frame(width: 1, height: 19).padding(.leading, 13).padding(.vertical, 3)
                }
            }.padding(.leading, 37)
            if current.number > SetupStep.priority.number, m.db.preferences.triage == .onDevice {
                if let value = m.deviceModel.progress {
                    ProgressView(value: value) {
                        Text(value == 1 ? "Verifying d3…" : "Downloading d3")
                    } currentValueLabel: {
                        Text(value, format: .percent)
                    }.padding(.horizontal, 37).padding(.top, 24)
                } else if m.deviceModel.issue != nil {
                    Button("Retry d3 download", systemImage: "exclamationmark.triangle") { m.showSetup(.priority) }
                        .buttonStyle(SetupLink()).padding(.leading, 37).padding(.top, 24)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(minWidth: 238, idealWidth: 277, maxWidth: 277, maxHeight: .infinity, alignment: .leading)
        .background(SetupArtwork(name: "Steps"))
    }
}

/// Rendered from the same clouds and paper plane as the Rocket website.
private struct SetupArtwork: View {
    let name: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            if let image = Self.images[scheme == .dark ? name + "Dark" : name] {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                LinearGradient(colors: [.paper, .orange.opacity(0.18), .paper], startPoint: .top, endPoint: .bottom)
            }
        }.accessibilityHidden(true)
    }

    private static let images = ["Welcome", "Steps", "WelcomeDark", "StepsDark"].reduce(into: [String: NSImage]()) {
        result, name in
        result[name] = NSImage(contentsOf: SkillLibrary.resources.appendingPathComponent("Onboarding/\(name)@2x.png"))
    }
}
