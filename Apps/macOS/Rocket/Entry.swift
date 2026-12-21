import Foundation
import RocketCore

/// The same signed executable handles local commands without starting a GUI or loading accounts.
@main
enum Entry {
    @MainActor static func main() {
        var args = Array(CommandLine.arguments.dropFirst())
        guard args.first == "--rocket-cli" || args.first == "notify" else {
            RocketApp.main()
            return
        }
        if args.first == "--rocket-cli" { args.removeFirst() }
        if args.isEmpty || (args.count <= 2 && (args.last == "--help" || args.last == "-h")) {
            if args.first != "notify" { print(InboxCLI.help + "\n") }
            print(AgentNotice.help)
            return
        }
        do {
            if args.first == "mcp" {
                if args == ["mcp"] {
                    try MCPBridge.run()
                } else if args.count == 3, args[1] == "--new-message", let token = UUID(uuidString: args[2]) {
                    try MCPBridge.run(token: token)
                } else {
                    throw Problem("Usage: rocket mcp")
                }
                return
            }
            func readInput() throws -> Data {
                guard isatty(STDIN_FILENO) == 0 else { throw Problem("Supply a message or pipe UTF-8 text on stdin.") }
                var data = Data()
                while data.count <= 1_000_000,
                    let chunk = try FileHandle.standardInput.read(upToCount: 64 * 1024), !chunk.isEmpty
                {
                    data.append(chunk)
                }
                return data
            }
            if args.first != "notify" {
                let request = try InboxCLI.request(args, input: readInput)
                let result = try MCPBridge.request(request, folder: LocalPaths.support)
                try FileHandle.standardOutput.write(contentsOf: result + Data([10]))
                return
            }
            let notice = try AgentNotice.parse(args, input: readInput)
            umask(0o077)
            let home = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()
            guard home.hasPrefix("/") else { throw Problem("HOME must be an absolute path.") }
            let root = URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent(
                "Library/Application Support/" + LocalPaths.folderName)
            try notice.enqueue(in: root)
            DistributedNotificationCenter.default().postNotificationName(
                AgentNotice.wake, object: nil, userInfo: nil, deliverImmediately: true)
            print("Queued in Rocket")
        } catch {
            FileHandle.standardError.write(Data("rocket: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}

enum LocalPaths {
    static var home: URL {
        #if DEBUG
            if let path = ProcessInfo.processInfo.environment["ROCKET_TEST_HOME"]
                ?? (Bundle.main.object(forInfoDictionaryKey: "RocketTestHome") as? String), path.hasPrefix("/")
            {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        #endif
        return FileManager.default.homeDirectoryForCurrentUser
    }

    static var folderName: String {
        Bundle.main.bundleIdentifier == "app.rocket.preview" ? "Rocket Preview" : "Rocket"
    }

    static var support: URL {
        home.appendingPathComponent("Library/Application Support/" + folderName)
    }
}
