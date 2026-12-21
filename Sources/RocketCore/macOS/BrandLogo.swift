import Foundation
import PublicHTTPS
import Synchronization

extension Item {
    /// Determine eligibility per received message, never per address or conversation.
    package func brandDomain(for post: Post?) -> String? {
        guard source == .gmail, case .gmail = destination, let post, !post.mine,
            let mail = post.mail, mail.authenticated == true, mail.allowsDefaultBrand == true,
            let address = try? Address.email(mail.from), let domain = address.split(separator: "@").last,
            BrandLogo.validHost(String(domain))
        else { return nil }
        return String(domain)
    }
}

/// The default BIMI selector. No local part, message selector,
/// Gmail token or message-supplied image URL is sent to the resolver.
package enum BrandLogo {
    package static func load(_ domain: String) async -> Data? {
        await load(domain, fetch: fetch)
    }

    static func load(_ domain: String, fetch: @Sendable (URL) async -> Data?) async -> Data? {
        func record(_ name: String, version: String) async -> [String: String]? {
            guard !Task.isCancelled,
                let url = URL(string: "https://dns.google/resolve?name=\(name)&type=TXT&edns_client_subnet=0.0.0.0/0"),
                let data = await fetch(url)
            else { return nil }
            return parse(data, version: version)
        }
        guard validHost(domain),
            var assertion = await record("default._bimi." + domain, version: "BIMI1")
        else { return nil }
        let labels = domain.split(separator: ".")
        if assertion.isEmpty && labels.count == 2 { return nil }
        if !assertion.isEmpty && certificateURL(assertion) == nil { return nil }
        guard let policy = await record("_dmarc." + domain, version: "DMARC1"), policy["psd"] != "y",
            policy.isEmpty || enforced(policy)
        else { return nil }
        var owner = domain
        if assertion.isEmpty || policy.isEmpty {
            // Bounded DMARC tree walk (RFC 9989 §4.10). Never guess a registrable
            // domain by slicing off the last two labels or cross an explicit boundary.
            guard labels.count > 2, policy["psd"] != "n" else { return nil }
            var organization: (name: String, policy: [String: String])?
            for count in stride(from: min(labels.count - 1, 7), through: 2, by: -1) {
                let parent = labels.suffix(count).joined(separator: ".")
                guard let candidate = await record("_dmarc." + parent, version: "DMARC1") else { return nil }
                if candidate["psd"] == "y" { break }
                if !candidate.isEmpty { organization = (parent, candidate) }
                if candidate["psd"] == "n" { break }
            }
            guard let organization, enforced(organization.policy, inherited: true) else { return nil }
            if assertion.isEmpty {
                owner = organization.name
                guard let inherited = await record("default._bimi." + owner, version: "BIMI1") else { return nil }
                assertion = inherited
            }
        }
        guard let url = certificateURL(assertion), !Task.isCancelled,
            let pem = await fetch(url), !Task.isCancelled
        else { return nil }
        return MarkCertificate.logo(pem: pem, domain: owner)
    }

    static func validHost(_ host: String) -> Bool {
        host.utf8.count <= 239
            && host.matches(
                #"\A(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{0,61}[a-z0-9]\z"#)
    }

    static func certificateURL(_ tags: [String: String]) -> URL? {
        guard tags["lps"] == nil, let raw = tags["a"], raw.utf8.count <= 2048,
            raw.hasPrefix("https://"), !raw.contains("\\"), !raw.contains(where: { $0.isWhitespace }),
            let url = URL(string: raw, encodingInvalidCharacters: false),
            let host = url.host, validHost(host.lowercased()), url.port == nil,
            url.user == nil, url.password == nil, url.fragment == nil,
            raw.dropFirst(8).prefix(while: { $0 != "/" }) == host
        else { return nil }
        return url
    }

    static func enforced(_ tags: [String: String], inherited: Bool = false) -> Bool {
        guard let policy = tags["p"], ["reject", "quarantine"].contains(policy),
            (tags["pct"] ?? "100") == "100", tags["t"] != "y"
        else { return false }
        return !inherited || ["reject", "quarantine"].contains(tags["sp"] ?? policy)
    }

    // An empty result permits inheritance. An error, malformed record or conflict does not.
    static func parse(_ response: Data, version: String) -> [String: String]? {
        guard let dns = try? JSON(data: response), let status = dns["Status"].value as? Int,
            status == 0 || status == 3, !dns["TC"].bool
        else { return nil }
        let records = dns["Answer"].items.filter { answer in
            guard answer["type"].int == 16 else { return false }
            let first = answer["data"].text.prefix { $0 != ";" }.split(separator: "=", maxSplits: 1)
            return first.count == 2 && String(first[0]).trimmed.lowercased() == "v"
                && String(first[1]).trimmed == version
        }
        if records.isEmpty { return [:] }
        guard status == 0, records.count == 1 else { return nil }
        var tags = [String: String]()
        for component in records[0]["data"].text.split(separator: ";") {
            let field = String(component).trimmed
            if field.isEmpty { continue }
            guard let equals = field.firstIndex(of: "=") else { return nil }
            let tag = String(field[..<equals]).trimmed.lowercased()
            guard !tag.isEmpty, tags[tag] == nil else { return nil }
            let value = String(field[field.index(after: equals)...]).trimmed
            tags[tag] = version == "DMARC1" && ["p", "sp", "t", "psd"].contains(tag) ? value.lowercased() : value
        }
        return tags["v"] == version ? tags : nil
    }

    // libcurl's socket hook checks the actual destination address. Keep blocking
    // transfers off Swift's cooperative pool and bound concurrency during scrolling.
    private static let downloads: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .utility
        return queue
    }()

    private static func fetch(_ url: URL) async -> Data? {
        let cancelled = Mutex(false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                downloads.addOperation {
                    guard !cancelled.withLock({ $0 }) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    var bytes = Data(count: 131072)
                    let count = bytes.withUnsafeMutableBytes { buffer in
                        RocketPublicGET(
                            url.absoluteString, buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count)
                    }
                    continuation.resume(returning: count > 0 ? bytes.prefix(count) : nil)
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }
}
