import Darwin
import Foundation
import RocketCore

/// Each call uses a short-lived Unix socket. Only the app owns the live inbox and writer.
/// The CLI doesn't open SQLite, start SwiftUI or touch Keychain.
final class MCPBridge {
    private static let unavailable = Problem(
        "Open the Rocket inbox and check mailbox access in Settings → Agents.")
    private let source: DispatchSourceRead
    private let path: String

    private static func socketPath(_ folder: URL, create: Bool) throws -> String {
        // sockaddr_un has only 104 bytes on macOS, including when the home path is long.
        let digest = Data(folder.standardizedFileURL.path.utf8).sha256Hex
        let dir = "/tmp/rocket-\(geteuid())-\(digest.prefix(32))"
        if create && mkdir(dir, 0o700) != 0 && errno != EEXIST { throw unavailable }
        var info = stat()
        guard lstat(dir, &info) == 0, info.st_uid == geteuid(),
            info.st_mode & (S_IFMT | 0o777) == (S_IFDIR | 0o700)
        else { throw unavailable }
        return dir + "/mcp"
    }

    private static func openSocket(_ path: String, listen: Bool) throws -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw unavailable }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw unavailable }
        let size = socklen_t(address.sun_len)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                listen ? Darwin.bind(fd, $0, size) : Darwin.connect(fd, $0, size)
            }
        }
        guard result == 0, fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else {
            close(fd)
            throw unavailable
        }
        return fd
    }

    private static func configure(_ fd: Int32) throws {
        var uid: uid_t = 0
        var gid: gid_t = 0
        var yes: Int32 = 1
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        let size = socklen_t(MemoryLayout<timeval>.size)
        guard getpeereid(fd, &uid, &gid) == 0, uid == geteuid(),
            fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size)) == 0,
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, size) == 0,
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, size) == 0
        else { throw unavailable }
    }

    private static func receive(_ fd: Int32, max: Int) throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while data.count <= max && ContinuousClock.now < deadline {
            let count = read(fd, &buffer, buffer.count)
            if count == 0 && !data.isEmpty { return data }
            guard count > 0 else { throw unavailable }
            data.append(buffer, count: count)
        }
        throw unavailable
    }

    private static func send(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                guard count > 0 else { throw unavailable }
                offset += count
            }
        }
        shutdown(fd, SHUT_WR)
    }

    init(folder: URL, handle: @escaping @MainActor @Sendable (Data) throws -> Data) throws {
        let path = try Self.socketPath(folder, create: true)
        self.path = path
        if let other = try? Self.openSocket(path, listen: false) {
            close(other)
            throw Problem("Another Rocket window is serving MCP.")
        }
        unlink(path)  // stale socket after an unclean exit
        let listener = try Self.openSocket(path, listen: true)
        guard Darwin.listen(listener, 8) == 0, fcntl(listener, F_SETFL, O_NONBLOCK) == 0 else {
            close(listener)
            unlink(path)
            throw Self.unavailable
        }
        let queue = DispatchQueue(label: "app.rocket.mcp")
        source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: queue)
        source.setCancelHandler { close(listener) }
        source.setEventHandler {
            let client = accept(listener, nil, nil)
            guard client >= 0 else { return }
            defer { close(client) }
            do {
                guard fcntl(client, F_SETFL, 0) == 0 else { return }
                try Self.configure(client)
                let input = try Self.receive(client, max: 131072)
                let output: Data
                do {
                    output = try DispatchQueue.main.sync { try handle(input) }
                } catch {
                    let message = (error as? Problem)?.errorDescription ?? "Rocket couldn't apply the request."
                    output = try JSONSerialization.data(withJSONObject: ["error": message])
                }
                try Self.send(output, to: client)
            } catch {
                // Disconnected, invalid or timed-out peer. Never log mailbox data.
            }
        }
        source.resume()
    }

    deinit {
        source.cancel()
        unlink(path)
        rmdir(URL(fileURLWithPath: path).deletingLastPathComponent().path)
    }

    static func request(_ input: Data, folder: URL) throws -> Data {
        let path = try socketPath(folder, create: false)
        let fd = try openSocket(path, listen: false)
        defer { close(fd) }
        try configure(fd)
        try send(input, to: fd)
        let output = try receive(fd, max: 1_048_576)
        if let error = (try JSONSerialization.jsonObject(with: output) as? [String: Any])?["error"] as? String {
            throw Problem(error)
        }
        return output
    }

    // This namespace only derives a socket name. No directory or inbox is created here.
    static func endpoint(for token: UUID) -> URL {
        URL(fileURLWithPath: "/rocket/new-message/" + token.uuidString)
    }

    static func run(token: UUID? = nil) throws {
        let folder = token.map(endpoint) ?? LocalPaths.support
        var session = MCPSession(scoped: token != nil)
        var line = Data()
        while true {
            let chunk = FileHandle.standardInput.availableData
            if chunk.isEmpty { return }
            for byte in chunk {
                if byte == 10 {
                    if var data = try session.respond(line, call: { try request($0, folder: folder) }) {
                        data.append(10)
                        try FileHandle.standardOutput.write(contentsOf: data)
                    }
                    line.removeAll(keepingCapacity: true)
                } else {
                    guard line.count < 131072 else { throw Problem("MCP request exceeds 128 KiB.") }
                    line.append(byte)
                }
            }
        }
    }
}

extension Model {
    func configureMCP() {
        mcpFeed = MCPFeed()
        guard writable, db.mcpEnabled else {
            mcpBridge = nil
            return
        }
        guard mcpBridge == nil else { return }
        do {
            mcpBridge = try MCPBridge(folder: store.url.deletingLastPathComponent()) { [weak self] request in
                guard let self, self.mcpBridge != nil else { throw Problem("Mailbox access is off.") }
                return try self.handleMCP(request)
            }
        } catch { self.error = error.localizedDescription }
    }

    func handleMCP(_ data: Data) throws -> Data {
        try handleMCP(MCPCall(data))
    }

    func handleMCP(_ call: MCPCall) throws -> Data {
        guard writable else { throw Problem("The inbox is unavailable.") }
        let result = try db.mcpCall(call, index: conversations, feed: &mcpFeed, generation: dbGeneration) { email in
            // A contact in another address book may use this address. Only use the mailbox's own profile.
            guard let profile = photos.google[email]?.profile, profile.email == email else { return nil }
            return Address.contactName(profile.name, for: email)
        }
        switch result.change {
        case nil: break
        case .people(let people, let teammates):
            try composing?.checkContactChange(from: db.people, to: people)
            for draft in db.drafts { try draft.checkContactChange(from: db.people, to: people) }
            do {
                try updatePeople(people, teammates: teammates, notice: "Local agent updated People")
            } catch {
                throw Problem("Couldn’t save contacts. Check People and try again.")
            }
        case .conversation(let change):
            guard jobs[change.id] == nil, outgoing(in: change) == nil,
                composing.flatMap({ db.threadID(for: $0) }) != change.id,
                let i = db.items.firstIndex(where: { $0.id == change.id })
            else { throw Problem("This conversation is busy. Read again later.") }
            do {
                try persistChanges { $0.items[i] = change }
            } catch {
                throw Problem("Couldn't save the inbox. Retry with the same operation ID.")
            }
            if call.archive { decisions.cancel(id: change.id) }
        }
        return result.json
    }
}
