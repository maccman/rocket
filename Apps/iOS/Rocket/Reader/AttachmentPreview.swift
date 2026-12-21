import ImageIO
import QuickLook
import RocketCore
import SwiftUI

struct AttachmentPreview: View {
    let store: AttachmentStore
    let file: MailAttachment
    var compact = false
    @State private var thumbnail: UIImage?
    @State private var previewFailed = false
    @State private var preview: URL?
    @State private var downloading = false
    @State private var issue: String?

    var body: some View {
        Button {
            guard !downloading else { return }
            downloading = true
            Task {
                defer { downloading = false }
                do { preview = try await store.url(for: file) } catch is CancellationError {} catch {
                    issue = error.localizedDescription
                }
            }
        } label: {
            if file.automatic && file.photo && !previewFailed {
                Color.secondary.opacity(0.10)
                    .frame(idealWidth: compact ? 72 : 340, maxWidth: compact ? 72 : 340)
                    .frame(height: compact ? 66 : 150)
                    .overlay {
                        if let thumbnail {
                            Image(uiImage: thumbnail).resizable().scaledToFill()
                        } else {
                            Image(systemName: "photo").font(.title2).foregroundStyle(.secondary)
                        }
                    }
                    .clipShape(.rect(cornerRadius: compact ? 11 : 17))
                    .overlay { if downloading { ProgressView() } }
            } else {
                HStack(spacing: 9) {
                    Image(systemName: file.photo ? "photo" : "doc")
                        .font(.title3).foregroundStyle(.tint)
                    VStack(alignment: .leading) {
                        Text(verbatim: file.name).lineLimit(1).truncationMode(.middle)
                        Text(file.size).font(.caption).foregroundStyle(.secondary)
                    }
                    if downloading {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.down.circle").foregroundStyle(.tint)
                    }
                }.padding(12).background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 14))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Preview \(file.name), \(file.size)")
        .task(id: file.id) {
            thumbnail = nil
            previewFailed = false
            defer { if !Task.isCancelled { previewFailed = thumbnail == nil } }
            guard file.automatic, file.photo,
                let url = try? await store.url(for: file, automatic: true)
            else { return }
            let image = await Self.image(at: url, size: compact ? 320 : 1200)
            if !Task.isCancelled { thumbnail = image }
        }
        .quickLookPreview($preview)
        .alert(
            "Can’t preview attachment",
            isPresented: Binding(
                get: { issue != nil }, set: { if !$0 { issue = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(issue ?? "")
        }
    }

    @concurrent private static func image(at url: URL, size: Int) async -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: size,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        return UIImage(cgImage: image)
    }
}
