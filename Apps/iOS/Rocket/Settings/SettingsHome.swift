import RocketCore
import SwiftUI

struct SettingsHome: View {
    @Bindable var m: Model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Accounts") {
                    ForEach(m.db.mailboxes) { box in
                        NavigationLink {
                            AccountSettings(m: m, connection: box.id)
                        } label: {
                            AccountLabel(m: m, box: box)
                        }
                    }
                    if !GoogleClients.bundled.personal || !GoogleClients.bundled.available(for: m.db.mailboxes).isEmpty
                    {
                        NavigationLink {
                            ConnectGmail(m: m) {
                                if m.db.mailboxes.count == 1 { dismiss() }
                            }
                        } label: {
                            Label("Add Gmail account", systemImage: "plus.circle.fill").foregroundStyle(.tint)
                        }
                    }
                }
                Section {
                    NavigationLink {
                        InboxSettings(m: m)
                    } label: {
                        PreferenceLabel("Inbox & Appearance", "tray.fill", .blue)
                    }
                    NavigationLink {
                        SearchSettings(m: m)
                    } label: {
                        PreferenceLabel("Search", "magnifyingglass", .indigo)
                    }
                    NavigationLink {
                        WritingSettings(m: m)
                    } label: {
                        PreferenceLabel("Writing", "pencil", .purple)
                    }
                    NavigationLink {
                        SummarySettings(m: m)
                    } label: {
                        LabeledContent {
                            Text(m.summaryMode.rawValue)
                        } label: {
                            PreferenceLabel("AI Summaries", "sparkles", .pink)
                        }
                    }.accessibilityIdentifier("AI Summaries")
                    NavigationLink {
                        TriageSettings(m: m)
                    } label: {
                        LabeledContent {
                            Text(m.activeSorting.phoneName)
                        } label: {
                            PreferenceLabel("Triage", "line.3.horizontal.decrease", .orange)
                        }.accessibilityIdentifier("Triage")
                    }
                }
                Section {
                    NavigationLink {
                        PrivacySettings(m: m)
                    } label: {
                        PreferenceLabel("Privacy", "hand.raised.fill", .teal)
                    }
                    NavigationLink {
                        SampleSettings(m: m)
                    } label: {
                        LabeledContent {
                            Text(m.db.preferences.showSample ? "On" : "Off")
                        } label: {
                            PreferenceLabel("Sample Inbox", "tray.full.fill", .red)
                        }
                    }
                    NavigationLink {
                        AboutRocket()
                    } label: {
                        Label {
                            Text("About Rocket")
                        } icon: {
                            Artwork.rocket.resizable().scaledToFit().frame(width: 37, height: 37)
                        }
                    }
                }
            }
            .environment(\.defaultMinListRowHeight, 50)
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .mailAlert(m)
    }
}

struct PreferenceLabel: View {
    let text: String
    let symbol: String
    let color: Color

    init(_ text: String, _ symbol: String, _ color: Color) {
        self.text = text
        self.symbol = symbol
        self.color = color
    }

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white).frame(width: 29, height: 29)
                .background(color.gradient, in: .rect(cornerRadius: 8))
        }
    }
}

struct SettingsIntro: View {
    let title: String
    let symbol: String
    let color: Color
    let detail: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.largeTitle).foregroundStyle(color.gradient).accessibilityHidden(true)
            Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            Text(detail).foregroundStyle(.secondary).font(.callout)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity).padding(.vertical, 12)
    }
}
