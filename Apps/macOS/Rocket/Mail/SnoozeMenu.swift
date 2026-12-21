import RocketCore
import SwiftUI

struct SnoozeMenu: View {
    let m: Model
    let item: Item

    var body: some View {
        Menu {
            if item.bucket == .later {
                if let wake = item.wake { Text("Snoozed until \(wake.formatted())") }
                Button("Unsnooze") { m.move(item, to: .needs) }
                Divider()
            }
            Button("In 30 minutes") { m.snooze(item, until: .now.addingTimeInterval(1800)) }
            Button("In an hour") { m.snooze(item, until: .now.addingTimeInterval(3600)) }
            Button("In 3 hours") { m.snooze(item, until: .now.addingTimeInterval(10800)) }
            Divider()
            ForEach(Snooze.suggestions(after: m.clock), id: \.self) { date in
                Button(title(for: date)) { m.snooze(item, until: date) }
            }
            Button("In a week") {
                m.snooze(item, until: Calendar.current.date(byAdding: .day, value: 7, to: .now))
            }
            Divider()
            Button("Pick Date & Time…", systemImage: "calendar") { m.customSnooze = item }
        } label: {
            Label("Snooze", systemImage: "clock")
        }
        .menuIndicator(.hidden)
        .accessibilityLabel("Snooze")
        .help("Snooze · L for tomorrow, ⇧L to pick a date and time")
    }

    private func title(for date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(date) { return "Today at " + time }
        if Calendar.current.isDateInTomorrow(date) { return "Tomorrow at " + time }
        return date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()) + " at " + time
    }
}

struct SnoozeSheet: View {
    let m: Model
    let item: Item
    @State private var date: Date
    @Environment(\.dismiss) private var dismiss

    init(m: Model, item: Item) {
        self.m = m
        self.item = item
        let initial = item.wake ?? Snooze.tomorrow() ?? Date.now.addingTimeInterval(3600)
        _date = State(initialValue: Calendar.current.dateInterval(of: .minute, for: initial)?.start ?? initial)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Snooze until").font(.title2.weight(.medium))
                Text(verbatim: item.title).foregroundStyle(.secondary).lineLimit(1).help(item.title)
            }
            DatePicker(
                "Date", selection: $date, in: Calendar.current.startOfDay(for: .now)..., displayedComponents: .date
            )
            .labelsHidden().datePickerStyle(.graphical).frame(maxWidth: .infinity)
            HStack {
                Text(date, format: .dateTime.weekday(.wide).month(.abbreviated).day())
                    .lineLimit(1).minimumScaleFactor(0.85)
                Spacer()
                DatePicker("Time", selection: $date, displayedComponents: .hourAndMinute)
                    .labelsHidden().datePickerStyle(.stepperField)
            }
            TimelineView(.everyMinute) { context in
                let valid = date > context.date
                HStack {
                    if !valid { Text("Pick a future time.").font(.callout).foregroundStyle(.secondary) }
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Snooze") {
                        dismiss()
                        m.snooze(item, until: date)
                    }.keyboardShortcut(.defaultAction).disabled(!valid)
                }
            }
        }.padding(24).frame(width: 340)
    }
}
