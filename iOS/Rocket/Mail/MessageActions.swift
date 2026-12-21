import RocketCore
import SwiftUI

struct MessageActions: View {
    let m: Model
    let item: Item
    @Binding var rule: Item?

    var body: some View {
        Button(item.unread ? "Mark as Read" : "Mark as Unread", systemImage: item.unread ? "envelope.open" : "envelope")
        {
            m.toggleRead(item)
        }
        if let choice = m.priorityAction(item) {
            Button(choice == .priority ? "Mark as Priority" : "Remove from Priority", systemImage: choice.symbol) {
                m.correctPriority(item, to: choice == .priority)
            }
        }
        if item.inInbox {
            Button(
                item.pinned == true ? "Unpin" : "Pin to Priority",
                systemImage: item.pinned == true ? "pin.slash" : "pin"
            ) {
                m.togglePin(item)
            }
        }
        if item.inInbox || m.route.page.isMailSection || item.bucket == .later {
            Button("Snooze", systemImage: "clock") { m.customSnooze = item }
        }
        if !item.sample, item.usesTimeline, m.db.mailbox(for: item.mailAccount) != nil {
            if Conversation(item: item, linked: [], team: m.db.team).forwardableEmail != nil {
                Button("Forward", systemImage: "arrowshape.turn.up.right") { m.forwardEmail(item) }
            }
            Button("New sorting rule", systemImage: "list.bullet") { rule = item }
        }
        Divider()
        if !item.inInbox {
            Button("Move to Inbox", systemImage: "tray") {
                m.move(item, to: item.bucket.isFiltered ? .inbox : .needs)
            }
        }
        if item.bucket != .closed {
            Button("Archive", systemImage: "archivebox") { m.move(item, to: .closed) }
        }
        if item.bucket != .promotions {
            Button("Move to Promotions", systemImage: "tag") { m.move(item, to: .promotions) }
        }
        if item.bucket != .hidden {
            Button("Hide", systemImage: "eye.slash") { m.move(item, to: .hidden) }
        }
    }
}

struct SnoozeSheet: View {
    let m: Model
    let item: Item
    @State private var custom = false
    @State private var date = Snooze.tomorrow() ?? Date().addingTimeInterval(3600)
    @State private var suggestions = Snooze.suggestions(after: .now)
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if custom {
                    DatePicker("Snooze until", selection: $date, in: Date.now...)
                        .datePickerStyle(.graphical)
                } else {
                    Section {
                        ForEach(suggestions, id: \.self) { time in
                            Button {
                                select(time)
                            } label: {
                                HStack(spacing: 14) {
                                    Image(systemName: icon(time)).frame(width: 24)
                                    Text(label(time)).foregroundStyle(Color.primary)
                                    Spacer()
                                    Text(time, style: .time).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    Button {
                        custom = true
                    } label: {
                        Label("Pick date and time", systemImage: "calendar.badge.clock")
                    }
                }
            }
            .environment(\.defaultMinListRowHeight, 49)
            .navigationTitle("Snooze until").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
                if custom {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Snooze", systemImage: "checkmark") { select(date) }.disabled(date <= .now)
                    }
                }
            }
        }
    }

    private func select(_ time: Date) {
        m.snooze(item, until: time)
        dismiss()
    }

    private func label(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return Calendar.current.component(.hour, from: date) < 17 ? "This afternoon" : "This evening"
        }
        if Calendar.current.isDateInTomorrow(date) { return "Tomorrow" }
        return date.formatted(.dateTime.weekday(.wide))
    }

    private func icon(_ date: Date) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case ..<12: "sunrise"
        case ..<17: "sun.max"
        default: "sunset"
        }
    }
}
