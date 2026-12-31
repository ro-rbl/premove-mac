import Foundation
import CoreServices
import PremoveKit

/// Finder's folders, asked by Premove itself instead of through
/// `/usr/bin/osascript` (`AppleScriptRunner`).
///
/// For the automatic save and for every scan (restore, record, verify). Twice
/// the screen froze right after an automatic save's `osascript` connected to
/// the window server, which was then stuck waiting on runningboardd, the part
/// of macOS that tracks processes. A likely trigger, not a proven one; starting
/// no program every 10 minutes takes it away. Plain Apple Events, not
/// NSAppleScript, which is not safe off the main thread. Measured off the main
/// thread with 11 windows: 16ms for the ids, 32ms for the folders.
public enum FinderDirect {
    /// Finder window id → folder; what could not be read is left out.
    public static func folders() -> [UInt32: String] {
        folders(ids: askIDs, urls: askURLs, url: askURL)
    }

    /// All windows in one question; window by window only if Finder refuses
    /// that one (an odd window it cannot answer for in bulk), for at most
    /// `budget` seconds.
    static func folders(ids: () throws -> [UInt32], urls: () throws -> [String?],
                        url: (UInt32) throws -> String?, budget: TimeInterval = 4) -> [UInt32: String] {
        let deadline = Date().addingTimeInterval(budget)
        guard let known = try? ids(), !known.isEmpty else { return [:] }
        if let all = try? urls(), let after = try? ids(),
           let paired = FinderFolders.pair(ids: known, urls: all, idsAfter: after) { return paired }
        var found: [UInt32: String] = [:]
        for id in known where Date() < deadline {
            if let one = try? url(id), let folder = FinderFolders.folder(fromURL: one) { found[id] = folder }
        }
        return found
    }

    // MARK: - The Apple Events

    private struct NoAnswer: Error {}

    private static func code(_ text: String) -> OSType { text.utf8.reduce(0) { $0 << 8 | OSType($1) } }

    private static func specifier(_ want: String, _ form: String, _ which: NSAppleEventDescriptor,
                                  of container: NSAppleEventDescriptor) throws -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode: code(want)), forKeyword: code("want"))
        record.setDescriptor(NSAppleEventDescriptor(enumCode: code(form)), forKeyword: code("form"))
        record.setDescriptor(which, forKeyword: code("seld"))
        record.setDescriptor(container, forKeyword: code("from"))
        guard let made = record.coerce(toDescriptorType: code("obj ")) else { throw NoAnswer() }
        return made
    }

    private static func property(_ name: String, of object: NSAppleEventDescriptor) throws -> NSAppleEventDescriptor {
        try specifier("prop", "prop", NSAppleEventDescriptor(typeCode: code(name)), of: object)
    }

    /// `every Finder window`.
    private static func everyWindow() throws -> NSAppleEventDescriptor {
        var all = code("all ")
        guard let every = NSAppleEventDescriptor(descriptorType: code("abso"), bytes: &all,
                                                 length: MemoryLayout<OSType>.size) else { throw NoAnswer() }
        return try specifier("brow", "indx", every, of: .null())
    }

    /// `get <object>`, 3 seconds at most. An error Finder reports comes back
    /// inside the reply, not as a thrown error.
    private static func get(_ object: NSAppleEventDescriptor) throws -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(eventClass: code("core"), eventID: code("getd"),
                                           targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: FinderFolders.bundleID),
                                           returnID: AEReturnID(kAutoGenerateReturnID),
                                           transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(object, forKeyword: code("----"))
        let reply = try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 3)
        if let error = reply.paramDescriptor(forKeyword: code("errn")), error.int32Value != 0 { throw NoAnswer() }
        guard let answer = reply.paramDescriptor(forKeyword: code("----")) else { throw NoAnswer() }
        return answer
    }

    private static func items(_ list: NSAppleEventDescriptor) -> [NSAppleEventDescriptor?] {
        list.numberOfItems == 0 ? [] : (1...list.numberOfItems).map { list.atIndex($0) }
    }

    private static func askIDs() throws -> [UInt32] {
        try items(get(property("ID  ", of: everyWindow()))).map { UInt32(bitPattern: $0?.int32Value ?? 0) }
    }

    private static func askURLs() throws -> [String?] {
        try items(get(property("pURL", of: property("fvtg", of: everyWindow())))).map { $0?.stringValue }
    }

    private static func askURL(_ id: UInt32) throws -> String? {
        let window = try specifier("brow", "ID  ", NSAppleEventDescriptor(int32: Int32(bitPattern: id)), of: .null())
        return try get(property("pURL", of: property("fvtg", of: window))).stringValue
    }
}
