import RocketCore
import SwiftUI

struct SummarySettings: View {
    @Bindable var m: Model
    @Environment(\.scenePhase) private var phase
    @State private var available = false

    var body: some View {
        Form {
            Section {
                ForEach(SummaryMode.allCases, id: \.self) { mode in
                    let selected = m.summaryMode == mode
                    Button {
                        if !selected { m.summaryMode = mode }
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(mode.rawValue).fontWeight(.medium)
                                Text(mode.detail).font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if selected { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }
                        .padding(.vertical, 4).contentShape(.rect)
                    }
                    .foregroundStyle(.primary)
                    .accessibilityIdentifier("summaries-\(mode.rawValue)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            } header: {
                Text("In conversations")
            } footer: {
                if !available {
                    Text(
                        AppleTriage.unavailableReason
                            ?? "Apple Intelligence is unavailable. Rocket will use your choice when it becomes available."
                    )
                }
            }
            if m.automaticSummaries {
                Section {
                    Toggle("Show preview", isOn: $m.showSummaryPreview)
                } footer: {
                    Text("Show the latest point above the conversation. Tap AI Summary to read the rest.")
                }
            }
            Section {
                Explanation(
                    "On this device", icon: "lock",
                    "Apple Intelligence summarizes up to ten recent messages. Team discussions and private notes stay out."
                )
                Explanation(
                    "Check the details", icon: "text.magnifyingglass",
                    "A summary can miss a detail. Check the original messages before acting on dates or decisions.")
            }
        }
        .navigationTitle("AI Summaries").navigationBarTitleDisplayMode(.inline)
        .onChange(of: phase, initial: true) { if phase == .active { available = m.summaries.available() } }
    }
}
