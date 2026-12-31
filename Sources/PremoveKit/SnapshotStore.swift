import Foundation

public enum StoreError: Error, Equatable, CustomStringConvertible {
    case notFound(String)
    case unsupportedSchema(found: Int, supported: Int)
    case slugCollision(name: String, existing: String, file: String)
    case unnameable(String)

    public var description: String {
        switch self {
        case .notFound(let name):
            return "No profile named '\(name)'."
        case .unsupportedSchema(let found, let supported):
            return "Profile uses schema version \(found); this build supports \(supported). Upgrade Premove."
        case .unnameable(let name):
            return "'\(name)' contains no letters or digits, so it has no filename. Choose a name with at least one letter or digit."
        case .slugCollision(let name, let existing, let file):
            return "'\(name)' and the existing profile '\(existing)' both map to \(file). "
                 + "Rename one — saving would have replaced a different profile."
        }
    }
}

/// One profile per file under `profiles/`, plus a single undo buffer.
public struct SnapshotStore: Sendable {
    public let root: URL

    /// A profile that exists on disk but cannot be read back.
    public struct UnreadableProfile: Equatable, Sendable {
        public var file: String
        public var reason: String
    }

    public struct Listing: Equatable, Sendable {
        public var names: [String]
        public var unreadable: [UnreadableProfile]
    }

    public static var defaultRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Premove")
    }

    public init(root: URL = SnapshotStore.defaultRoot) { self.root = root }

    private var profilesDirectory: URL { root.appendingPathComponent("profiles") }
    private var undoURL: URL { root.appendingPathComponent("undo.json") }

    public static func slug(_ name: String) -> String {
        let lowered = name.lowercased()
        let mapped = lowered.map { character -> Character in
            character.isLetter || character.isNumber ? character : "-"
        }
        let parts = String(mapped).split(separator: "-", omittingEmptySubsequences: true)
        return parts.joined(separator: "-")
    }

    private func write(_ profile: Profile, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        // Atomic: a profile half-written by an interrupted save is worse than
        // no save at all, because it looks like a profile until it is read.
        try encoder.encode(profile).write(to: url, options: .atomic)
    }

    private func read(_ url: URL, name: String) throws -> Profile {
        guard FileManager.default.fileExists(atPath: url.path) else { throw StoreError.notFound(name) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(Profile.self, from: Data(contentsOf: url))
        } catch let error as ProfileDecodingError {
            // Profile's own decoder refuses an unrecognised schema version, so
            // it throws before any store-level check could run. Translate it
            // into the store's vocabulary rather than leaking the model's.
            switch error {
            case .unsupportedSchemaVersion(let found, let supported):
                throw StoreError.unsupportedSchema(found: found, supported: supported)
            }
        }
    }

    public func save(_ profile: Profile) throws {
        // A name of pure punctuation slugs to "", giving the path ".json" — a
        // dotfile whose pathExtension is "" rather than "json", so listDetailed
        // filters it out before even trying to read it. The save would report
        // success and the profile would be permanently invisible, not even
        // appearing in `unreadable`. Refuse the name instead.
        let slug = Self.slug(profile.name)
        guard !slug.isEmpty else { throw StoreError.unnameable(profile.name) }
        let url = profilesDirectory.appendingPathComponent("\(slug).json")
        // Distinct names can slug identically ("Work / Home" and "Work Home"),
        // and writing anyway would silently replace a profile the user never
        // asked to touch. Overwriting the SAME profile is the normal re-record
        // path and stays allowed.
        if FileManager.default.fileExists(atPath: url.path) {
            // Fail CLOSED. `try?` here would mean that a file we cannot decode
            // — a future schema after a downgrade, a truncated write, plain
            // corruption — silently fails the collision check and gets
            // overwritten. An unreadable file is the case where we know least
            // about what we are about to destroy, so it is exactly the case
            // that must not fall through to a write.
            let existing = try? read(url, name: profile.name)
            if existing == nil || existing!.name != profile.name {
                throw StoreError.slugCollision(name: profile.name,
                                               existing: existing?.name ?? "an unreadable profile",
                                               file: url.lastPathComponent)
            }
        }
        try write(profile, to: url)
    }

    public func load(name: String) throws -> Profile {
        try read(profilesDirectory.appendingPathComponent("\(Self.slug(name)).json"), name: name)
    }

    public func list() throws -> [String] { try listDetailed().names }

    /// Moves a saved layout to the Trash — recoverable, never destroyed — and
    /// returns where it went. The file is read first so a slug that happens to
    /// match a DIFFERENT layout's name ("Work / Home" vs "Work Home") is not
    /// the one thrown away.
    @discardableResult
    public func delete(name: String) throws -> URL {
        let url = profilesDirectory.appendingPathComponent("\(Self.slug(name)).json")
        let existing = try read(url, name: name)
        guard existing.name == name else { throw StoreError.notFound(name) }
        var trashed: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
        return (trashed as URL?) ?? url
    }

    /// Names of readable profiles, plus the files that could not be read.
    ///
    /// A `try?` and `compactMap` here would make an unreadable profile simply
    /// vanish from `premove list` — the user would see a shorter list and no
    /// reason why, which is the failure mode this project exists to avoid. One
    /// bad file must not break listing either, so it is reported alongside
    /// rather than thrown.
    public func listDetailed() throws -> Listing {
        guard let contents = try? FileManager.default.contentsOfDirectory(at: profilesDirectory,
                                                                          includingPropertiesForKeys: nil)
        else { return Listing(names: [], unreadable: []) }

        var names: [String] = []
        var unreadable: [UnreadableProfile] = []
        for url in contents where url.pathExtension == "json" {
            do {
                names.append(try read(url, name: url.lastPathComponent).name)
            } catch {
                unreadable.append(UnreadableProfile(file: url.lastPathComponent,
                                                    reason: "\(error)"))
            }
        }
        return Listing(names: names.sorted(), unreadable: unreadable.sorted { $0.file < $1.file })
    }

    public func saveUndo(_ profile: Profile) throws { try write(profile, to: undoURL) }

    /// The layout Tidy sends windows home to. A plain file
    /// next to the layouts, so the CLI and the menu bar app share it.
    private var tidyHomeURL: URL { root.appendingPathComponent("tidy-home.txt") }

    public func loadTidyHome() -> String? {
        guard let text = try? String(contentsOf: tidyHomeURL, encoding: .utf8) else { return nil }
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// nil forgets the home layout.
    public func saveTidyHome(_ name: String?) throws {
        guard let name else {
            if FileManager.default.fileExists(atPath: tidyHomeURL.path) { try FileManager.default.removeItem(at: tidyHomeURL) }
            return
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data((name + "\n").utf8).write(to: tidyHomeURL, options: .atomic)
    }

    public func loadUndo() throws -> Profile { try read(undoURL, name: "undo") }
}
