import Foundation

/// A line of a text with its terminator, which is `\n`, `\r\n`, `\r` or empty for a last line without one.
struct TextLine: Equatable {
    var content: String
    var ending: String
}

enum TextLines {
    /// Splits like MarkdownKit and TasksKit do: a final terminator does not start another line. Works on unicode
    /// scalars because `"\r\n"` is one `Character`.
    static func split(_ text: String) -> [TextLine] {
        var lines: [TextLine] = []
        var current = String.UnicodeScalarView()
        var iterator = text.unicodeScalars.makeIterator()
        var pending = iterator.next()
        while let scalar = pending {
            pending = iterator.next()
            if scalar == "\n" {
                lines.append(TextLine(content: String(current), ending: "\n"))
                current = String.UnicodeScalarView()
            } else if scalar == "\r" {
                if pending == "\n" {
                    pending = iterator.next()
                    lines.append(TextLine(content: String(current), ending: "\r\n"))
                } else {
                    lines.append(TextLine(content: String(current), ending: "\r"))
                }
                current = String.UnicodeScalarView()
            } else {
                current.append(scalar)
            }
        }
        if !current.isEmpty { lines.append(TextLine(content: String(current), ending: "")) }
        return lines
    }

    static func join(_ lines: [TextLine]) -> String {
        var result = ""
        for line in lines {
            result += line.content
            result += line.ending
        }
        return result
    }
}
