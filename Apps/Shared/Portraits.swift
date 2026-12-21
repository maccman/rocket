import Contacts
import ImageIO
import RocketCore
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
    import AppKit
    typealias PortraitImage = NSImage
#else
    import UIKit
    typealias PortraitImage = UIImage
#endif

/// Only Google People API results can nominate a remote contact photo. No mail token, cookies or redirects.
private final class PortraitSession: NSObject, URLSessionTaskDelegate {
    static let session = URLSession(configuration: .ephemeral, delegate: PortraitSession(), delegateQueue: nil)
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

extension CNAuthorizationStatus {
    fileprivate var allowsPhotos: Bool {
        #if os(iOS)
            self == .authorized || self == .limited
        #else
            self == .authorized
        #endif
    }
}

private enum Thumbnails {
    static func prepare(_ data: Data) -> Data? {
        guard data.count <= 12_000_000, let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 128,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                ] as CFDictionary)
        else { return nil }
        let bytes = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? bytes as Data : nil
    }

    static func local(_ email: String) async -> Data? {
        await Task.detached(priority: .utility) {
            let status = CNContactStore.authorizationStatus(for: .contacts)
            guard status.allowsPhotos else { return nil as Data? }
            let keys = [CNContactEmailAddressesKey, CNContactThumbnailImageDataKey] as [CNKeyDescriptor]
            let predicate = CNContact.predicateForContacts(matchingEmailAddress: email)
            let results = try? CNContactStore().unifiedContacts(matching: predicate, keysToFetch: keys)
            let matches = results?.filter { $0.emailAddresses.contains { ($0.value as String).lowercased() == email } }
            guard matches?.count == 1 else { return nil }
            return matches?.first?.thumbnailImageData
        }.value
    }

    static func download(_ url: URL) async throws -> Data? {
        guard PhotoContact.trustedPhoto(url) else { return nil }
        let (stream, response) = try await PortraitSession.session.bytes(for: URLRequest(url: url, timeoutInterval: 15))
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.expectedContentLength < 3_000_000,
            response.mimeType?.hasPrefix("image/") == true
        else { return nil }
        var data = Data()
        for try await byte in stream {
            guard data.count < 3_000_000 else { return nil }
            data.append(byte)
        }
        return prepare(data)
    }
}

@MainActor
struct ContactPhotoPermission {
    // Only prepare-signing.sh stamps the official app. Local release builds can
    // have the same bundle ID, and Preview can also be built with optimizations.
    static func production(in info: [String: Any]? = Bundle.main.infoDictionary) -> Self? {
        guard info?["CFBundleIdentifier"] as? String == "app.rocket",
            let revision = info?["RocketSourceRevision"] as? String,
            revision.utf8.count == 40, revision.allSatisfy(\.isHexDigit)
        else { return nil }
        return Self()
    }

    var status: () -> CNAuthorizationStatus = { CNContactStore.authorizationStatus(for: .contacts) }
    var request: () async throws -> Bool = { try await CNContactStore().requestAccess(for: .contacts) }
}

@Observable @MainActor final class Portraits {
    struct GoogleDirectory {
        var profile: PhotoContact?
        var contacts: [PhotoContact] = [] {
            didSet {
                names = [:]
                for contact in contacts where contact.name != contact.email {
                    names[contact.email] = contact.name
                }
            }
        }
        private(set) var names: [String: String] = [:]
        // Other contacts must never become address suggestions or affect inbox triage.
        var otherPhotos: [String: URL] = [:]
        var hasOtherContactsAccess = false
        var hasContactsAccess = false
        var issue: String?
        var loading = false
    }
    private(set) var google = [String: GoogleDirectory]()
    private(set) var contacts: [PhotoContact] = []
    private var directory: [String: PhotoContact] = [:]
    private var otherPhotos: [String: URL] = [:]
    var hasOtherContactsAccess: Bool { google.values.contains(where: \.hasOtherContactsAccess) }
    var issue: String? { google.values.compactMap(\.issue).first }
    var loading: Bool { google.values.contains(where: \.loading) }
    private(set) var revision = 0
    private(set) var localAccess: CNAuthorizationStatus?
    var supportsAppleContacts: Bool { permission != nil }
    private let permission: ContactPhotoPermission?
    private var requestedLocalAccess = false
    @ObservationIgnored private var jobs = [String: Task<Void, Never>]()
    @ObservationIgnored private var cache = NSCache<NSString, PortraitImage>()
    @ObservationIgnored private var logos: [String: (expires: Date, task: Task<Data?, Never>)] = [:]
    private let loadLogo: @Sendable (String) async -> Data?
    var useBrandLogos = false {
        didSet {
            guard useBrandLogos != oldValue else { return }
            clearLogos()
            reset()
        }
    }
    private let base: URL
    init(
        folder: URL, permission: ContactPhotoPermission?,
        loadLogo: @escaping @Sendable (String) async -> Data? = Portraits.brandImage
    ) {
        self.permission = permission
        self.loadLogo = loadLogo
        base = folder.appendingPathComponent("Photos")
    }
    nonisolated private static func brandImage(_ domain: String) async -> Data? {
        #if os(macOS)
            return await BrandLogo.load(domain)
        #else
            return nil
        #endif
    }

    private var remote: URL { base.appendingPathComponent("Google") }
    private var personal: URL { base.appendingPathComponent("Custom") }

    func reset() {
        revision += 1
        cache.removeAllObjects()
    }
    private func rebuildDirectory() {
        directory = [:]
        otherPhotos = [:]
        contacts = []
        for key in google.keys.sorted() {
            guard let book = google[key] else { continue }
            for person in book.contacts where directory[person.email] == nil {
                contacts.append(person)
                directory[person.email] = person
            }
            otherPhotos.merge(book.otherPhotos) { first, _ in first }
        }
        reset()
    }

    func forgetGoogle(account: String? = nil) {
        if let account {
            jobs.removeValue(forKey: account)?.cancel()
            google[account] = nil
        } else {
            for job in jobs.values { job.cancel() }
            jobs.removeAll()
            google.removeAll()
        }
        clearLogos()
        try? FileManager.default.removeItem(at: remote)
        rebuildDirectory()
    }

    func requestLocalPhotos() async {
        // A system prompt can itself cause the app to resign and regain focus.
        guard let permission, localAccess == .notDetermined, !requestedLocalAccess, !Task.isCancelled else { return }
        requestedLocalAccess = true
        _ = try? await permission.request()
        guard localAccess != nil else { return }  // Last account disconnected while the prompt was open.
        updateLocalAccess(enabled: true)
    }

    func updateLocalAccess(enabled: Bool) {
        let status = enabled ? permission?.status() : nil
        guard status != localAccess else { return }
        let wasAuthorized = localAccess?.allowsPhotos == true
        localAccess = status
        if wasAuthorized || status?.allowsPhotos == true { reset() }
    }

    func refresh(account: String, credential: Credential, transport: Transport = .live) {
        jobs[account]?.cancel()
        let permissions = credential.scopes ?? []
        let other = permissions.contains(GoogleAccess.otherContacts)
        guard permissions.contains(GoogleAccess.profile) || permissions.contains(GoogleAccess.contacts) || other else {
            if google[account] != nil { forgetGoogle(account: account) }
            return
        }
        var book = google[account] ?? GoogleDirectory()
        book.hasOtherContactsAccess = other
        book.hasContactsAccess = permissions.contains(GoogleAccess.contacts)
        if !other { book.otherPhotos = [:] }
        if !permissions.contains(GoogleAccess.contacts) { book.contacts = [] }
        if !permissions.contains(GoogleAccess.profile) { book.profile = nil }
        book.loading = true
        book.issue = nil
        google[account] = book
        rebuildDirectory()
        jobs[account] = Task {
            do {
                let service = Service(token: try await credential.access(), transport: transport)
                let own =
                    permissions.contains(GoogleAccess.profile) ? try? await service.ownProfile(account: account) : nil
                try Task.checkCancellation()
                let saved = permissions.contains(GoogleAccess.contacts) ? try? await service.googleContacts() : []
                try Task.checkCancellation()
                book.profile = own
                if let saved { book.contacts = saved }
                google[account] = book
                rebuildDirectory()
                let others = other ? try? await service.googleContacts(other: true) : []
                try Task.checkCancellation()
                book.otherPhotos = Dictionary(uniqueKeysWithValues: (others ?? []).map { ($0.email, $0) })
                    .compactMapValues(\.photo)
                if saved == nil || others == nil || (permissions.contains(GoogleAccess.profile) && own == nil) {
                    book.issue = "Some Google photos are unavailable. Choose Manage → Refresh Contacts to try again."
                }
            } catch {
                book.issue = "Couldn’t load Google Contacts. Choose Manage → Refresh Contacts to try again."
            }
            guard !Task.isCancelled else { return }
            book.loading = false
            google[account] = book
            jobs[account] = nil
            rebuildDirectory()
        }
    }

    func name(_ email: String?) -> String? {
        guard let email else { return nil }
        return google[email]?.profile?.name ?? directory[email]?.name
    }

    func googlePhoto(_ email: String) -> URL? {
        google[email]?.profile?.photo ?? directory[email]?.photo ?? otherPhotos[email]
    }

    private func file(_ key: String, in directory: URL) -> URL {
        let hash = Data(key.utf8).sha256Hex
        return directory.appendingPathComponent(hash + ".png")
    }
    private func write(_ data: Data, to file: URL) throws {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        #if os(iOS)
            try data.write(to: file, options: [.atomic, .completeFileProtection])
        #else
            try data.write(to: file, options: .atomic)
        #endif
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
    func hasCustom(_ email: String) -> Bool {
        FileManager.default.fileExists(atPath: file(email, in: personal).path)
    }

    #if os(macOS)
        func customize(_ email: String, remove: Bool = false) throws {
            let key = try Address.email(email)
            let url = file(key, in: personal)
            if remove {
                if hasCustom(key) { try FileManager.default.removeItem(at: url) }
            } else {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.image]
                guard panel.runModal() == .OK, let chosen = panel.url else { return }
                guard (try chosen.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max) <= 12_000_000,
                    let data = Thumbnails.prepare(try Data(contentsOf: chosen))
                else { throw Problem("Choose an image under 12 MB.") }
                try write(data, to: url)
            }
            reset()
        }
    #else
        func customize(_ email: String, with bytes: Data?) throws {
            let key = try Address.email(email)
            let url = file(key, in: personal)
            if let bytes {
                guard let data = Thumbnails.prepare(bytes) else { throw Problem("Choose an image under 12 MB.") }
                try write(data, to: url)
            } else if hasCustom(key) {
                try FileManager.default.removeItem(at: url)
            }
            reset()
        }
    #endif

    private func clearLogos() {
        for entry in logos.values { entry.task.cancel() }
        logos.removeAll()
    }

    private func logo(_ domain: String) async -> PortraitImage? {
        if let entry = logos[domain], entry.expires > .now {
            return await entry.task.value.flatMap({ PortraitImage(data: $0) })
        }
        if logos.count >= 256, let oldest = logos.min(by: { $0.value.expires < $1.value.expires }) {
            logos.removeValue(forKey: oldest.key)?.task.cancel()
        }
        let task = Task(priority: .utility) { [loadLogo] in await loadLogo(domain) }
        logos[domain] = (Date.now.addingTimeInterval(900), task)
        return await task.value.flatMap({ PortraitImage(data: $0) })
    }

    func image(_ email: String, brandDomain: String? = nil) async -> PortraitImage? {
        let current = revision
        if let cached = cache.object(forKey: email as NSString) { return cached }
        var result = PortraitImage(contentsOfFile: file(email, in: personal).path)
        if result == nil, localAccess?.allowsPhotos == true, let data = await Thumbnails.local(email) {
            result = PortraitImage(data: data)
        }
        if result == nil, let url = googlePhoto(email), current == revision, !Task.isCancelled {
            let thumb = file(email + "\n" + url.absoluteString, in: remote)
            result = PortraitImage(contentsOfFile: thumb.path)
            if result == nil, let bytes = try? await Thumbnails.download(url), current == revision, !Task.isCancelled {
                try? write(bytes, to: thumb)
                result = PortraitImage(data: bytes)
            }
        }
        guard current == revision, !Task.isCancelled else { return nil }
        if let result {
            cache.countLimit = 400
            cache.setObject(result, forKey: email as NSString)
            return result
        }
        // Never cache a domain logo under an address. Another message from it may fail DMARC.
        guard useBrandLogos, !loading, let brandDomain, email.hasSuffix("@" + brandDomain) else { return nil }
        let brand = await logo(brandDomain)
        return current == revision && !Task.isCancelled ? brand : nil
    }
}
