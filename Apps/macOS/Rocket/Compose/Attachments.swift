import AppKit
import QuickLook
@preconcurrency import QuickLookThumbnailing
import RocketCore
import SwiftUI

struct MailAttachments: View {
    let m: Model
    let account: String
    let mail: Envelope
    let post: String
    var details = false
    var repeatedParts: Set<String> = []
    @State private var saving: Task<Void, Never>?

    var body: some View {
        let connection = m.db.mailbox(for: account)?.id
        let files = mail.attachments.filter { details || ($0.decoration != true && !repeatedParts.contains($0.id)) }
            .map { MailAttachment(account: account, message: post, part: $0, connection: connection) }
        let images = files.filter(\.photo)
        VStack(alignment: .leading, spacing: 7) {
            if details {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 3) {
                    field("From", [mail.from])
                    field("To", mail.to)
                    field("Cc", mail.cc)
                    if mail.replyTo != [mail.from] { field("Reply-To", mail.replyTo) }
                }.font(.callout).textSelection(.enabled).padding(.bottom, 4)
            }
            if files.count > 1 {
                HStack {
                    Label("\(files.count) attachments", systemImage: "paperclip").foregroundStyle(.secondary)
                    if let saving {
                        ProgressView().controlSize(.small)
                        Button("Cancel") { saving.cancel() }
                    } else {
                        Button("Save All…") { saveAll(files) }
                    }
                }.font(.callout).buttonStyle(.link)
            }
            if images.count > 1 {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 122, maximum: 196), spacing: 5)], spacing: 5) {
                    ForEach(images) { file in
                        AttachmentTile(m: m, file: file, grid: true)
                    }
                }.frame(maxWidth: 520)
            } else if let photo = images.first {
                AttachmentTile(m: m, file: photo)
            }
            ForEach(files.filter { !$0.photo }) { file in
                AttachmentTile(m: m, file: file)
            }
        }
    }

    private func saveAll(_ files: [MailAttachment]) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Save All"
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        saving = Task {
            defer { saving = nil }
            do {
                guard files.allSatisfy({ $0.available(in: m) }) else { throw Problem("Account disconnected.") }
                try await m.attachments.saveAll(files, to: directory)
                m.notify("Saved \(files.count) attachments to \(directory.lastPathComponent)")
            } catch is CancellationError {} catch { m.error = error.localizedDescription }
        }
    }

    @ViewBuilder
    private func field(_ title: String, _ addresses: [String]) -> some View {
        if !addresses.isEmpty {
            GridRow(alignment: .firstTextBaseline) {
                Text(title).foregroundStyle(.secondary).fixedSize()
                Text(verbatim: addresses.joined(separator: ", "))
            }
        }
    }
}

extension MailAttachment {
    @MainActor fileprivate func available(in model: Model) -> Bool {
        if let connection { return model.db.mailbox(for: account)?.id == connection }
        return part.bytes != nil && model.item?.sample == true
    }
}

/// Finder requests a file only when the drop is accepted.
struct AttachmentExport: Transferable {
    let file: MailAttachment
    let store: AttachmentStore
    let generation: UUID
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .data) { item in
            let url = try await item.store.url(for: item.file, generation: item.generation)
            return SentTransferredFile(url)
        }.suggestedFileName { $0.file.name }
    }
}

private struct AttachmentTile: View {
    let m: Model
    let file: MailAttachment
    var grid = false
    @State private var thumbnail: NSImage?
    @State private var preview: URL?
    @State private var visible = false
    @State private var hovering = false
    @State private var busy = false
    @State private var loading = false
    @State private var failed = false
    @FocusState private var focused: Bool

    var body: some View {
        Button {
            open()
        } label: {
            Group {
                if file.photo { photo } else { document }
            }
            .background(.quaternary.opacity(0.6))
            .clipShape(.rect(cornerRadius: 11))
            .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(.primary.opacity(0.09)) }
            .contentShape(.rect(cornerRadius: 11))
        }
        .buttonStyle(.plain)
        .focusable().focused($focused)
        .onKeyPress(.space) {
            open()
            return .handled
        }
        .accessibilityLabel("Preview \(file.name), \(file.size)")
        .accessibilityAction(named: "Save As") { save() }
        .help(failed ? "Preview unavailable. Click to retry." : "\(file.name) · \(file.size)")
        .draggable(
            AttachmentExport(file: file, store: m.attachments, generation: m.attachments.generation(for: file.account))
        )
        .overlay(alignment: file.photo ? .topTrailing : .trailing) {
            if busy || loading {
                ProgressView().controlSize(.small).padding(5).background(.regularMaterial, in: Circle()).padding(8)
                    .allowsHitTesting(false)
            } else if hovering || focused {
                Button {
                    save()
                } label: {
                    Image(systemName: "arrow.down.to.line").frame(width: 26, height: 26)
                        .background(.regularMaterial, in: Circle())
                }.buttonStyle(.plain).help("Save As…").accessibilityLabel("Save \(file.name)").padding(7)
            }
        }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Quick Look", systemImage: "eye") { open() }
            Button("Save As…", systemImage: "arrow.down.to.line") { save() }
            Button("Attach to New Message…", systemImage: "paperclip") {
                guard file.available(in: m) else { return }
                m.compose()
                m.attachToMessage([.received(file)])
            }
        }
        .quickLookPreview($preview)
        .onScrollVisibilityChange(threshold: 0.05) { visible = $0 }
        .task(id: visible) {
            guard visible, file.automatic, thumbnail == nil, !failed else { return }
            do {
                try await Task.sleep(for: .milliseconds(150))
                guard file.available(in: m) else { return }
                loading = true
                defer { loading = false }
                let url = try await m.attachments.url(for: file, automatic: true)
                try Task.checkCancellation()
                let size = file.photo ? CGSize(width: grid ? 280 : 520, height: 340) : CGSize(width: 92, height: 112)
                let request = QLThumbnailGenerator.Request(
                    fileAt: url, size: size, scale: 2, representationTypes: .thumbnail)
                let result = try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
                try Task.checkCancellation()
                thumbnail = result.nsImage
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    @ViewBuilder private var photo: some View {
        if grid {
            Color.clear.aspectRatio(1, contentMode: .fit).overlay {
                if let thumbnail {
                    Image(nsImage: thumbnail).resizable().scaledToFill()
                } else {
                    placeholder
                }
            }.clipped()
        } else if let thumbnail {
            Image(nsImage: thumbnail).resizable().scaledToFit().frame(maxWidth: 460, maxHeight: 310)
        } else {
            placeholder.frame(maxWidth: 360, minHeight: 132)
        }
    }

    private var placeholder: some View {
        VStack(spacing: 6) {
            Image(systemName: failed ? "arrow.clockwise" : "photo").font(.title2)
            Text(file.name).lineLimit(1).truncationMode(.middle).font(.caption)
            Text(file.size).font(.caption2)
        }.foregroundStyle(.secondary).padding(8)
    }

    private var document: some View {
        HStack(spacing: 11) {
            if let thumbnail {
                Image(nsImage: thumbnail).resizable().scaledToFit()
                    .frame(width: 46, height: 58).shadow(color: .black.opacity(0.13), radius: 2, y: 1)
            } else {
                Image(nsImage: NSWorkspace.shared.icon(for: file.type))
                    .resizable().scaledToFit().frame(width: 40, height: 40)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(file.name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text(file.size).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 26)
        }.padding(10).frame(maxWidth: 330, alignment: .leading)
    }

    private func open() {
        perform {
            let url = try await m.attachments.url(for: file)
            if file.available(in: m) { preview = url }
        }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = file.name
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform { try await m.attachments.save(file, to: url) }
    }

    private func perform(_ work: @escaping @MainActor () async throws -> Void) {
        guard !busy, file.available(in: m) else { return }
        busy = true
        Task {
            defer { busy = false }
            do { try await work() } catch is CancellationError {} catch { m.error = error.localizedDescription }
        }
    }
}
