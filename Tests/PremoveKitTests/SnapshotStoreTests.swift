import Testing
import Foundation
@testable import PremoveKit

private func temporaryRoot() -> URL {
    let url = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("premove-tests-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func sampleProfile(_ name: String) -> Profile {
    Profile(name: name, displayFingerprint: DisplayFingerprint(displays: []), windows: [])
}

/// Rewrites one top-level key in a stored profile, parsing the JSON rather
/// than string-replacing it. A literal replace of `"schemaVersion":1` silently
/// matches nothing against pretty-printed output (`"schemaVersion" : 1`), and
/// the test would then pass because the file was never tampered with.
private func rewrite(_ url: URL, key: String, to value: Any) throws {
    var object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    object[key] = value
    try JSONSerialization.data(withJSONObject: object).write(to: url, options: .atomic)
}

@Test func slugIsFilesystemSafe() {
    #expect(SnapshotStore.slug("Work / Home!") == "work-home")
    #expect(SnapshotStore.slug("Work Focus") == "work-focus")
}

@Test func saveThenLoadRoundTrips() throws {
    let store = SnapshotStore(root: temporaryRoot())
    try store.save(sampleProfile("Work"))
    #expect(try store.load(name: "Work").name == "Work")
}

@Test func listReturnsSavedProfileNamesSorted() throws {
    let store = SnapshotStore(root: temporaryRoot())
    try store.save(sampleProfile("Zed"))
    try store.save(sampleProfile("Alpha"))
    #expect(try store.list() == ["Alpha", "Zed"])
}

@Test func loadingAnUnknownProfileThrows() {
    let store = SnapshotStore(root: temporaryRoot())
    #expect(throws: StoreError.self) { try store.load(name: "Nope") }
}

@Test func futureSchemaVersionIsRejectedRatherThanMisread() throws {
    let root = temporaryRoot()
    let store = SnapshotStore(root: root)
    try store.save(sampleProfile("Work"))
    try rewrite(root.appendingPathComponent("profiles/work.json"), key: "schemaVersion", to: 99)

    // The tamper must actually have landed, or this test proves nothing.
    let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("profiles/work.json"))) as! [String: Any]
    #expect(raw["schemaVersion"] as? Int == 99)

    #expect(throws: StoreError.unsupportedSchema(found: 99, supported: currentSchemaVersion)) {
        try store.load(name: "Work")
    }
}

@Test func undoBufferIsSeparateFromNamedProfiles() throws {
    let store = SnapshotStore(root: temporaryRoot())
    try store.saveUndo(sampleProfile("pre-restore"))
    #expect(try store.loadUndo().name == "pre-restore")
    #expect(try store.list().isEmpty)
}

@Test func anUnreadableProfileIsReportedNotSilentlyDropped() throws {
    let root = temporaryRoot()
    let store = SnapshotStore(root: root)
    try store.save(sampleProfile("Good"))
    try store.save(sampleProfile("Bad"))
    try rewrite(root.appendingPathComponent("profiles/bad.json"), key: "schemaVersion", to: 99)

    // list() still answers with what it can read...
    #expect(try store.list() == ["Good"])
    // ...but the file that could not be read is surfaced, not swallowed.
    let listing = try store.listDetailed()
    #expect(listing.names == ["Good"])
    #expect(listing.unreadable.map(\.file) == ["bad.json"])
}

@Test func savingOverADifferentProfileWithTheSameSlugIsRefused() throws {
    let store = SnapshotStore(root: temporaryRoot())
    try store.save(sampleProfile("Work / Home"))
    // "Work Home" slugs identically and would silently overwrite the other.
    #expect(throws: StoreError.self) { try store.save(sampleProfile("Work Home")) }
    // Re-saving the same profile name must still work.
    #expect(throws: Never.self) { try store.save(sampleProfile("Work / Home")) }
}

// MARK: - Names and files that must not be lost

@Test func aNameWithNoLettersOrDigitsIsRefusedNotSavedInvisibly() throws {
    let store = SnapshotStore(root: temporaryRoot())
    // "!!!" slugs to "", giving the path ".json" -- a dotfile whose
    // pathExtension is "" rather than "json", so listDetailed filters it out
    // before reading it. The save would report success and the profile would
    // be permanently invisible, not even listed as unreadable.
    #expect(throws: StoreError.unnameable("!!!")) { try store.save(sampleProfile("!!!")) }
    #expect(try store.list().isEmpty)
    #expect(try store.listDetailed().unreadable.isEmpty)
}

@Test func savingOverAnUnreadableProfileFailsClosed() throws {
    let root = temporaryRoot()
    let store = SnapshotStore(root: root)
    try store.save(sampleProfile("Work"))
    // Make the stored profile undecodable, as a downgrade or a truncated
    // write would. The collision check must NOT silently fall through to a
    // write -- an unreadable file is the case where we know least about what
    // we would be destroying.
    try rewrite(root.appendingPathComponent("profiles/work.json"), key: "schemaVersion", to: 99)
    #expect(throws: StoreError.self) { try store.save(sampleProfile("Work")) }
}

@Test func deletingALayoutMovesItToTheTrashAndOutOfTheList() throws {
    let store = SnapshotStore(root: temporaryRoot())
    try store.save(sampleProfile("Work"))
    try store.save(sampleProfile("Home"))
    let trashed = try store.delete(name: "Work")
    defer { try? FileManager.default.removeItem(at: trashed) }   // tidy the test's own trash entry
    #expect(try store.list() == ["Home"])
    #expect(FileManager.default.fileExists(atPath: trashed.path))   // recoverable, not destroyed
}

@Test func deletingALayoutThatDoesNotExistSaysSo() {
    let store = SnapshotStore(root: temporaryRoot())
    #expect(throws: StoreError.self) { _ = try store.delete(name: "nope") }
}
