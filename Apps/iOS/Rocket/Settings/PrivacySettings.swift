import Contacts
import RocketCore
import SwiftUI

struct PrivacySettings: View {
    @Bindable var m: Model
    @AppStorage("privacyCover") private var privacyCover = true
    @Environment(\.openURL) private var openURL

    var body: some View {
        Form {
            Section {
                Toggle("Hide in app switcher", isOn: $privacyCover)
            } header: {
                Text("Screen")
            } footer: {
                Text("Cover Rocket’s window when you switch apps.")
            }
            Section {
                Toggle(
                    "Use device contacts",
                    isOn: Binding(
                        get: { m.db.preferences.useMacPhotos == true },
                        set: { m.db.preferences.useMacPhotos = $0 }
                    )
                ).disabled(m.db.mailboxes.isEmpty)
                switch m.photos.localAccess {
                case .denied, .restricted, .limited:
                    Button("Manage contact access in Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                default: EmptyView()
                }
            } header: {
                Text("Sender photos")
            } footer: {
                if m.db.mailboxes.isEmpty {
                    Text("Connect Gmail to use device contacts for sender photos.")
                } else {
                    Text(
                        "Match senders by email address using contacts you allow. Manage Google photos under each Gmail account."
                    )
                }
            }
            Section("On this device") {
                Explanation(
                    "Mail and drafts", icon: "cylinder",
                    "Rocket keeps a local copy of mail, drafts, notes and sorting rules. This data is excluded from device backups."
                )
                Explanation(
                    "Sign-in details", icon: "key",
                    "Google sign-ins and AI keys stay in Keychain on this device. Pause an account to require unlock for its Google sign-in."
                )
                Explanation(
                    "Mail while locked", icon: "lock",
                    "After the first unlock following a restart, Rocket can access each syncing account’s address, sync progress and full Google sign-in, including permission to send. It only reads Gmail while locked. Your inbox, drafts, notes and AI keys stay locked."
                )
                Explanation(
                    "Priority", icon: "star",
                    "Your Mac shares Priority decisions through hidden Gmail labels. Anyone with mailbox access can see them."
                )
                Explanation("Sharing", icon: "hand.raised", sharing)
                Explanation(
                    "Search", icon: "magnifyingglass",
                    "Rocket searches locally until you tap Search Gmail. That sends your query to Google.")
            }
        }
        .navigationTitle("Privacy").navigationBarTitleDisplayMode(.inline)
    }

    private var sharing: String {
        if let api = m.db.preferences.triage.decisionAPI, m.db.preferences.triageSources?.contains(.gmail) == true {
            return
                "\(api.rawValue) receives the subject and an excerpt of eligible Gmail messages. Change this in Triage."
        }
        return "Cloud sorting is off. Rocket uses your device for its own writing suggestions."
    }
}

struct SampleSettings: View {
    @Bindable var m: Model
    @State private var resetting = false

    var body: some View {
        Form {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear.frame(height: 108).overlay {
                    Image(uiImage: UIImage(named: "ContactDawn.jpg") ?? UIImage()).resizable().scaledToFill()
                }.clipped().accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Try a conversation").font(.title3.bold())
                    Text(
                        "Open November invoice to switch between a team discussion and a reply to Anna. Simulated sends stay on this device."
                    )
                    .foregroundStyle(.secondary)
                }.padding(20)
            }.listRowInsets(EdgeInsets())
            Section {
                Toggle("Show sample inbox", isOn: $m.db.preferences.showSample)
                    .onChange(of: m.db.preferences.showSample) { _, showing in
                        if !showing { m.clearSampleNavigation() }
                    }
            } footer: {
                Text("You can hide the samples and return to them later without losing your changes.")
            }
            Section {
                Button("Reset samples", role: .destructive) { resetting = true }
            } footer: {
                Text("Restore the original messages and discard your sample edits. Connected accounts are unaffected.")
            }
        }
        .navigationTitle("Sample Inbox").navigationBarTitleDisplayMode(.inline)
        .alert("Reset sample inbox?", isPresented: $resetting) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) { m.resetSamples() }
        } message: {
            Text(
                "Your edits to fictional messages will be lost. Connected Gmail accounts and their drafts stay as they are."
            )
        }
    }
}

struct AboutRocket: View {
    private var version: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? ""
        let build = info?["CFBundleVersion"] as? String ?? ""
        return "Version \(version) (\(build))"
    }

    var body: some View {
        Form {
            VStack(spacing: 8) {
                Artwork.rocket.resizable().scaledToFit().frame(width: 115).accessibilityHidden(true)
                Text("Rocket").font(.largeTitle.bold())
                Text(version).font(.subheadline).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity).listRowBackground(Color.clear)
            Section {
                resource("User guide", "book.fill", .blue, "blob/main/Apps/iOS/README.md")
                resource("Source code", "chevron.left.forwardslash.chevron.right", .indigo, "")
                resource("Report an issue", "bubble.left.and.bubble.right.fill", .teal, "issues/new")
            }
            Section {
                resource("Privacy & security", "lock.shield.fill", .green, "blob/main/SECURITY.md")
                resource("License", "doc.text.fill", .gray, "blob/main/LICENSE")
            } footer: {
                Text("Email that feels like chat.").frame(maxWidth: .infinity).padding(.top)
            }
        }
        .navigationTitle("About Rocket").navigationBarTitleDisplayMode(.inline)
    }

    private func resource(_ title: String, _ icon: String, _ color: Color, _ path: String) -> some View {
        Link(destination: URL(string: "https://github.com/maccman/rocket/" + path)!) {
            HStack {
                PreferenceLabel(title, icon, color)
                Spacer()
                Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
            }
        }.foregroundStyle(.primary)
    }
}
