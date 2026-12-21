import RocketCore
import SwiftUI

struct ReaderBar: View {
    let m: Model
    let conversation: Conversation
    var earlier = 0
    @Binding var showingEarlier: Bool
    @State private var job: SummaryQueue.Job?

    private struct Request: Equatable {
        let input: SummaryInput
        let automatic: Bool
    }

    private var request: Request? {
        guard m.summaries.available(), let input = SummaryInput(conversation) else { return nil }
        let automatic = m.automaticSummaries && input.automatic
        // Keep the existing manual control for long email threads, including when automatic summaries are off.
        guard automatic || (conversation.item.usesTimeline && conversation.posts.count >= ReaderHistory.threshold)
        else { return nil }
        return Request(input: input, automatic: automatic)
    }

    var body: some View {
        let request = request
        // Draw a prepared summary on the first layout, before onChange attaches the reader to its job.
        let state: SummaryQueue.Job.State? =
            if job?.input == request?.input { job?.state } else if let request, request.automatic {
                m.summaries.cached(request.input).map(SummaryQueue.Job.State.ready)
            } else { nil }
        if let tags = conversation.item.tags, !tags.isEmpty {
            HStack {
                Menu {
                    ForEach(tags, id: \.self) { tag in
                        Button("Remove “\(tag)”") {
                            let remaining = tags.filter { $0 != tag }
                            m.change(
                                conversation.item, \.tags, to: remaining.isEmpty ? nil : remaining,
                                notice: "Tag removed")
                        }
                    }
                } label: {
                    Label(tags.joined(separator: " · "), systemImage: "tag")
                        .lineLimit(1).truncationMode(.tail)
                }
                .fixedSize(horizontal: false, vertical: true)
                .menuStyle(.borderlessButton).font(.callout)
                Spacer()
            }.frame(maxWidth: 750).padding(.horizontal, 32).padding(.vertical, 4)
                .frame(maxWidth: .infinity).background(Color.paper)
        }
        if earlier > 0 || request != nil {
            VStack(alignment: .leading, spacing: 0) {
                if let request {
                    summary(request.input, state: state)
                }
                if earlier > 0 {
                    Button {
                        showingEarlier.toggle()
                    } label: {
                        let count = earlier == 1 ? "1 earlier message" : "\(earlier) earlier messages"
                        Label(
                            showingEarlier ? "Hide earlier messages" : count,
                            systemImage: showingEarlier ? "chevron.up" : "chevron.down")
                    }
                    .buttonStyle(.plain).font(.callout.weight(.medium)).foregroundStyle(.secondary)
                    .frame(minHeight: 30)
                }
            }
            .frame(maxWidth: 750, alignment: .leading).padding(.horizontal, 32).frame(maxWidth: .infinity)
            .background(Color.paper)
            .onChange(of: request, initial: true) { old, new in
                if old?.automatic == false, let job { m.summaries.cancel(job) }
                job = new.flatMap { $0.automatic ? m.summaries.request($0.input) : nil }
            }
            .onDisappear {
                if request?.automatic == false, let job { m.summaries.cancel(job) }
            }
        }
    }

    private var summaryScope: String? {
        guard conversation.item.source == .gmail else { return nil }
        return conversation.directWorkNoteIDs.isEmpty ? "External email" : "Includes direct email"
    }

    @ViewBuilder
    private func summary(_ input: SummaryInput, state: SummaryQueue.Job.State?) -> some View {
        if case .ready(let digest) = state {
            SummaryCard(digest: digest, scope: summaryScope)
                .padding(.vertical, 6)
        } else {
            HStack(spacing: 8) {
                if state == .waiting {
                    ProgressView().controlSize(.mini)
                    Text("Summarizing…")
                    Button("Cancel") {
                        if let job { m.summaries.cancel(job) }
                    }.accessibilityLabel("Cancel summary")
                } else {
                    let failed = state == .failed
                    if failed { Text("Couldn’t summarize these messages.").font(.caption) }
                    Button {
                        job = m.summaries.request(input, retry: true)
                    } label: {
                        Label(failed ? "Retry" : "Summarize", systemImage: "sparkles")
                    }
                }
            }.buttonStyle(.plain).font(.callout.weight(.medium)).foregroundStyle(.secondary)
                .frame(minHeight: 30)
        }
    }
}

private struct SummaryCard: View {
    let digest: ThreadDigest
    let scope: String?
    @State private var expanded = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.18)) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles").foregroundStyle(Color.letterBlue).frame(width: 16)
                    Text("AI Summary").font(.system(size: 14, weight: .semibold))
                    if let scope {
                        Text("·  \(scope)").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                .frame(minHeight: 38)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(scope.map { "AI Summary, " + $0 } ?? "AI Summary")
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityHint(expanded ? "Hide summary" : "Show summary")
            .help("Summarized on this Mac with Apple Intelligence. Check details against the originals.")

            if expanded {
                // The card sits above the scrolling timeline. Keep long results readable on narrow windows.
                ViewThatFits(in: .vertical) {
                    points.fixedSize(horizontal: false, vertical: true)
                    ScrollView { points }.scrollIndicatorsFlash(onAppear: true)
                }
                .frame(maxHeight: 164)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 14)
            }
        }
        .padding(.horizontal, 14)
        .background(Color.letterBlue.opacity(0.065), in: .rect(cornerRadius: 14))
        .contextMenu {
            Button("Copy Summary", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(digest.copyText, forType: .string)
            }
        }
    }

    private var points: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(digest.points, id: \.self) { point in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if digest.points.count > 1 {
                        Text("•").fontWeight(.semibold).foregroundStyle(.secondary).frame(width: 16)
                            .accessibilityHidden(true)
                    }
                    Text(verbatim: point).lineSpacing(3).textSelection(.enabled)
                }
            }
        }
        .font(.system(size: 14))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
