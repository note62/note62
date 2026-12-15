/// The source of the destination of a Markdown link, read as the renderer reads it.
public enum MarkdownDestination {
    /// The length (UTF-16 units) of the path at the start of `source`, the destination as written: the renderer
    /// decodes backslash escapes and character references first and then splits at the first `#`, so a `#` inside a
    /// reference (`&#38;`) is part of the path, and the path ends where the text that decodes to the first `#`
    /// starts (`#`, `\#`, `&#35;`, `&num;`).
    public static func pathLength(in source: String) -> Int {
        let scalars = Array(source.unicodeScalars)
        var offset = 0
        var i = 0
        while i < scalars.count {
            let produced: String
            let next: Int
            if scalars[i] == "\\", i + 1 < scalars.count, isASCIIPunctuation(scalars[i + 1]) {
                produced = String(Character(scalars[i + 1]))
                next = i + 2
            } else if scalars[i] == "&", let reference = LinkParsing.characterReference(in: scalars[...], at: i) {
                produced = reference.text
                next = reference.end
            } else {
                produced = String(Character(scalars[i]))
                next = i + 1
            }
            if produced.contains("#") { return offset }
            offset += scalars[i..<next].reduce(0) { $0 + $1.utf16.count }
            i = next
        }
        return offset
    }
}
