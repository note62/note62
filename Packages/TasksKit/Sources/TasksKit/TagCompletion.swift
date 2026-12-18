import Foundation

/// Completion of a tag typed after `#` at the end of the quick task line (docs/07, "Rychlé zadání"). A pure
/// function of the text and the tags of the vault, so it is tested without windows.
public enum TagCompletion {
    /// The tag being typed at the end of `text` (without `#`), or `nil` when the last word is not one.
    public static func query(in text: String) -> String? {
        guard let space = text.lastIndex(where: \.isWhitespace) else { return query(word: Substring(text)) }
        return query(word: text[text.index(after: space)...])
    }

    private static func query(word: Substring) -> String? {
        guard word.first == "#" else { return nil }
        let name = word.dropFirst()
        guard name.allSatisfy({ $0.isLetter || $0.isNumber || "-_/".contains($0) }) else { return nil }
        return String(name)
    }

    /// Tags of the vault that start with what is typed (any case, accents ignored), in the order given (the most
    /// used first). A tag the line has already and a tag typed in full are left out; at most `limit`.
    public static func suggestions(for text: String, known: [String], limit: Int = 5) -> [String] {
        guard let typed = query(in: text) else { return [] }
        let wanted = fold(typed)
        let typedKey = TagKey.of(typed)
        // The tag being typed is not yet a tag of the line for the grammar only when it is empty.
        let present = Set(QuickTaskDraft(text: text).tags.map(TagKey.of)).subtracting([typedKey])
        var seen = Set<String>()
        var result: [String] = []
        for name in known {
            let key = TagKey.of(name)
            guard key != typedKey, !present.contains(key), fold(name).hasPrefix(wanted), isTag(name),
                seen.insert(key).inserted
            else { continue }
            result.append(name)
            if result.count == limit { break }
        }
        return result
    }

    /// The text with the tag being typed replaced by `#name `; unchanged when no tag is being typed.
    public static func completing(_ text: String, with name: String) -> String {
        guard let typed = query(in: text) else { return text }
        return String(text.dropLast(typed.count + 1)) + "#" + name + " "
    }

    /// Whether the task grammar reads the whole name as one tag (`project.v2` is read as `project`, so the task
    /// would get another tag than the one chosen).
    private static func isTag(_ name: String) -> Bool {
        QuickTaskDraft(text: "x #" + name).tags.map(TagKey.of) == [TagKey.of(name)]
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }
}
