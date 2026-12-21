import RocketCore
import SwiftUI

/// The same job follows a conversation on both platforms. A phone opens the full
/// digest in a sheet so it never takes the latest reply off screen.
struct ConversationSummary: View {
    let m: Model
    let request: SummaryRequest
    @State private var job: SummaryQueue.Job?
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
        @Environment(\.verticalSizeClass) private var verticalSize
        @Environment(\.dynamicTypeSize) private var typeSize
        private var showPreview: Bool {
            m.showSummaryPreview && verticalSize != .compact && !typeSize.isAccessibilitySize
        }
        private let rowHeight: CGFloat = 44
    #else
        private let rowHeight: CGFloat = 36
    #endif

    // Attach to prepared results on the first layout, before onChange promotes the job.
    private var state: SummaryQueue.Job.State? {
        if job?.input == request.input { return job?.state }
        guard request.automatic else { return nil }
        return m.summaries.cached(request.input).map(SummaryQueue.Job.State.ready) ?? .waiting
    }

    var body: some View {
        VStack(spacing: 0) {
            switch state {
            case .ready(let digest):
                ready(digest)
                    .contextMenu { Button("Copy Summary", systemImage: "doc.on.doc") { digest.copy() } }
            case .waiting:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Summarizing…").foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") {
                        if let job { m.summaries.cancel(job) }
                        expanded = false
                    }.frame(minHeight: rowHeight).accessibilityLabel("Cancel summary")
                }
            case .failed:
                HStack {
                    Text("Couldn’t summarize.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Retry") { start() }.frame(minHeight: rowHeight).accessibilityLabel("Retry summary")
                }
            default:
                startButton
            }
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .background(Color.letterBlue.opacity(0.055), in: .rect(cornerRadius: 15))
        .overlay {
            RoundedRectangle(cornerRadius: 15).strokeBorder(Color.letterBlue.opacity(0.13)).allowsHitTesting(false)
        }
        .onChange(of: request, initial: true) { previous, current in
            if !previous.automatic, let job { m.summaries.cancel(job) }
            #if os(iOS)
                expanded = false
            #else
                expanded = current.automatic && m.showSummaryPreview
            #endif
            job = current.automatic ? m.summaries.request(current.input) : nil
        }
        .onDisappear {
            if !request.automatic, let job { m.summaries.cancel(job) }
        }
    }

    private func start() {
        expanded = true
        job = m.summaries.request(request.input, retry: true)
    }

    private var startButton: some View {
        Button(action: start) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                Text("Summarize").fontWeight(.medium)
                Spacer()
                ViewThatFits {
                    Text("On device").font(.caption).foregroundStyle(Color.secondary).fixedSize()
                    EmptyView()
                }
            }
            .frame(minHeight: rowHeight)
            .contentShape(.rect)
        }.buttonStyle(.plain).foregroundStyle(Color.letterBlue).accessibilityLabel("Summarize")
    }

    @ViewBuilder
    private func ready(_ digest: ThreadDigest) -> some View {
        #if os(iOS)
            Button {
                expanded = true
            } label: {
                VStack(alignment: .leading, spacing: 0) {
                    header(chevron: "chevron.right")
                    if showPreview, let first = digest.points.first {
                        Text(verbatim: first)
                            .font(.subheadline).lineSpacing(2).lineLimit(2)
                            .multilineTextAlignment(.leading).padding(.bottom, 12)
                    }
                }.contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityHint("Read the full summary")
            .accessibilityIdentifier("AI Summary")
            .sheet(isPresented: $expanded) {
                SummarySheet(digest: digest, scope: request.scope)
                    .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
                    .presentationDragIndicator(.visible)
                    .presentationBackground(Color.paper)
            }
        #else
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Button {
                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.18)) { expanded.toggle() }
                    } label: {
                        header(chevron: expanded ? "chevron.up" : "chevron.down")
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                    .help("Summarized on this Mac with Apple Intelligence. Check details against the originals.")
                    CopySummary(digest: digest)
                }
                if expanded {
                    ViewThatFits(in: .vertical) {
                        SummaryPoints(digest: digest).fixedSize(horizontal: false, vertical: true)
                        ScrollView { SummaryPoints(digest: digest) }.scrollIndicatorsFlash(onAppear: true)
                    }
                    .frame(maxHeight: 164)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 14)
                }
            }
        #endif
    }

    private func header(chevron: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles").foregroundStyle(Color.letterBlue).accessibilityHidden(true)
            Text("AI Summary").font(.callout.weight(.semibold)).layoutPriority(1)
            if let scope = request.scope {
                ViewThatFits(in: .horizontal) {
                    Text(scope).font(.caption).foregroundStyle(.secondary).fixedSize()
                    Color.clear.frame(width: 0, height: 0).accessibilityLabel(scope)
                }
            }
            Spacer(minLength: 2)
            Image(systemName: chevron).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        }
        .frame(minHeight: rowHeight).contentShape(.rect)
    }
}

private struct SummaryPoints: View {
    let digest: ThreadDigest

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let first = digest.points.first {
                Text(verbatim: first).fontWeight(.medium)
            }
            ForEach(digest.points.dropFirst(), id: \.self) { point in
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Image(systemName: "circle.fill").font(.system(size: 5)).baselineOffset(3)
                        .foregroundStyle(Color.letterBlue).accessibilityHidden(true)
                    Text(verbatim: point)
                }
            }
        }
        .lineSpacing(3).textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        #if os(macOS)
            .font(.system(size: 14))
        #endif
    }
}

extension ThreadDigest {
    fileprivate func copy() {
        #if os(iOS)
            UIPasteboard.general.string = copyText
        #else
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(copyText, forType: .string)
        #endif
    }
}

private struct CopySummary: View {
    let digest: ThreadDigest
    @State private var copied = false

    var body: some View {
        Button(copied ? "Copied" : "Copy Summary", systemImage: copied ? "checkmark" : "doc.on.doc") {
            digest.copy()
            copied = true
        }
        .labelStyle(.iconOnly)
        .help(copied ? "Copied" : "Copy Summary")
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
        #if os(macOS)
            .buttonStyle(.plain).foregroundStyle(.secondary)
        #endif
    }
}

#if os(iOS)
    private struct SummarySheet: View {
        let digest: ThreadDigest
        let scope: String?
        @Environment(\.dismiss) private var dismiss

        var body: some View {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let scope {
                            Label(scope, systemImage: "envelope")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        SummaryPoints(digest: digest)
                        Divider()
                        Label(
                            "Summarized on this device with Apple Intelligence. Check important details in the original messages.",
                            systemImage: "sparkles"
                        )
                        .font(.footnote).foregroundStyle(.secondary)
                    }.padding(20)
                }
                .navigationTitle("AI Summary").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close summary", systemImage: "xmark") { dismiss() }
                    }
                    ToolbarItem(placement: .primaryAction) { CopySummary(digest: digest) }
                }
            }
        }
    }
#endif
