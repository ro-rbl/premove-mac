import Foundation

/// Window titles are the strongest matching signal available, and also the
/// noisiest: the same window comes back with a different unread count, a
/// dirty marker, or a differently-punctuated app suffix. Normalising strips
/// the parts that change between sessions so the parts that identify the
/// window can be compared.
public enum TitleNormalizer {

    /// Lowercased, whitespace-collapsed title with the noise that changes
    /// between sessions removed: unread counts, dirty markers, app-name suffix.
    public static func normalize(_ title: String, appName: String) -> String {
        var text = title

        // Leading unread counts: "(3) Inbox"
        if let range = text.range(of: #"^\(\d+\)\s*"#, options: .regularExpression) {
            text.removeSubrange(range)
        }

        // Leading dirty markers used by editors.
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "•●* "))

        // Trailing " (Edited)" / " — Edited".
        //
        // A real delimiter is required — either parentheses or a dash. With an
        // optional one this would match a title that merely ENDS in the word:
        // "Weekly Report Edited" would become "weekly report", silently
        // demoting an exact match to a fallback tier.
        if let range = text.range(of: #"\s*(?:\(\s*Edited\s*\)|[—–-]\s*Edited)$"#,
                                  options: [.regularExpression, .caseInsensitive]) {
            text.removeSubrange(range)
        }

        // Trailing app-name suffix: " — AppName" or " - AppName"
        for separator in [" — ", " – ", " - "] {
            let suffix = separator + appName
            if text.hasSuffix(suffix) {
                text.removeLast(suffix.count)
                break
            }
        }

        let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.lowercased()
    }

    static func tokens(_ normalized: String) -> Set<String> {
        Set(normalized.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
    }
}
