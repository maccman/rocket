import RocketCore
import SwiftUI

enum InboxTint: String, CaseIterable {
    case dawn = "Dawn"
    case dusk = "Dusk"
    case ocean = "Ocean"
    case plain = "None"

    var color: Color {
        switch self {
        case .dawn: .paired(0xFFE8E1, 0x35222B)
        case .dusk: .paired(0xEBE8FF, 0x2B2441)
        case .ocean: .paired(0xDCF3F6, 0x162F38)
        case .plain: .paper
        }
    }

    var swatch: Color {
        switch self {
        case .dawn: .paired(0xFFB18F, 0xFFA582)
        case .dusk: .paired(0xA89CE5, 0xCABBFF)
        case .ocean: .paired(0x74BBCF, 0x79CDDF)
        case .plain: .gray.opacity(0.4)
        }
    }
}

struct InboxSettings: View {
    @Bindable var m: Model
    @AppStorage("inboxTint") private var tint = InboxTint.dawn
    @AppStorage("showPreviews") private var previews = true
    @AppStorage("compactRows") private var compact = false
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        Form {
            Section("Appearance") {
                if type.isAccessibilitySize {
                    Picker("Appearance", selection: $m.db.preferences.appearance) {
                        ForEach(["System", "Light", "Dark"], id: \.self) { name in Text(name) }
                    }.pickerStyle(.navigationLink)
                } else {
                    HStack(spacing: 8) {
                        ForEach(["System", "Light", "Dark"], id: \.self) { name in
                            let selected = m.db.preferences.appearance == name
                            Button {
                                m.db.preferences.appearance = name
                            } label: {
                                VStack(spacing: 8) {
                                    Miniature(appearance: name, tint: tint)
                                        .padding(3)
                                        .overlay {
                                            if selected {
                                                RoundedRectangle(cornerRadius: 16).stroke(.tint, lineWidth: 2)
                                            }
                                        }
                                    Text(name).font(.subheadline.weight(selected ? .semibold : .regular))
                                        .foregroundStyle(selected ? Color.accentColor : .primary)
                                }.frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }.padding(.vertical, 8)
                }
                LabeledContent("Inbox tint") {
                    HStack(spacing: 0) {
                        ForEach(InboxTint.allCases, id: \.self) { choice in
                            Button {
                                tint = choice
                            } label: {
                                Circle().fill(choice.swatch.gradient)
                                    .frame(width: 28, height: 28)
                                    .overlay {
                                        if tint == choice {
                                            Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.black)
                                        } else if choice == .plain {
                                            Image(systemName: "nosign").foregroundStyle(.secondary)
                                        }
                                    }.frame(width: 44, height: 44).contentShape(.rect)
                            }
                            .buttonStyle(.plain).accessibilityLabel(choice.rawValue)
                            .accessibilityAddTraits(tint == choice ? .isSelected : [])
                        }
                    }
                }
            }
            Section("Inbox") {
                Picker(
                    "Open to",
                    selection: Binding(
                        get: { m.db.preferences.preferAll },
                        set: { all in
                            m.db.preferences.preferAll = all
                            if m.route.page == .inbox && m.route.thread == nil {
                                m.route.scope = all ? .all : .priority
                                m.route.expandedPriority = false
                            }
                        })
                ) {
                    Text("Priority").tag(false)
                    Text("All").tag(true)
                }
                Toggle("Message previews", isOn: $previews)
                Toggle("Compact rows", isOn: $compact)
            }
            Section {
                Toggle(
                    "Check automatically",
                    isOn: Binding(
                        get: { m.db.preferences.refreshMinutes > 0 },
                        set: { m.db.preferences.refreshSchedule = $0 ? .automatic : .minutes(0) }
                    ))
            } header: {
                Text("Refresh")
            } footer: {
                if m.db.preferences.refreshMinutes == 0 {
                    Text("Pull down in a mailbox to check for new messages.")
                } else if UIApplication.shared.backgroundRefreshStatus == .available {
                    Text(
                        "Rocket checks while you use the app. iOS decides when to check in the background while the device is unlocked."
                    )
                } else {
                    Text(
                        "Rocket checks while you use the app. Background App Refresh is unavailable. Check Settings → General → Background App Refresh."
                    )
                }
            }
            if m.canNotifyAboutMail, let access = m.notificationAccess,
                let url = URL(string: UIApplication.openNotificationSettingsURLString)
            {
                Section {
                    Link(destination: url) {
                        LabeledContent("Priority notifications") {
                            HStack(spacing: 5) {
                                Text(access.summary)
                                Image(systemName: "arrow.up.forward").font(.footnote).accessibilityHidden(true)
                            }
                        }
                    }
                    .accessibilityLabel("Priority notifications")
                    .accessibilityValue(access.summary)
                } footer: {
                    Text(
                        "The app badge counts unread Priority conversations across accounts. Alerts can show the sender and subject. Change alerts, badges and previews in Settings."
                    )
                }
            }
        }
        .navigationTitle("Inbox & Appearance").navigationBarTitleDisplayMode(.inline)
    }
}

private struct Miniature: View {
    let appearance: String
    let tint: InboxTint

    var body: some View {
        ZStack {
            if appearance != "Dark" { preview.environment(\.colorScheme, .light) }
            if appearance != "Light" {
                preview.environment(\.colorScheme, .dark)
                    .mask {
                        HStack(spacing: 0) {
                            if appearance == "System" { Color.clear }
                            Color.white
                        }
                    }
            }
        }
        .frame(maxWidth: 82).clipShape(.rect(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).stroke(.primary.opacity(0.12)))
        .accessibilityHidden(true)
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 6) {
            Capsule().frame(width: 29, height: 5)
            ForEach([Color.green, .pink, .indigo], id: \.self) { color in
                HStack(spacing: 4) {
                    Circle().fill(color.gradient).frame(width: 10, height: 10)
                    VStack(alignment: .leading, spacing: 2) {
                        Capsule().fill(.primary.opacity(0.7)).frame(width: 19, height: 2)
                        Capsule().fill(.primary.opacity(0.32)).frame(height: 2)
                    }
                }
            }
        }
        .padding(10)
        .background(LinearGradient(colors: [tint.color, Color.paper], startPoint: .top, endPoint: .bottom))
    }
}

struct SearchSettings: View {
    @Bindable var m: Model
    @State private var removing = false

    private var status: String {
        if m.removingSearch { return "Removing…" }
        if let progress = m.indexing { return "\(progress.done) of \(progress.total)" }
        if m.semantic != nil { return m.searchReady ? "Up to date" : "Preparing…" }
        return m.store.hasEmbeddings ? "Saved on device" : "Off"
    }

    var body: some View {
        Form {
            SettingsIntro(
                title: "Search by meaning", symbol: "text.magnifyingglass", color: .indigo,
                detail:
                    "Find a message even if you remember the idea but not the exact words. Keyword matches appear first."
            )
            Section("Example") {
                Label("shipping status", systemImage: "magnifyingglass").foregroundStyle(.secondary)
                HStack {
                    ContactAvatar(name: "Parcel Post", size: 42)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Parcel Post").font(.headline)
                            Spacer()
                            Text("Related").font(.caption.weight(.medium)).foregroundStyle(.indigo)
                        }
                        Text("Your paper samples are out for delivery").font(.subheadline).foregroundStyle(.secondary)
                    }
                }.accessibilityElement(children: .combine)
            }
            Section {
                Toggle(
                    "Search by meaning",
                    isOn: Binding(
                        get: { m.semantic != nil }, set: { m.setSemanticSearch($0) }
                    )
                ).disabled(m.removingSearch)
                LabeledContent("Index", value: status)
                if let error = m.searchFailure { Text(error).font(.callout).foregroundStyle(.secondary) }
            } footer: {
                Text(
                    "Rocket uses the English language model on this device. Turning search by meaning off keeps the index for next time."
                )
            }
            if m.semantic != nil || m.store.hasEmbeddings || m.removingSearch {
                Section {
                    Button("Remove search index", role: .destructive) { removing = true }
                        .disabled(m.removingSearch)
                } footer: {
                    Text("Your messages stay in Rocket. You can still search by keyword.")
                }
            }
        }
        .navigationTitle("Search").navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Remove the search index?", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove index", role: .destructive) { Task { await m.removeSearch() } }
        }
    }
}
