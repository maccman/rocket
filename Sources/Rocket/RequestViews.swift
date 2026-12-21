import RocketCore
import SwiftUI

struct AskField: View {
    @Binding var ask: Ask
    let addresses: [String]
    let remove: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            Menu {
                if addresses.isEmpty { Text("Add a To recipient first") }
                ForEach(addresses, id: \.self) { value in
                    Button(value) { ask.owner = value }
                }
            } label: {
                Text(ask.owner.isEmpty ? "Assign to" : ask.owner)
                    .lineLimit(1).truncationMode(.middle)
            }.frame(width: 162).help(ask.owner)
            TextField("What do you need?", text: $ask.title).textFieldStyle(.roundedBorder)
            if ask.due != nil {
                DatePicker(
                    "Due",
                    selection: Binding(
                        get: { Ask.day.date(from: ask.due ?? "") ?? Date() },
                        set: { ask.due = Ask.day.string(from: $0) }), displayedComponents: .date
                )
                .labelsHidden().fixedSize()
                Button {
                    ask.due = nil
                } label: {
                    Image(systemName: "calendar.badge.minus")
                }.help("Clear due date")
            } else {
                Button {
                    ask.due = Ask.day.string(from: .now)
                } label: {
                    Label("Due", systemImage: "calendar.badge.plus")
                }
            }
            Button(action: remove) { Image(systemName: "xmark.circle") }.buttonStyle(.plain).help("Remove request")
        }.frame(height: 30)
    }
}

struct ThreadRequests: View {
    let m: Model
    let item: Item
    let requests: [TrackedRequest]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Requests").font(.headline)
            ForEach(requests) { request in
                Divider()
                HStack(alignment: .top, spacing: 10) {
                    Image(
                        systemName: request.open
                            ? request.status == .review ? "circle.inset.filled" : "circle" : "checkmark.circle"
                    )
                    .foregroundStyle(request.status == .review ? Color.sun : Color.dim)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(request.ask.title).fontWeight(.medium).textSelection(.enabled)
                        Text(request.ask.owner + (request.ask.due.map { "  ·  Due " + $0 } ?? ""))
                            .font(.callout).foregroundStyle(Color.dim)
                        if let outcome = request.outcome {
                            Text(outcome).textSelection(.enabled)
                        } else if request.open, let response = request.response {
                            Text(response.readableText).lineLimit(2).foregroundStyle(Color.dim)
                        }
                        if request.outgoing && request.open {
                            ForEach(request.candidates) { post in
                                Button("Link reply · " + String(post.readableText.prefix(42))) {
                                    var links = item.linkedResponses ?? [:]
                                    links[post.id] = request.id
                                    m.change(
                                        item, \.linkedResponses, to: links, notice: "Linked this reply on your Mac")
                                }.help("Confirm that this reply answers the selected request")
                            }
                        }
                    }
                    Spacer(minLength: 4)
                    VStack(alignment: .trailing, spacing: 7) {
                        Text(request.status.rawValue).font(.callout).foregroundStyle(
                            request.status == .review ? Color.sun : Color.dim)
                        if request.open && item.sample && request.outgoing {
                            SampleResolution(m: m, itemID: item.id, request: request)
                        } else if request.open && !item.sample {
                            if request.outgoing {
                                HStack {
                                    Button("Resolve…") { m.act(.resolve, on: request, in: item) }
                                    Button("Cancel request…") { m.act(.cancel, on: request, in: item) }
                                }
                            } else if request.ask.owner == item.mailAccount {
                                Button("Answer…") { m.act(.answer, on: request, in: item) }
                            }
                        }
                    }
                }
            }
        }.padding(16).background(Color.shell, in: .rect(cornerRadius: 12))
    }
}

struct SampleResolution: View {
    let m: Model
    let itemID: String
    let request: TrackedRequest
    @State private var editing = false
    @State private var text = ""

    var body: some View {
        Button("Resolve…") { editing = true }
            .popover(isPresented: $editing) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Record a decision").font(.headline)
                    Text(request.ask.title)
                    TextField("What did you decide?", text: $text, axis: .vertical).lineLimit(2...5)
                    Text("Sample only. This stays on your Mac.").font(.callout).foregroundStyle(Color.dim)
                    HStack {
                        Spacer()
                        Button("Cancel") { editing = false }
                        Button("Resolve") {
                            m.edit(itemID) { item in
                                do { try item.resolveSample(request, text: text) } catch {
                                    m.error = error.localizedDescription
                                }
                            }
                            editing = false
                        }.buttonStyle(.borderedProminent).disabled(text.trimmed.isEmpty)
                    }
                }.padding(18).frame(width: 350)
            }
    }
}
