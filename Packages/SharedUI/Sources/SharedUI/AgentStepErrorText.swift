import Foundation
import VaultKit

// The filter between the text of an error of the agent and the panel and the history (docs/08, #635).

extension AgentStepDescriber {
    /// The most different words of an error text that are looked up as paths.
    static let maxCheckedWords = 600

    /// Whether the text of an error names nothing the agent may not see: no protected name in any spelling (as in
    /// `namesProtected`) and no word that is a path to a protected note, folder or the index. The text of a failed
    /// command can hold what the command printed (`cat Private.md` that failed half way), so this is the filter between
    /// that and the panel and the history. It is not a proof: a text that holds the content of a note without naming it
    /// cannot be told, which is why the text is short and why it is shown only when the call itself is open.
    ///
    /// Every word may be a path in the vault, also one without a slash or an extension: a symbolic link inside the
    /// vault (`alias`) leads to a note or a folder the agent may not see under another name. A word is unsafe when any
    /// of its `pathCandidates` is. The words are looked up once each; a text with more of them than a message of this
    /// size has is not trusted.
    static func isSafeErrorText(_ text: String, visibility: AgentStepVisibility) -> Bool {
        guard text.count <= textLimit, !namesProtected(text, visibility: visibility) else { return false }
        let words = Set(text.split(whereSeparator: \.isWhitespace).map(String.init))
        guard words.count <= maxCheckedWords else { return false }
        for word in words {
            for path in pathCandidates(of: word, root: visibility.root) {
                if case .protected = target(path: path, folder: false, visibility) { return false }
            }
        }
        return true
    }

    /// The paths a word of a text may stand for: the word as it is (also with dots at its start: `./x`, `../x`,
    /// `.hidden`), the word without the punctuation around it (at its end, on both sides, only the quotes and brackets
    /// that wrap it, and the pieces between the separators of a list), and each of these without leading `./` and `../`
    /// and without the name of the vault folder (`../Vault/x`). One rule for all of them.
    static func pathCandidates(of word: String, root: URL) -> Set<String> {
        let punctuation = CharacterSet(charactersIn: ".!?,;:()[]{}<>\"'`|&=")
        let wrapping = CharacterSet(charactersIn: "\"'`([{<")
        func trim(_ text: String, start: CharacterSet?, end: CharacterSet?) -> String {
            var scalars = Substring(text).unicodeScalars
            while let first = scalars.first, let start, start.contains(first) { scalars = scalars.dropFirst() }
            while let last = scalars.last, let end, end.contains(last) { scalars = scalars.dropLast() }
            return String(scalars)
        }
        var bases: Set<String> = [word]
        bases.insert(trim(word, start: nil, end: punctuation))
        bases.insert(trim(word, start: punctuation, end: punctuation))
        bases.insert(trim(trim(word, start: wrapping, end: nil), start: nil, end: punctuation))
        let separators = punctuation.subtracting(CharacterSet(charactersIn: "."))
        for piece in word.components(separatedBy: separators) { bases.insert(piece) }
        let vaultName = VaultPath.folded(root.standardizedFileURL.lastPathComponent)
        var result = Set<String>()
        for base in bases where !base.isEmpty {
            result.insert(base)
            var rest = Substring(base)
            while rest.hasPrefix("./") || rest.hasPrefix("../") { rest = rest.drop { $0 != "/" }.dropFirst() }
            result.insert(String(rest))
            let parts = rest.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: true)
            if parts.count == 2, VaultPath.folded(String(parts[0])) == vaultName { result.insert(String(parts[1])) }
        }
        result.remove("")
        return result
    }
}
