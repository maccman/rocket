import Foundation
import Security
import zlib

/// Only display the signed, embedded subject logo. Never dereference an SVG URL.
enum MarkCertificate {
    // SHA-256 of the DER mark roots published at https://bimigroup.org/vmc-issuers/
    // Ordinary web PKI and locally installed roots cannot issue a brand logo.
    private static let roots: Set<String> = [
        "504386c9ee8932fecc95fade427f69c3e2534b7310489e300fee448e33c46b42",  // DigiCert
        "7831d95a47d42508cd5c9e6264f9096bac19f04eb9b7c8bdd35fffc71c189617",  // Entrust VMCR1
        "cd122cb877c6928b9017b0f0b80dbd508196300bbd03cd7356c3beef524e7e0b",  // GlobalSign R42
        "1b82e7f4910b51e3e802a493acdc17ff58eac8b9eb7c09b52ac6cd2efb83598c",  // SSL.com ECC
        "8f9d1b7698886782a599b48510651c66a1aa0c5ca3192097bdc68534154bd30d",  // SSL.com RSA
    ]

    static func logo(pem: Data, domain: String) -> Data? {
        guard pem.count <= 131072, let text = String(data: pem, encoding: .utf8) else { return nil }
        let parts = text.components(separatedBy: "-----BEGIN CERTIFICATE-----").dropFirst()
        guard (3...6).contains(parts.count) else { return nil }
        var certificates = [SecCertificate]()
        for part in parts {
            guard let end = part.range(of: "-----END CERTIFICATE-----"),
                let der = Data(base64Encoded: String(part[..<end.lowerBound].filter { !$0.isWhitespace })),
                let certificate = SecCertificateCreateWithData(nil, der as CFData)
            else { return nil }
            certificates.append(certificate)
        }
        var result: SecTrust?
        let flags = CFOptionFlags(kSecRevocationUseAnyAvailableMethod | kSecRevocationNetworkAccessDisabled)
        guard let root = certificates.last, roots.contains((SecCertificateCopyData(root) as Data).sha256Hex),
            let revocation = SecPolicyCreateRevocation(flags),
            SecTrustCreateWithCertificates(
                certificates as CFArray, [SecPolicyCreateBasicX509(), revocation] as CFArray, &result) == errSecSuccess,
            let trust = result,
            SecTrustSetAnchorCertificates(trust, [root] as CFArray) == errSecSuccess,
            SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
            SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess,
            SecTrustEvaluateWithError(trust, nil),
            let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], chain.count >= 3,
            let anchor = chain.last, CFEqual(anchor, root)
        else { return nil }

        let value = kSecPropertyKeyValue as String
        let usage = kSecOIDExtendedKeyUsage as String
        // id-kp-BrandIndicatorforMessageIdentification (1.3.6.1.5.5.7.3.31)
        let bimi = Data([0x2b, 6, 1, 5, 5, 7, 3, 31])
        typealias Fields = [String: [String: Any]]
        guard let leaf = SecCertificateCopyValues(chain[0], nil, nil) as? Fields,
            let issuer = SecCertificateCopyValues(chain[1], nil, nil) as? Fields,
            (leaf[usage]?[value] as? [Data])?.contains(bimi) == true,
            (issuer[usage]?[value] as? [Data])?.contains(bimi) == true,
            leaf["1.3.6.1.4.1.11129.2.4.2"] != nil,  // Embedded certificate transparency timestamps
            leaf["2.5.29.31"] != nil,  // CRL distribution points
            let names = leaf["DNSNAMES"]?[value] as? [String],
            names.contains(where: { [domain, "default._bimi." + domain].contains($0.lowercased()) }),
            let fields = leaf["1.3.6.1.5.5.7.1.12"]?[value] as? [[String: Any]],
            let logo = fields.compactMap({ $0[value] as? Data }).first
        else { return nil }
        return embeddedSVG(logo)
    }

    // RFC 3709 LogotypeExtn, subjectLogo [2], direct [0], image, LogotypeImage and details.
    static func embeddedSVG(_ extensionData: Data) -> Data? {
        var bytes = extensionData
        for tag: UInt8 in [0x30, 0xa2, 0xa0, 0x30, 0x30, 0x30] {
            guard let contents = bytes.readDER(tag) else { return nil }
            bytes = contents
        }
        let prefix = "data:image/svg+xml;base64,"
        guard bytes.readDER(0x16) == Data("image/svg+xml".utf8),
            bytes.readDER(0x30) != nil, var uris = bytes.readDER(0x30),
            let uri = uris.readDER(0x16), uri.starts(with: prefix.utf8),
            let compressed = Data(base64Encoded: uri.dropFirst(prefix.utf8.count))
        else { return nil }
        guard let svg = inflateSVG(compressed), BrandSVG.accepts(svg) else { return nil }
        return svg
    }

    private static func inflateSVG(_ compressed: Data) -> Data? {
        var stream = z_stream()
        guard inflateInit2_(&stream, 15 + 16, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            return nil
        }
        defer { inflateEnd(&stream) }
        var output = Data(count: 32768)
        let status = compressed.withUnsafeBytes { input in
            output.withUnsafeMutableBytes { buffer in
                stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: UInt8.self).baseAddress)
                stream.avail_in = uInt(input.count)
                stream.next_out = buffer.bindMemory(to: UInt8.self).baseAddress
                stream.avail_out = uInt(buffer.count)
                return inflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END, stream.avail_in == 0 else { return nil }
        output.count = Int(stream.total_out)
        return output
    }
}

extension Data {
    /// Read one definite-length element of the signed logotype extension.
    fileprivate mutating func readDER(_ tag: UInt8) -> Data? {
        guard popFirst() == tag, let first = popFirst() else { return nil }
        var length = Int(first)
        if first >= 128 {
            let size = Int(first & 127)
            guard (1...3).contains(size), count >= size else { return nil }
            length = prefix(size).reduce(0) { $0 * 256 + Int($1) }
            removeFirst(size)
        }
        guard count >= length else { return nil }
        defer { removeFirst(length) }
        return prefix(length)
    }
}

/// Restrict AppKit input to static vector shapes. No scripts, stylesheets, external
/// resources, active attributes, recursive references or entity declarations.
final class BrandSVG: NSObject, XMLParserDelegate {
    static func accepts(_ data: Data) -> Bool {
        guard data.count <= 32768, !data.contains(0), let source = String(data: data, encoding: .utf8),
            !source.localizedCaseInsensitiveContains("<!DOCTYPE"),
            !source.localizedCaseInsensitiveContains("<!ENTITY")
        else { return false }
        let check = BrandSVG()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = check
        return parser.parse() && check.valid && check.hasTitle && check.depth == 0
    }

    private var valid = true
    private var hasTitle = false
    private var depth = 0
    private static let elements: Set<String> = [
        "title", "desc", "g", "path", "rect", "line", "circle", "ellipse", "polygon", "polyline",
    ]
    private static let attributes: Set<String> = [
        "xmlns", "xmlns:xlink", "xml:space", "version", "baseProfile", "viewBox", "preserveAspectRatio",
        "id", "class", "d", "x", "y", "width", "height", "rx", "ry", "cx", "cy", "r", "x1", "y1", "x2", "y2", "points",
        "fill", "fill-rule", "fill-opacity", "clip-rule", "stroke", "stroke-width", "stroke-linecap",
        "stroke-linejoin", "stroke-miterlimit", "stroke-opacity", "opacity", "transform",
    ]

    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
        qualifiedName: String?, attributes: [String: String]
    ) {
        if depth == 0 {
            let box =
                attributes["viewBox"]?.split(whereSeparator: { $0.isWhitespace || $0 == "," }).compactMap { Double($0) }
                ?? []
            valid =
                name == "svg" && attributes["xmlns"] == "http://www.w3.org/2000/svg"
                && attributes["baseProfile"] == "tiny-ps" && attributes["version"] == "1.2"
                && box.count == 4 && box[2] == box[3] && (1...16384).contains(box[2])
        } else {
            if name == "title", depth == 1 { hasTitle = true }
            if !Self.elements.contains(name) { valid = false }
        }
        depth += 1
        guard valid, depth <= 32,
            attributes.allSatisfy({ key, value in
                Self.attributes.contains(key) && !value.lowercased().contains("url") && !value.contains("\\")
            })
        else {
            valid = false
            parser.abortParsing()
            return
        }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        depth -= 1
    }

    func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) {
        valid = false
        parser.abortParsing()
    }
}
