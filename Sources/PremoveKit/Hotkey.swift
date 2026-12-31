/// A global keyboard shortcut, stored on a profile.
///
/// Pure and Carbon-free: `PremoveSystem` translates this into the Carbon
/// modifier mask at registration time. Keeping the translation out here means
/// the rules worth arguing about — what counts as a valid global chord, how it
/// reads in a menu, how it serialises — are testable without a window server.
public struct Hotkey: Codable, Equatable, Sendable {

    public enum Modifier: String, Codable, Sendable, CaseIterable {
        case control, option, shift, command
    }

    /// Virtual key code (`kVK_*`). Stored raw because it is the only stable
    /// identifier: the CHARACTER a key produces depends on the active keyboard
    /// layout, so storing "P" would move the shortcut to a different physical
    /// key when the layout changes.
    public var keyCode: UInt32

    /// Always in `Modifier.allCases` order, deduplicated.
    ///
    /// Canonical rather than a `Set` on purpose. A `Set` serialises in whatever
    /// order it iterates, so re-saving an unchanged profile would rewrite the
    /// file and every hand diff would be noise — the same non-determinism this
    /// project already had to remove from the planner and the stray list.
    public private(set) var modifiers: [Modifier]

    public init(keyCode: UInt32, modifiers: [Modifier]) {
        self.keyCode = keyCode
        self.modifiers = Modifier.allCases.filter(modifiers.contains)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let code = try container.decode(UInt32.self, forKey: .keyCode)
        let stored = try container.decode([Modifier].self, forKey: .modifiers)
        // Normalised on the way in as well as the way out: a profile hand-edited
        // into a different order must not compare unequal to the same chord.
        self.init(keyCode: code, modifiers: stored)
    }

    /// A global chord must hold down something the system does not hand out
    /// freely. Registering a bare key takes it away from every app on the
    /// machine — typing "p" would restore a layout — and shift alone is just a
    /// capital letter, the same theft one step less obvious.
    public var isValid: Bool {
        modifiers.contains(.control) || modifiers.contains(.option) || modifiers.contains(.command)
    }

    /// `⌃⌥⇧⌘P` — the order every Mac menu uses.
    public var displayString: String {
        let symbols: [Modifier: String] = [.control: "⌃", .option: "⌥", .shift: "⇧", .command: "⌘"]
        return modifiers.compactMap { symbols[$0] }.joined() + Self.keyName(keyCode)
    }

    /// Names the common keys and refuses to guess at the rest. A wrong letter in
    /// a menu is worse than an ugly one: the user presses what it names and
    /// nothing happens.
    static func keyName(_ code: UInt32) -> String {
        if let name = keyNames[code] { return name }
        return "key\(code)"
    }

    private static let keyNames: [UInt32: String] = [
        0: "A", 11: "B", 8: "C", 2: "D", 14: "E", 3: "F", 5: "G", 4: "H", 34: "I",
        38: "J", 40: "K", 37: "L", 46: "M", 45: "N", 31: "O", 35: "P", 12: "Q",
        15: "R", 1: "S", 17: "T", 32: "U", 9: "V", 13: "W", 7: "X", 16: "Y", 6: "Z",
        29: "0", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7",
        28: "8", 25: "9",
        49: "Space", 36: "Return", 53: "Escape", 48: "Tab", 51: "Delete",
        123: "←", 124: "→", 125: "↓", 126: "↑",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
        98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
    ]
}

public enum HotkeyAssignment {
    /// The name of the profile already holding `hotkey`, if any other does.
    ///
    /// The window server gives a chord to whoever registered it first, so a
    /// duplicate does not error — the second profile simply never fires. That
    /// silence is the reason this check exists.
    public static func conflict(of hotkey: Hotkey,
                                assignedTo name: String,
                                existing: [String: Hotkey]) -> String? {
        existing.first { $0.key != name && $0.value == hotkey }?.key
    }
}
