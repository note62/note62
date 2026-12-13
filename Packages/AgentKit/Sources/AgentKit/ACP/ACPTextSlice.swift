import Foundation

/// The part of a text that `fs/read_text_file` asks for with `line` and `limit`.
enum ACPTextSlice {
    /// The lines from `startLine` (1-based), at most `limit` of them. The slice has "\n" line ends.
    static func lines(of text: String, from startLine: Int?, limit: Int?) -> String {
        // Swift reads "\r\n" as one character, so a plain split on "\n" would not see the lines of a CRLF note.
        var lines = text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
        let endsWithNewline = lines.last == ""
        if endsWithNewline { lines.removeLast() }
        let from = min((startLine ?? 1) - 1, lines.count)
        let to = limit.map { from + min($0, lines.count - from) } ?? lines.count
        let slice = lines[from..<to]
        var content = slice.joined(separator: "\n")
        if !slice.isEmpty, endsWithNewline || to < lines.count { content += "\n" }
        return content
    }
}
