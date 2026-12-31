import Foundation

/// Times the phases of a restore when `PREMOVE_TRACE_MOVES=1`, so a slow
/// restore says where its seconds went instead of being guessed at.
public enum PhaseTrace {
    public static var enabled: Bool { ProcessInfo.processInfo.environment["PREMOVE_TRACE_MOVES"] == "1" }

    @discardableResult
    public static func measure<T>(_ label: String, _ body: () throws -> T) rethrows -> T {
        guard enabled else { return try body() }
        let start = Date()
        defer { line("\(label): \(String(format: "%.2f", Date().timeIntervalSince(start)))s") }
        return try body()
    }

    public static func line(_ text: String) {
        guard enabled else { return }
        FileHandle.standardError.write(Data(("[time] " + text + "\n").utf8))
    }
}
