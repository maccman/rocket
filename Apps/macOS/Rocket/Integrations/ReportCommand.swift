import Darwin
import Foundation
import RocketCore

/// Agent skills and the delivery test both use the same link, even with multiple apps installed.
struct ReportCommand: Sendable {
    enum Status: Equatable {
        case missing, installed
        case other(String)
        case occupied, unavailable
    }

    let home: URL
    let command: URL
    var link: URL { home.appendingPathComponent(".local/bin/rocket") }

    var status: Status {
        let manager = FileManager.default
        guard manager.isExecutableFile(atPath: command.path) else { return .unavailable }
        if let target = try? manager.destinationOfSymbolicLink(atPath: link.path) {
            if target == command.path { return .installed }
            if target.hasSuffix(".app/Contents/Resources/rocket") { return .other(target) }
            return .occupied
        }
        return manager.fileExists(atPath: link.path) ? .occupied : .missing
    }

    func install(replacing previous: String? = nil) throws {
        let manager = FileManager.default
        let parent = link.deletingLastPathComponent()
        let changed = Problem("The command path changed. Check the destination again.")
        try manager.createDirectory(at: parent, withIntermediateDirectories: true)
        if let previous {
            let temp = parent.appendingPathComponent(".rocket-\(UUID().uuidString)")
            try manager.createSymbolicLink(at: temp, withDestinationURL: command)
            defer { try? manager.removeItem(at: temp) }
            guard status == .other(previous) else { throw changed }
            // Replace the link itself atomically. FileManager's replaceItemAt fails on a dangling link.
            guard rename(temp.path, link.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } else {
            guard status == .missing else { throw changed }
            try manager.createSymbolicLink(at: link, withDestinationURL: command)
        }
        guard status == .installed else { throw changed }
    }

    func installInbox(_ copy: SkillCopy, from library: SkillLibrary, overwrite: Bool = false) throws {
        guard copy.skill == .inbox, copy == library.inspect(.inbox), copy.status != .blocked,
            !copy.overwrites || overwrite
        else { throw Problem("Check the inbox skill and confirm any replacement before installing.") }
        switch status {
        case .installed: break
        case .missing: try install()
        default: throw Problem("Check the CLI link in Manage Skills before installing.")
        }
        do {
            try library.sync([copy], overwrite: overwrite)
        } catch {
            throw Problem(
                "The CLI is linked. Couldn’t finish installing the inbox skill. \(error.localizedDescription)")
        }
    }

    func sendTest() async throws -> Item {
        guard status == .installed else { throw Problem("Install or relink the CLI in this copy of Rocket first.") }
        let arguments = [
            "notify", "--agent", "Rocket", "--thread", "setup", "--id", UUID().uuidString, "--attention", "fyi",
            "Inbox delivery verified", "Your local command delivered this test. Archive it when you’re finished.",
        ]
        let expected = try AgentNotice.parse(arguments) { Data() }.item()
        let process = Process()
        process.executableURL = link
        process.arguments = arguments
        process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let deadline = ContinuousClock.now + .seconds(10)
        do {
            while process.isRunning {
                guard ContinuousClock.now < deadline else { throw Problem("The Rocket command timed out.") }
                try await Task.sleep(for: .milliseconds(50))
            }
        } catch {
            if process.isRunning { process.terminate() }
            throw error
        }
        guard process.terminationStatus == 0 else {
            throw Problem("The command couldn’t queue a report. Check the CLI link and your Reports folder.")
        }
        return expected
    }
}

extension Model {
    func testDelivery(using command: ReportCommand) async throws {
        guard writable else { throw Problem("The local inbox must be writable to test delivery.") }
        let expected = try await command.sendTest()
        // The CLI wake signal may already have caused an import. Verify this event, not just the thread.
        importReports()
        guard lookup(expected.id)?.posts.contains(where: { $0.id == expected.revision }) == true else {
            throw Problem("The command ran, but this inbox didn’t receive the test. Check the CLI destination.")
        }
    }
}
