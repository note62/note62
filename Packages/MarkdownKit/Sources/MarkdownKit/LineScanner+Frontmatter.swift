import Foundation

/// The frontmatter of a note: the lines between the `---` on the first line and the closing `---` or `...`.
extension LineScanner {
    mutating func frontmatterLine(from bom: Int) -> Bool {
        if state.frontmatter {
            out.kind = .frontmatter
            if isFrontmatterBoundary(closing: true) {
                state.frontmatter = false
                state.paragraph = false
                out.tokens.append(RawToken(kind: .frontmatterDelimiter, lo: 0, hi: s.count))
            } else if let colon = frontmatterKeyEnd() {
                out.tokens.append(RawToken(kind: .frontmatterKey, lo: 0, hi: colon))
            }
            out.tokens.insert(RawToken(kind: .frontmatter, lo: 0, hi: toLineEnd), at: 0)
            return true
        }
        if number == 0, !overrides.noFrontmatter, isFrontmatterBoundary(closing: false, from: bom) {
            state.frontmatter = true
            out.kind = .frontmatter
            out.tokens = [
                RawToken(kind: .frontmatter, lo: 0, hi: toLineEnd),
                RawToken(kind: .frontmatterDelimiter, lo: bom, hi: s.count),
            ]
            return true
        }
        return false
    }

    /// `---` (opening), or `---` / `...` (closing), with only spaces after it.
    func isFrontmatterBoundary(closing: Bool, from: Int = 0) -> Bool {
        guard s.count >= from + 3 else { return false }
        let head = s[from]
        let ok = head == "-" || (closing && head == ".")
        return ok && s[from + 1] == head && s[from + 2] == head && s[(from + 3)...].allSatisfy(isSpace)
    }

    /// End of a `key:` at the start of a frontmatter line (the key is a plain word).
    func frontmatterKeyEnd() -> Int? {
        var i = 0
        while i < s.count, s[i].properties.isAlphabetic || isASCIIDigit(s[i]) || s[i] == "_" || s[i] == "-" { i += 1 }
        guard i > 0, i < s.count, s[i] == ":", i + 1 == s.count || isSpace(s[i + 1]) else { return nil }
        return i + 1
    }
}
