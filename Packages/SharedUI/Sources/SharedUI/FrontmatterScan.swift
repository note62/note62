import Foundation

/// What a line of a frontmatter is, as far as a line-by-line editor needs to know: whether it starts inside a
/// scalar that began on an earlier line (quoted over several lines, or a block scalar) and the comment that ends
/// it. One pass over all lines, because a line alone cannot tell (`? x` or `# x` can be text of a scalar).
struct FrontmatterLineScan: Equatable {
    /// The line continues a quoted or block scalar: nothing in it is a key, a complex key indicator or a comment.
    var startsInsideScalar = false
    /// The comment that ends the line (the blanks before the `#` included, the terminator not).
    var comment: String?
}

enum FrontmatterScanner {
    /// The scan of `range` (line numbers into `lines`); lines outside it have the default. `nil` when the scanner
    /// cannot be sure (a quote still open at the end), which the caller treats as "do not edit".
    static func scan(_ lines: [String], range: Range<Int>) -> [FrontmatterLineScan]? {
        var result = Array(repeating: FrontmatterLineScan(), count: lines.count)
        var quote: Character?
        var blockParent: Int?
        for index in range where index < lines.count {
            let chars = Array(lines[index].trimmingCharacters(in: .newlines))
            if let parent = blockParent {
                let blank = chars.allSatisfy { $0 == " " || $0 == "\t" }
                if blank || indent(of: chars) > parent {
                    result[index].startsInsideScalar = true
                    continue
                }
                blockParent = nil
            }
            if quote != nil { result[index].startsInsideScalar = true }
            let commentStart = scanLine(chars, quote: &quote)
            if let start = commentStart {
                var from = start
                while from > 0, chars[from - 1] == " " || chars[from - 1] == "\t" { from -= 1 }
                if from > 0 { result[index].comment = String(chars[from...]) }
            }
            if quote == nil, isBlockScalarHeader(chars[..<(commentStart ?? chars.count)]) {
                blockParent = keyIndent(of: chars)
            }
        }
        return quote == nil ? result : nil
    }

    /// Walks one line; `quote` is the quote that is open at its start and at its end. Returns where the comment
    /// starts. A quote opens only where a value (or a key) begins, so `it's` and `rock 'n' roll` do not open one;
    /// `''` is a literal apostrophe in single quotes, `\` escapes in double quotes.
    private static func scanLine(_ chars: [Character], quote: inout Character?) -> Int? {
        var previous: Character = " "
        var lastSignificant: Character?
        var escaped = false
        var index = 0
        while index < chars.count {
            let character = chars[index]
            if let open = quote {
                if open == "\"" {
                    if escaped {
                        escaped = false
                    } else if character == "\\" {
                        escaped = true
                    } else if character == "\"" {
                        quote = nil
                    }
                } else if character == "'" {
                    if index + 1 < chars.count, chars[index + 1] == "'" {
                        index += 1
                    } else {
                        quote = nil
                    }
                }
            } else if character == "\"" || character == "'", opensValue(previous: previous, last: lastSignificant) {
                quote = character
            } else if character == "#", previous == " " || previous == "\t" {
                return index
            }
            if character != " " && character != "\t" { lastSignificant = character }
            previous = chars[index]
            index += 1
        }
        return nil
    }

    private static func opensValue(previous: Character, last: Character?) -> Bool {
        guard let last else { return true }
        guard ":-[{,?".contains(last) else { return false }
        return previous == " " || previous == "\t" || "[{,".contains(previous)
    }

    /// `key: |`, `- >-`, `key: !!str &a |2`: the last word is a block scalar indicator after a key colon, a
    /// sequence dash, a tag or an anchor.
    private static func isBlockScalarHeader(_ code: ArraySlice<Character>) -> Bool {
        let words = String(code).split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard words.count >= 2, let last = words.last, last.first == "|" || last.first == ">" else { return false }
        guard last.dropFirst().allSatisfy({ "+-0123456789".contains($0) }) else { return false }
        let before = words[words.count - 2]
        return before.hasSuffix(":") || before == "-" || before.hasPrefix("!") || before.hasPrefix("&")
    }

    private static func indent(of chars: [Character]) -> Int { chars.prefix { $0 == " " }.count }

    /// The column of the key on a line, after any `- ` of sequence entries.
    private static func keyIndent(of chars: [Character]) -> Int {
        var column = indent(of: chars)
        while column + 1 < chars.count, chars[column] == "-", chars[column + 1] == " " {
            column += 2
            while column < chars.count, chars[column] == " " { column += 1 }
        }
        return column
    }
}
