import RocketCore
import SwiftUI

struct RequestEditor: View {
    @State var ask: Ask
    let owners: [String]
    @Binding var record: RequestRecord
    @Environment(\.dismiss) private var dismiss

    private var existing: Bool { record.asks.contains { $0.id == ask.id } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What needs to be done?", text: $ask.title)
                    if owners.isEmpty {
                        Text("Add a person in To before assigning a request.").foregroundStyle(.secondary)
                    } else {
                        Picker("For", selection: $ask.owner) {
                            if !owners.contains(ask.owner) { Text("Choose recipient").tag(ask.owner) }
                            ForEach(owners, id: \.self) { Text(verbatim: $0).tag($0) }
                        }
                    }
                    Toggle(
                        "Due date",
                        isOn: Binding(
                            get: { ask.due != nil }, set: { ask.due = $0 ? Ask.day.string(from: .now) : nil }))
                    if let due = ask.due {
                        DatePicker(
                            "Due",
                            selection: Binding(
                                get: { Ask.day.date(from: due) ?? .now },
                                set: { ask.due = Ask.day.string(from: $0) }), displayedComponents: [.date])
                    }
                } footer: {
                    Text("Everyone on this email can see the request and its due date.")
                }
                if existing {
                    Button("Remove request", role: .destructive) {
                        record.asks.removeAll { $0.id == ask.id }
                        dismiss()
                    }
                }
            }
            .navigationTitle(existing ? "Edit request" : "New request")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) {
                        if let index = record.asks.firstIndex(where: { $0.id == ask.id }) {
                            record.asks[index] = ask
                        } else {
                            record.asks.append(ask)
                        }
                        dismiss()
                    }.disabled(!owners.contains(ask.owner) || ask.title.trimmed.isEmpty || ask.title.utf8.count > 480)
                }
            }
        }.presentationDetents([.medium, .large])
    }
}
