import RocketCore
import SwiftUI

struct SuggestionView: View {
    let snapshot: RequestSuggestions
    let use: ([Ask]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var task: Task<Void, Never>?
    @State private var suggestions: [Ask] = []
    @State private var status: String?
    @State private var finished = false

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(finished ? "Review suggested requests" : "Suggest requests with \(snapshot.agent.rawValue)?")
                .font(.title3.weight(.semibold))
            if !finished {
                Text(
                    "Your configured \(snapshot.agent.rawValue) CLI will receive the To field, resolved addresses, subject and draft text. It may share these with its model provider."
                )
                Text(
                    "Attachments, Cc and earlier messages stay out of the prompt. You’ll review each suggestion before adding it."
                ).foregroundStyle(Color.dim)
            } else if !suggestions.isEmpty {
                Text("Check each owner, request and date. Remove any you don’t want.").foregroundStyle(Color.dim)
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach($suggestions) { $ask in
                            let id = ask.id
                            AskField(ask: $ask, addresses: snapshot.recipients) {
                                suggestions.removeAll { $0.id == id }
                            }
                        }
                    }
                }.frame(height: min(216, CGFloat(suggestions.count) * 36))
            } else {
                Text("No requests to add. You can select a phrase in the draft and use Add request.").foregroundStyle(
                    Color.dim)
            }
            if let status { Text(status).foregroundStyle(Color.sun) }
            Divider()
            HStack {
                if task != nil {
                    ProgressView().controlSize(.small)
                    Text("Reading draft…").foregroundStyle(Color.dim)
                }
                Spacer()
                Button(task != nil ? "Stop" : "Cancel") {
                    task?.cancel()
                    dismiss()
                }.keyboardShortcut(.cancelAction)
                if !finished {
                    Button("Suggest requests") { suggest() }
                        .disabled(task != nil).buttonStyle(.borderedProminent)
                } else if !suggestions.isEmpty {
                    Button("Add to draft") {
                        use(suggestions)
                        dismiss()
                    }
                    .disabled(suggestions.contains { $0.title.trimmed.isEmpty }).buttonStyle(.borderedProminent)
                }
            }
        }.padding(22).frame(width: 650).background(Color.paper)
            .onDisappear { task?.cancel() }
    }

    private func suggest() {
        status = nil
        task = Task {
            defer { task = nil }
            do {
                let result = try await Agent.run(snapshot.agent, path: snapshot.path, prompt: snapshot.prompt())
                try Task.checkCancellation()
                suggestions = try snapshot.parse(result)
                finished = true
            } catch {
                if !Task.isCancelled { status = error.localizedDescription }
            }
        }
    }
}
