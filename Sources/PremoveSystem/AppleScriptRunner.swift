import Foundation
import PremoveKit

/// Runs AppleScript through `/usr/bin/osascript`, killed after `timeout`.
///
/// A child process rather than NSAppleScript: NSAppleScript is not safe off
/// the main thread, and a restore runs off it. macOS attributes the Apple
/// Event to Premove (the responsible process), so the one-time "Premove wants
/// to control Finder" prompt names the right app.
///
/// Only for opening a Finder window. Reading folders goes through
/// `FinderDirect`, which starts no program.
public enum AppleScriptRunner {
    public struct Failure: Error, CustomStringConvertible {
        public let description: String
    }

    public static func run(_ source: String, timeout: TimeInterval = 5) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline { usleep(20_000) }
        if process.isRunning {
            process.terminate()
            throw Failure(description: "osascript did not finish within \(Int(timeout))s")
        }
        let output = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard process.terminationStatus == 0 else {
            let message = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw Failure(description: message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
