import AppKit
import RocketCore
import SwiftUI

struct PreferencesView: View {
    @Bindable var m: Model

    var body: some View {
        TabView(selection: $m.settingsSection) {
            Tab("General", systemImage: "gearshape", value: SettingsSection.general) {
                GeneralSettings(m: m)
            }
            Tab("Connections", systemImage: "person.crop.circle", value: SettingsSection.connections) {
                Connections(m: m)
            }
            Tab("Agents", systemImage: "sparkles", value: SettingsSection.agents) {
                AgentSettings(m: m)
            }
            Tab("Triage", systemImage: "tray.2", value: SettingsSection.triage) {
                TriageSettings(m: m)
            }
        }
        .formStyle(.grouped)
        .frame(width: 620, height: m.settingsSection == .general ? 450 : 560)
    }
}

struct SettingsSheet<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title2.bold()).padding(.horizontal, 20).padding(.top, 18)
            content().formStyle(.grouped)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }.padding(.horizontal, 20).padding(.bottom, 16)
        }.frame(width: 580, height: 470)
    }
}

private struct GeneralSettings: View {
    @Bindable var m: Model
    var body: some View {
        Form {
            Section {
                AppearancePicker(selection: $m.db.preferences.appearance)
                SidebarBackgroundPicker()
            }
            Section {
                Picker("Check for messages", selection: $m.db.preferences.refreshSchedule) {
                    Text("Automatically").tag(RefreshSchedule.automatic)
                    Text("Manually").tag(RefreshSchedule.minutes(0))
                }
                if m.canNotifyAboutMail, let access = m.notificationAccess {
                    LabeledContent("Priority notifications", value: access.summary)
                }
                SemanticRow(model: m)
            } header: {
                Text("Inbox")
            } footer: {
                if m.canNotifyAboutMail {
                    Text("Change alerts, previews and the Dock badge in System Settings → Notifications → Rocket.")
                }
            }
            Section {
                Picker("AI Summaries", selection: $m.summaryMode) {
                    ForEach(SummaryMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                if m.automaticSummaries {
                    Toggle("Start expanded", isOn: $m.showSummaryPreview)
                }
            } footer: {
                Text(
                    m.summaries.available()
                        ? m.summaryMode.detail + " Apple Intelligence runs on this Mac."
                        : "Summaries require Apple Intelligence on this Mac.")
            }
            if m.updates.configured { UpdateSettings(updates: m.updates) }
        }
    }
}

struct SampleSettings: View {
    @Bindable var m: Model
    @Environment(\.dismiss) private var dismiss
    @State private var reset = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Sample Inbox").font(.title2.bold())
            Toggle("Show sample inbox", isOn: $m.db.preferences.showSample)
                .onChange(of: m.db.preferences.showSample) { _, shown in
                    if !shown { m.clearSampleNavigation() }
                }
            Text("Sample replies stay on this Mac. Writing tools may share text with your model provider.")
                .foregroundStyle(.secondary)
            HStack {
                Button("Reset Samples…") { reset = true }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 400)
            .alert("Reset sample threads?", isPresented: $reset) {
                Button("Reset", role: .destructive) {
                    m.clearSampleNavigation()
                    for item in m.db.items where item.sample {
                        m.jobs[item.id]?.cancel()
                        m.summaries.cancel(id: item.id)
                    }
                    m.db.items.removeAll { $0.sample }
                    m.db.items += Samples.make()
                    m.db.preferences.showSample = true
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Changes to sample threads will be lost. Connected accounts are unaffected.")
            }
    }
}
