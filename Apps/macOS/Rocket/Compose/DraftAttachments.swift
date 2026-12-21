import AppKit
import QuickLook
import RocketCore
import SwiftUI
import UniformTypeIdentifiers

struct AttachButton: View {
    let attach: () -> Void

    var body: some View {
        Button(action: attach) {
            Image(systemName: "paperclip").font(.system(size: 16, weight: .medium))
                .frame(width: 30, height: 30).contentShape(.rect)
        }
        .buttonStyle(Hover()).foregroundStyle(.secondary)
        .accessibilityLabel("Attach Files")
        .help("Attach Files…  ⇧⌘A")
        .keyboardShortcut(Shortcut.attach.binding)
    }
}

struct DraftAttachments: View {
    let store: AttachmentStore
    let account: String
    let files: [MailFile]
    let loading: AttachmentImport
    let remove: (UUID) -> Void

    var body: some View {
        if !files.isEmpty || loading.blocksSend {
            VStack(alignment: .leading, spacing: 6) {
                if !files.isEmpty {
                    HStack(spacing: 8) {
                        ScrollViewReader { scroll in
                            ScrollView(.horizontal) {
                                LazyHStack(spacing: 6) {
                                    ForEach(files) { file in
                                        DraftFile(
                                            file: MailAttachment(account: account, message: "draft", part: file.part),
                                            store: store, remove: { remove(file.id) }
                                        ).id(file.id)
                                    }
                                }
                            }
                            .scrollIndicators(.hidden)
                            .onChange(of: files.last?.id) { _, id in
                                if let id { scroll.scrollTo(id, anchor: .trailing) }
                            }
                        }
                        if files.count > 1 {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("\(files.count) files").fontWeight(.medium)
                                Text(
                                    ByteCountFormatter.string(
                                        fromByteCount: Int64(files.reduce(0) { $0 + $1.data.count }), countStyle: .file)
                                )
                                .foregroundStyle(.secondary)
                            }.font(.caption).fixedSize()
                        }
                    }.frame(height: 48)
                }
                if loading.busy {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Adding attachments…")
                        Button("Cancel") { loading.cancel() }.buttonStyle(.link)
                    }.font(.callout)
                } else if let issue = loading.issue {
                    HStack {
                        Text(verbatim: issue).font(.callout).foregroundStyle(Color.discussionInk)
                            .lineLimit(3).help(issue)
                        Button("Dismiss") { loading.cancel() }.buttonStyle(.link)
                    }
                }
            }
        }
    }
}

private struct DraftFile: View {
    let file: MailAttachment
    let store: AttachmentStore
    let remove: () -> Void
    @State private var preview: URL?
    @State private var error: String?
    @State private var thumbnail: NSImage?

    var body: some View {
        HStack(spacing: 4) {
            Button(action: open) {
                HStack(spacing: 7) {
                    Image(nsImage: thumbnail ?? NSWorkspace.shared.icon(for: file.type))
                        .resizable().scaledToFit().frame(width: 32, height: 32)
                        .clipShape(.rect(cornerRadius: 4))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: file.part.name).font(.callout.weight(.medium))
                            .lineLimit(1).truncationMode(.middle).frame(maxWidth: 146, alignment: .leading)
                        Text(file.size).font(.caption).foregroundStyle(.secondary)
                    }
                }.contentShape(.rect)
            }
            .buttonStyle(.plain).focusable().onKeyPress(.space) {
                open()
                return .handled
            }
            .onDeleteCommand(perform: remove)
            .draggable(AttachmentExport(file: file, store: store, generation: store.generation(for: file.account)))
            .help("Quick Look · \(file.part.name) · \(file.size)")
            .accessibilityLabel("Preview \(file.part.name), \(file.size)")
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill").frame(width: 24, height: 28)
                    .foregroundStyle(.secondary).contentShape(.rect)
            }.buttonStyle(.plain).help("Remove \(file.part.name)").accessibilityLabel("Remove \(file.part.name)")
        }
        .padding(.leading, 7).padding(.trailing, 3).frame(height: 46)
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.08)).allowsHitTesting(false) }
        .contextMenu {
            Button("Quick Look", systemImage: "eye", action: open)
            Button("Remove Attachment", systemImage: "xmark", action: remove)
        }
        .quickLookPreview($preview)
        .alert(
            "Couldn’t preview attachment", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
        ) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
        .task(id: file.id) {
            guard file.photo, let data = file.part.bytes, let image = await Self.thumbnail(data), !Task.isCancelled
            else { return }
            thumbnail = NSImage(cgImage: image, size: .zero)
        }
    }

    @concurrent private static func thumbnail(_ data: Data) async -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(
            source, 0,
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 80,
            ] as CFDictionary)
    }

    private func open() {
        Task {
            do { preview = try await store.url(for: file) } catch is CancellationError {} catch {
                self.error = error.localizedDescription
            }
        }
    }
}

struct AttachmentDrop: ViewModifier, DropDelegate {
    let title: String
    let accept: ([AttachmentSource]) -> Void
    @State private var targeted = false

    func dropEntered(info: DropInfo) { targeted = true }
    func dropExited(info: DropInfo) { targeted = false }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .copy) }

    func performDrop(info: DropInfo) -> Bool {
        targeted = false
        // Asking SwiftUI for file URLs synchronously resolves promises on the main thread,
        // which can deadlock when dragging an attachment from our own reader.
        let board = NSPasteboard(name: .drag)
        if let promises = board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver],
            !promises.isEmpty
        {
            accept([.promises(promises)])
            return true
        }
        let providers = info.itemProviders(for: [.fileURL, .image])
        guard !providers.isEmpty else { return false }
        accept(providers.map(AttachmentSource.drop))
        return true
    }

    func body(content: Content) -> some View {
        content
            .onDrop(
                of: [.fileURL, .image] + NSFilePromiseReceiver.readableDraggedTypes.compactMap { UTType($0) },
                delegate: self
            )
            .overlay {
                if targeted {
                    RoundedRectangle(cornerRadius: 16)
                        .fill(.tint.opacity(0.09))
                        .strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [7, 4]))
                        .overlay {
                            Label(title, systemImage: "paperclip")
                                .lineLimit(1).truncationMode(.middle).font(.headline)
                                .padding(.horizontal, 18).padding(.vertical, 10)
                                .background(.regularMaterial, in: .capsule).padding(.horizontal, 16)
                        }
                        .padding(6).allowsHitTesting(false)
                }
            }
    }
}

extension NSEvent {
    @MainActor func pasteAttachments(_ accept: ([AttachmentSource]) -> Void) -> Bool {
        guard shortcutModifiers == .command, charactersIgnoringModifiers?.lowercased() == "v", !isARepeat else {
            return false
        }
        let files = AttachmentSource.paste(from: .general)
        guard !files.isEmpty else { return false }
        accept(files)
        return true
    }
}

/// NSTextView normally consumes file drops before SwiftUI sees them and inserts
/// absolute paths. Keep text drags native and route files to the surrounding composer.
struct ComposerTextDrops: NSViewRepresentable {
    final class Marker: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private let fields = NSHashTable<NSView>.weakObjects()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            // SwiftUI installs and sometimes resets AppKit's drag types after layout.
            NotificationCenter.default.addObserver(
                self, selector: #selector(routeFileDrops), name: NSWindow.didUpdateNotification, object: window)
        }

        override func layout() {
            super.layout()
            guard let content = window?.contentView else { return }
            let bounds = convert(self.bounds, to: content)
            fields.removeAllObjects()
            func collect(_ view: NSView) {
                guard !view.isHidden, view.convert(view.bounds, to: content).intersects(bounds) else { return }
                if (view as? NSTextView)?.isEditable == true || (view as? NSTextField)?.isEditable == true {
                    fields.add(view)
                }
                for child in view.subviews { collect(child) }
            }
            collect(content)
            routeFileDrops()
        }

        @objc private func routeFileDrops() {
            let allowed: Set<NSPasteboard.PasteboardType> = [.string, .rtf, .html]
            if let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor,
                convert(editor.bounds, from: editor).intersects(bounds)
            {
                fields.add(editor)
            }
            for field in fields.allObjects where !Set(field.registeredDraggedTypes).isSubset(of: allowed) {
                field.unregisterDraggedTypes()
                field.registerForDraggedTypes(Array(allowed))
            }
        }
    }

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) { view.needsLayout = true }
}
