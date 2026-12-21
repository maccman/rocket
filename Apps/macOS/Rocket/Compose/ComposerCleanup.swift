import RocketCore
import SwiftUI

/// Each visible composer owns one edit. It never shares the inbox's Undo Send history.
@MainActor @Observable final class ComposerCleanup {
    enum State: Equatable {
        case idle, cleaning, unchanged
        case undo(original: String, result: String)
        case failed(String)

        var title: String {
            switch self {
            case .idle: "Clean Up"
            case .cleaning: "Cancel Cleanup"
            case .undo: "Undo Cleanup"
            case .failed: "Try Again"
            case .unchanged: "No Changes"
            }
        }
    }

    private(set) var state = State.idle
    private(set) var job: Task<Void, Never>?
    var running: Bool { state == .cleaning }

    func reset() {
        job?.cancel()
        job = nil
        state = .idle
    }

    func textChanged(_ text: String) {
        guard state != .idle else { return }
        if case .undo(_, let result) = state, text == result { return }
        reset()
    }

    func perform(
        on text: Binding<String>, selection: Binding<TextSelection?>? = nil,
        clean: @escaping (String) async throws -> String
    ) {
        let original = text.wrappedValue
        func replace(_ newText: String) {
            selection?.wrappedValue = nil
            text.wrappedValue = newText
        }
        switch state {
        case .cleaning:
            reset()
        case .undo(let before, let result):
            reset()
            if original == result { replace(before) }
        case .idle, .failed, .unchanged:
            guard !original.trimmed.isEmpty else { return }
            state = .cleaning
            job = Task {
                defer { if !Task.isCancelled { job = nil } }
                do {
                    try Task.checkCancellation()
                    let result = try await clean(original)
                    guard !Task.isCancelled else { return }
                    guard text.wrappedValue == original else {
                        state = .idle
                        return
                    }
                    guard result != original else {
                        state = .unchanged
                        return
                    }
                    state = .undo(original: original, result: result)
                    replace(result)
                } catch {
                    guard !Task.isCancelled else { return }
                    state = text.wrappedValue == original ? .failed(error.localizedDescription) : .idle
                }
            }
        }
    }

    @ViewBuilder var issue: some View {
        if case .failed(let message) = state {
            Label(message, systemImage: "exclamationmark.circle")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct CleanupButton: View {
    let cleanup: ComposerCleanup
    let preferences: Preferences
    let text: Binding<String>
    var selection: Binding<TextSelection?>?
    @State private var hovering = false

    var body: some View {
        Button {
            cleanup.perform(on: text, selection: selection, clean: DraftCleanup(preferences: preferences).clean)
        } label: {
            Group {
                switch cleanup.state {
                case .idle: Image(systemName: "sparkles")
                case .cleaning:
                    if hovering {
                        Image(systemName: "xmark.circle")
                    } else {
                        ProgressView().controlSize(.mini)
                    }
                case .undo: Image(systemName: "arrow.uturn.backward")
                case .failed: Image(systemName: "arrow.clockwise")
                case .unchanged: Image(systemName: "checkmark")
                }
            }
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(hovering ? Color.primary : Color.secondary)
            .frame(width: 30, height: 26)
        }
        .buttonStyle(Hover())
        .help(cleanup.state.title)
        .accessibilityLabel(cleanup.state.title)
        .accessibilityHint(cleanup.state == .idle ? "Clean up this draft using Codex" : "")
        .disabled(text.wrappedValue.trimmed.isEmpty || cleanup.state == .unchanged)
        .onHover { hovering = $0 }
        .onChange(of: text.wrappedValue) { _, value in cleanup.textChanged(value) }
        .onChange(of: preferences.cleanupPrompt) {
            if cleanup.state == .unchanged { cleanup.reset() }
        }
        .onDisappear { cleanup.reset() }
    }
}
