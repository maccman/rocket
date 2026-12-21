import PhotosUI
import RocketCore
import SwiftUI
import UniformTypeIdentifiers

struct AttachButton: View {
    let add: ([AttachmentSource]) -> Void
    var actions: Bool = false
    var suggest: (() -> Void)?
    var claim: (() -> Void)?
    @State private var pickingPhoto = false
    @State private var pickingFile = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var problem: String?

    var body: some View {
        Group {
            if actions {
                Menu {
                    Button("Attach files", systemImage: "paperclip") { pickingFile = true }
                    Button("Choose photos", systemImage: "photo") { pickingPhoto = true }
                    if let claim {
                        Button("I’ll reply to the customer", systemImage: "person.crop.circle.badge.checkmark") {
                            claim()
                        }
                    }
                    if let suggest {
                        Button("Suggest Reply", systemImage: "sparkles") { suggest() }
                    }
                } label: {
                    Image(systemName: "paperclip").font(.title3).frame(width: 44, height: 44)
                }.accessibilityLabel("Reply tools")
            } else {
                HStack(spacing: 4) {
                    Button {
                        pickingFile = true
                    } label: {
                        Image(systemName: "paperclip").frame(width: 44, height: 44)
                    }.accessibilityLabel("Attach files")
                    Button {
                        pickingPhoto = true
                    } label: {
                        Image(systemName: "photo").frame(width: 44, height: 44)
                    }.accessibilityLabel("Choose photos")
                }.font(.title3).padding(.horizontal, 6).glassEffect()
            }
        }
        .photosPicker(
            isPresented: $pickingPhoto, selection: $photos, maxSelectionCount: 10,
            selectionBehavior: .ordered, matching: .images
        )
        .onChange(of: photos) { _, selected in
            guard !selected.isEmpty else { return }
            photos = []
            add(selected.map(AttachmentSource.image))
        }
        .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.item], allowsMultipleSelection: true) {
            result in
            do { add(try result.get().map(AttachmentSource.local)) } catch { problem = error.localizedDescription }
        }
        .alert(
            "Couldn’t attach files",
            isPresented: Binding(
                get: { problem != nil }, set: { if !$0 { problem = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(problem ?? "")
        }
    }
}

struct DraftFiles: View {
    let m: Model
    let files: [MailFile]
    let queue: AttachmentImport
    let remove: (MailFile) -> Void
    var compact = false

    var body: some View {
        if queue.busy {
            HStack {
                ProgressView().controlSize(.small)
                Text("Adding files…")
                Spacer()
                Button("Cancel") { queue.cancel() }
            }.font(.subheadline)
        }
        if let issue = queue.issue {
            HStack {
                Text(issue).foregroundStyle(.red)
                Spacer()
                Button("Dismiss", systemImage: "xmark.circle") { queue.cancel() }.labelStyle(.iconOnly)
            }.font(.subheadline)
        }
        if !files.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(files) { file in
                        let attachment = MailAttachment(account: "draft", message: file.id.uuidString, part: file.part)
                        VStack(alignment: .leading, spacing: 5) {
                            AttachmentPreview(store: m.attachments, file: attachment, compact: compact)
                                .frame(maxWidth: compact ? 176 : 340)
                            if !compact && attachment.photo {
                                HStack {
                                    Label(attachment.name, systemImage: "paperclip").lineLimit(1).truncationMode(
                                        .middle)
                                    Spacer()
                                    Text(attachment.size)
                                }.font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.trailing, attachment.photo ? 0 : 24)
                        .overlay(alignment: .topTrailing) {
                            Button {
                                remove(file)
                            } label: {
                                Image(systemName: "xmark.circle.fill").font(.title3)
                                    .symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.55))
                                    .frame(width: 40, height: 40).contentShape(.rect)
                            }.accessibilityLabel("Remove \(file.name)").disabled(queue.busy)
                        }
                    }
                }
            }.scrollBounceBehavior(.basedOnSize)
        }
    }
}
