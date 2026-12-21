import RocketCore
import SwiftUI

struct WritingSettings: View {
    @Bindable var m: Model
    @AppStorage("suggestSubjects") private var suggestSubjects = true
    @State private var unavailable = AppleTriage.unavailableReason
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Form {
            if let unavailable {
                SettingsIntro(
                    title: "Apple Intelligence is unavailable", symbol: "sparkles", color: .purple,
                    detail: unavailable)
                Section("Writing without suggestions") {
                    Explanation(
                        "Write and reply", icon: "square.and.pencil",
                        "You can still edit drafts, choose recipients and add files.")
                    Explanation(
                        "Subjects", icon: "text.alignleft",
                        "Leave the subject empty to use the first line of your message or the name of your attachment.")
                    Explanation(
                        "Your draft stays private", icon: "lock",
                        "Rocket won’t send your draft to a cloud service for a suggestion.")
                }
                Button("Check availability again") { self.unavailable = AppleTriage.unavailableReason }
            } else {
                SettingsIntro(
                    title: "Apple Intelligence", symbol: "sparkles", color: .purple,
                    detail: "Rocket uses the model on this device for summaries and writing suggestions.")
                Section {
                    Toggle("Automatic summaries", isOn: $m.automaticSummaries)
                    Toggle("Suggest subjects", isOn: $suggestSubjects)
                    NavigationLink("Reply style") { ReplyStyleSettings(m: m) }
                } header: {
                    Text("Reading and writing")
                } footer: {
                    Text(
                        "Tap Suggest Reply in a conversation to get a draft. Check the text and recipients before sending."
                    )
                }
                Section("Edit a draft") {
                    Explanation(
                        "Writing Tools", icon: "apple.writing.tools",
                        "Select text in your draft and choose Writing Tools to proofread, rewrite or change its tone.")
                }
            }
        }
        .navigationTitle("Writing").navigationBarTitleDisplayMode(.inline)
        .onChange(of: phase) { if phase == .active { unavailable = AppleTriage.unavailableReason } }
    }
}

private struct ReplyStyleSettings: View {
    @Bindable var m: Model
    var body: some View {
        Form {
            Section {
                TextField("Keep replies brief and skip the sign-off", text: $m.db.preferences.voice, axis: .vertical)
                    .lineLimit(5...10).accessibilityLabel("Writing instructions")
            } header: {
                Text("Instructions")
            } footer: {
                Text("These instructions apply when you ask Rocket to suggest a reply.")
            }
            Section {
                Toggle("Match my writing style", isOn: $m.db.preferences.learnVoice)
            } footer: {
                Text(
                    "Rocket can use up to three of your recent replies to the same person as examples. They stay on this device."
                )
            }
            Section("What Rocket can use") {
                LabeledContent {
                    Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityLabel("Included")
                } label: {
                    PreferenceLabel("Customer email", "envelope.fill", .blue)
                }
                LabeledContent {
                    Text("Excluded")
                } label: {
                    PreferenceLabel("Team discussion", "lock.fill", .green)
                }
                LabeledContent {
                    Text("Excluded")
                } label: {
                    PreferenceLabel("Private notes", "note.text", .purple)
                }
                LabeledContent {
                    Text("Excluded")
                } label: {
                    PreferenceLabel("Attachments", "paperclip", .gray)
                }
            }
        }
        .navigationTitle("Reply Style").navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
    }
}
