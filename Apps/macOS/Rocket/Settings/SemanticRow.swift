import SwiftUI

private struct SearchMark: View {
    var body: some View {
        ZStack {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable().frame(width: 99, height: 99)
                .offset(x: -5, y: -3)
            ZStack {
                Capsule().fill(.linearGradient(colors: [.blue, .indigo], startPoint: .leading, endPoint: .trailing))
                    .frame(width: 10, height: 29)
                    .overlay(Capsule().strokeBorder(.white.opacity(0.45), lineWidth: 1))
                    .offset(y: 33).rotationEffect(.degrees(-45))
                Circle().fill(.white.opacity(0.08))
                    .overlay(
                        Circle().strokeBorder(
                            .linearGradient(
                                colors: [.white, Color(white: 0.83), .white], startPoint: .topLeading,
                                endPoint: .bottomTrailing), lineWidth: 4)
                    )
                    .overlay(Circle().strokeBorder(.black.opacity(0.13), lineWidth: 0.75))
                    .overlay(Circle().inset(by: 4).strokeBorder(.black.opacity(0.15), lineWidth: 1))
                    .frame(width: 46, height: 46)
            }.shadow(color: .black.opacity(0.26), radius: 2.2, y: 2).offset(x: 18, y: 11)
        }.frame(width: 112, height: 100).accessibilityHidden(true)
    }
}
struct SemanticRow: View {
    let model: Model

    private var progress: Double? {
        if let download = model.searchDownload { return download }
        if let index = model.indexing { return Double(index.done) / Double(index.total) }
        return nil
    }

    private var caption: String {
        if model.removingSearch { return "Removing MiniLM and its index…" }
        if let error = model.searchRemovalFailure ?? model.searchFailure { return error }
        if let value = model.searchDownload {
            if value == 1 { return "Verifying MiniLM…" }
            let amount = Double(model.searchFile.size) * value / 1_000_000
            return "Downloading MiniLM · \(amount.formatted(.number.precision(.fractionLength(1)))) of 25 MB"
        }
        if let index = model.indexing {
            return "Indexing · \(index.done.formatted()) of \(index.total.formatted()) messages"
        }
        if model.semantic != nil {
            return model.searchReady ? "Related messages appear after keyword matches." : "Preparing MiniLM…"
        }
        if model.searchInstalled { return "Off. MiniLM is still installed on this Mac." }
        return "Find messages by meaning on this Mac. 25 MB download."
    }
    @State private var info = false
    @State private var removing = false

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("Semantic search")
                    Button("About semantic search", systemImage: "info.circle") { info = true }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                        .help("How semantic search works").popover(isPresented: $info) { details }
                    if let progress {
                        Spacer()
                        Text(progress.formatted(.percent.precision(.fractionLength(0)))).font(.callout).foregroundStyle(
                            .secondary
                        ).monospacedDigit()
                    }
                }
                if let progress {
                    ProgressView(value: progress).progressViewStyle(.linear)
                        .accessibilityLabel(model.searchDownload != nil ? "Downloading MiniLM" : "Indexing messages")
                }
                Text(caption).monospacedDigit().font(.callout).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if model.searchRemovalFailure != nil {
                Button("Retry Removal…") { removing = true }
            } else if model.searchDownload != nil {
                Button("Cancel") { model.searchTransfer?.cancel() }
            } else if model.indexing != nil {
                Text("Keyword search is available").font(.callout).foregroundStyle(.secondary)
            } else if model.searchInstalled && model.searchFailure == nil {
                Toggle(
                    "Semantic search",
                    isOn: Binding(
                        get: { model.semantic != nil },
                        set: { model.setSemanticSearch($0) })
                ).labelsHidden().disabled(model.removingSearch)
            } else {
                Button {
                    model.downloadSearch()
                } label: {
                    Label(
                        model.searchFailure != nil ? "Try Again" : "Download & Enable",
                        systemImage: "icloud.and.arrow.down"
                    )
                    .labelStyle(.titleAndIcon)
                }.buttonStyle(.bordered)
            }
        }.frame(minHeight: 59).disabled(!model.writable || model.removingSearch)
            .alert("Remove the search model?", isPresented: $removing) {
                Button("Cancel", role: .cancel) {}
                Button("Remove Model", role: .destructive) { Task { await model.removeSearch() } }
            } message: {
                Text(
                    "This removes MiniLM and its index from this Mac. Your messages and keyword search are unaffected.")
            }
    }

    var details: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                SearchMark().scaleEffect(0.58).frame(width: 68, height: 60)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Semantic search").font(.title3.bold())
                    Text("MiniLM · English · 25 MB").foregroundStyle(.secondary)
                }
            }
            Text("Find messages by meaning, even when the words don’t match. Keyword matches always appear first.")
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 10) {
                Label("shipping status", systemImage: "magnifyingglass").foregroundStyle(.secondary)
                Divider()
                HStack(spacing: 10) {
                    Image(systemName: "shippingbox.fill").foregroundStyle(.orange).font(.title2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Parcel Post").fontWeight(.semibold)
                        Text("Your paper samples are out for delivery").lineLimit(2)
                    }
                    Spacer()
                    Text("Related").font(.callout).foregroundStyle(.secondary)
                }
            }.padding(12).background(.quaternary, in: .rect(cornerRadius: 12))
            Label("MiniLM downloads from Hugging Face. Search and indexing run on this Mac.", systemImage: "lock.fill")
                .font(.callout).foregroundStyle(.secondary)
            if model.searchInstalled && model.searchDownload == nil {
                Text("Turning semantic search off keeps the model and index.").font(.callout).foregroundStyle(
                    .secondary)
            }
            HStack {
                if model.searchDownload == nil && model.canRemoveSearch {
                    if model.indexing != nil {
                        Button("Turn Off") {
                            model.setSemanticSearch(false)
                            info = false
                        }
                    }
                    Button("Remove Model…", role: .destructive) {
                        info = false
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(220))
                            removing = true
                        }
                    }
                }
                Spacer()
                Button("Done") { info = false }.keyboardShortcut(.defaultAction)
            }
        }.frame(width: 365).padding(18)
    }
}
