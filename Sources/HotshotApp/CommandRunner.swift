import Foundation

public struct CommandResult: Equatable {
    public let status: Int32
    public let output: String

    public init(status: Int32, output: String = "") {
        self.status = status
        self.output = output
    }
}

/// One command of an update. `environment` is added to the app's own.
public struct Command: Equatable {
    public let path: String
    public let arguments: [String]
    public let environment: [String: String]

    public init(_ path: String, _ arguments: [String], environment: [String: String] = [:]) {
        self.path = path
        self.arguments = arguments
        self.environment = environment
    }
}

/// Runs the update's commands one after another and keeps everything they
/// print in one local log file, so a failed update can be looked into.
public final class CommandRunner {
    /// Longest any one command may take; a build from source is the slow one.
    public static let defaultTimeout: TimeInterval = 30 * 60

    private let logURL: URL
    private let timeout: TimeInterval

    /// Starts `logURL` afresh.
    public init(logURL: URL, timeout: TimeInterval = CommandRunner.defaultTimeout) throws {
        self.logURL = logURL
        self.timeout = timeout
        try FileManager.default.createDirectory(
            at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: logURL)
    }

    /// Run `command` to its end. Output goes to a file rather than a pipe: a
    /// helper process left behind would keep a pipe open and hang the update.
    public func run(_ command: Command) throws -> CommandResult {
        let log = try FileHandle(forWritingTo: logURL)
        defer { try? log.close() }
        try log.seekToEnd()
        try log.write(contentsOf: Data("$ \(([command.path] + command.arguments).joined(separator: " "))\n".utf8))

        let outputURL = logURL.appendingPathExtension("output")
        try Data().write(to: outputURL)
        defer { try? FileManager.default.removeItem(at: outputURL) }
        let output = try FileHandle(forWritingTo: outputURL)

        let task = Process()
        task.executableURL = URL(fileURLWithPath: command.path)
        task.arguments = command.arguments
        task.environment = ProcessInfo.processInfo.environment.merging(command.environment) { $1 }
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = output
        task.standardError = log
        try task.run()
        let watchdog = DispatchWorkItem { task.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        task.waitUntilExit()
        watchdog.cancel()
        try output.close()

        let text = String(decoding: try Data(contentsOf: outputURL), as: UTF8.self)
        try log.seekToEnd()
        try log.write(contentsOf: Data("\(text)\nexit status \(task.terminationStatus)\n".utf8))
        return CommandResult(status: task.terminationStatus, output: text)
    }
}
