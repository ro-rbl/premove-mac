import Foundation
import Testing
@testable import PremoveSystem
import PremoveKit

private struct Refused: Error {}

@Test func finderIsAskedOnceForAllWindowsWhenItCanAnswer() {
    var single = 0
    let folders = FinderDirect.folders(ids: { [1, 2] }, urls: { ["file:///a/", "file:///b/"] },
                                       url: { _ in single += 1; return nil })
    #expect(folders == [1: "file:///a/", 2: "file:///b/"])
    #expect(single == 0)
}

@Test func oneOddFinderWindowDoesNotCostTheOthersTheirFolders() {
    let folders = FinderDirect.folders(ids: { [1, 2, 3] }, urls: { throw Refused() },
                                       url: { id in if id == 2 { throw Refused() }; return "file:///\(id)/" })
    #expect(folders == [1: "file:///1/", 3: "file:///3/"])
}

@Test func aFinderThatDoesNotAnswerIsNotAskedWindowByWindow() {
    var single = 0
    #expect(FinderDirect.folders(ids: { throw Refused() }, urls: { [] }, url: { _ in single += 1; return nil }) == [:])
    // Slow rather than refusing: the per-window questions stop at the deadline.
    _ = FinderDirect.folders(ids: { [1, 2, 3] }, urls: { throw Refused() },
                             url: { _ in single += 1; usleep(30_000); return nil }, budget: 0.01)
    #expect(single == 1)
}

@Test func noFinderWindowsMeansNoFurtherQuestions() {
    var asked = 0
    #expect(FinderDirect.folders(ids: { [] }, urls: { asked += 1; return [] }, url: { _ in nil }) == [:])
    #expect(asked == 0)
}

/// Twice the screen froze right after an `osascript` started by the automatic
/// save connected to the window server (`FinderDirect`). Nothing the automatic
/// save runs may start a program.
@Test func theAutomaticSaveStartsNoOtherProgram() throws {
    let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/PremoveSystem")
    for name in ["QuickSnapshot.swift", "FinderDirect.swift"] {
        let code = try String(contentsOf: sources.appendingPathComponent(name), encoding: .utf8)
            .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.hasPrefix("//") }
        #expect(!code.contains { $0.contains("AppleScriptRunner") || $0.contains("Process()") }, "\(name)")
    }
    let quick = try String(contentsOf: sources.appendingPathComponent("QuickSnapshot.swift"), encoding: .utf8)
    #expect(quick.contains("absorbFinderFolders(FinderDirect.folders())"))
}

/// A restore reads the folders too. Only opening a Finder window may still go
/// through `osascript`.
@Test func readingFinderFoldersNeverStartsAnotherProgram() throws {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources")
    let allowed: Set = ["AppleScriptRunner.swift", "WorkspaceLauncher.swift"]
    var users: [String] = []
    for case let file as URL in FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
    where file.pathExtension == "swift" {
        let name = file.lastPathComponent == "main.swift"
            ? file.deletingLastPathComponent().lastPathComponent + "/main.swift" : file.lastPathComponent
        let code = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.hasPrefix("//") }
        if !allowed.contains(name), code.contains(where: { $0.contains("AppleScriptRunner") }) { users.append(name) }
    }
    #expect(users.isEmpty, "use FinderDirect.folders() instead: \(users)")
    let cli = try String(contentsOf: root.appendingPathComponent("PremoveCLI/CLI.swift"), encoding: .utf8)
    #expect(cli.contains("folders: { live ? FinderDirect.folders() : [:] }"))
}
