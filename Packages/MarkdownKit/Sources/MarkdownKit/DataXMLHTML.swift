import Foundation

/// The preview of an XML file (docs/04, #832): its source with the indentation of the file, colored with the colors
/// of the theme. The page of the preview colors no code blocks, so this is HTML of its own, like the tree of JSON.
/// It is a `<pre>` (an HTML block that the Markdown parser ends only at `</pre>`, so an empty line of the file does not
/// end it), without `data-fence`: its first line of code is the first line of the file, and Option-click and the
/// scrolling find the lines of the file in it. Its `data-line` is the line of the preview the first line of the file stands on.
public enum DataXMLHTML {
    /// The HTML block of `source`; `lineCount` lines of the file for Option-click and the scrolling that follows the
    /// editor. `firstLine` is the line of the preview its first line stands on (a strip in front of it takes lines).
    public static func source(_ source: String, lineCount: Int, firstLine: Int) -> String {
        let scalars = Array(source.unicodeScalars)
        var output = ""
        var index = 0
        var plain = ""

        func flushPlain() {
            if !plain.isEmpty { output += escape(plain) }
            plain = ""
        }
        func emit(_ text: String, style: String) {
            flushPlain()
            output += "<span style=\"\(style)\">\(escape(text))</span>"
        }
        func take(until terminator: String, from start: Int) -> Int {
            let end = Array(terminator.unicodeScalars)
            var i = start
            while i < scalars.count {
                if scalars[i] == end[0], i + end.count <= scalars.count, Array(scalars[i..<(i + end.count)]) == end {
                    return i + end.count
                }
                i += 1
            }
            return scalars.count
        }
        func text(_ from: Int, _ to: Int) -> String {
            var view = String.UnicodeScalarView()
            view.append(contentsOf: scalars[from..<to])
            return String(view)
        }

        while index < scalars.count {
            guard scalars[index] == "<" else {
                plain.unicodeScalars.append(scalars[index])
                index += 1
                continue
            }
            let rest = text(index, min(index + 9, scalars.count))
            if rest.hasPrefix("<!--") {
                let end = take(until: "-->", from: index + 4)
                emit(text(index, end), style: muted)
                index = end
            } else if rest.hasPrefix("<![CDATA[") {
                let end = take(until: "]]>", from: index + 9)
                emit(text(index, end), style: muted)
                index = end
            } else if rest.hasPrefix("<?") {
                let end = take(until: "?>", from: index + 2)
                emit(text(index, end), style: muted)
                index = end
            } else if rest.hasPrefix("<!") {
                let end = take(until: ">", from: index + 2)
                emit(text(index, end), style: muted)
                index = end
            } else {
                index = tag(at: index, scalars, emit: emit)
            }
        }
        flushPlain()
        let lines = "data-line=\"\(firstLine)\" data-line-end=\"\(firstLine + max(lineCount, 1))\""
        return "<pre class=\"n62-data-xml\" \(lines) style=\"\(rootStyle)\"><code>\(output)</code></pre>"
    }

    /// A start, end or empty tag from `start`; returns the index after it. Quoted values may hold `>`.
    private static func tag(
        at start: Int, _ scalars: [Unicode.Scalar], emit: (String, String) -> Void
    ) -> Int {
        var i = start + 1
        func piece(_ from: Int, _ to: Int) -> String {
            var view = String.UnicodeScalarView()
            view.append(contentsOf: scalars[from..<to])
            return String(view)
        }
        if i < scalars.count, scalars[i] == "/" { i += 1 }
        while i < scalars.count, !isNameEnd(scalars[i]) { i += 1 }
        emit(piece(start, i), tagStyle)
        while i < scalars.count {
            let scalar = scalars[i]
            if scalar == ">" || (scalar == "/" && i + 1 < scalars.count && scalars[i + 1] == ">") {
                let end = scalar == ">" ? i + 1 : i + 2
                emit(piece(i, end), tagStyle)
                return end
            }
            if scalar == "\"" || scalar == "'" {
                var end = i + 1
                while end < scalars.count, scalars[end] != scalar { end += 1 }
                end = min(end + 1, scalars.count)
                emit(piece(i, end), valueStyle)
                i = end
            } else if scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r" || scalar == "=" {
                var end = i
                while end < scalars.count, " \t\n\r=".unicodeScalars.contains(scalars[end]) { end += 1 }
                emit(piece(i, end), plainStyle)
                i = end
            } else {
                var end = i
                while end < scalars.count, !isNameEnd(scalars[end]), scalars[end] != "=" { end += 1 }
                end = max(end, i + 1)
                emit(piece(i, end), attributeStyle)
                i = end
            }
        }
        return i
    }

    private static func isNameEnd(_ scalar: Unicode.Scalar) -> Bool {
        scalar == ">" || scalar == "/" || scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r"
            || scalar == "\"" || scalar == "'"
    }

    private static func escape(_ text: String) -> String {
        var output = ""
        for character in text.unicodeScalars {
            switch character {
            case "&": output += "&amp;"
            case "<": output += "&lt;"
            case ">": output += "&gt;"
            case "\r": break
            // the separators that a browser breaks a line at (#876): shown as a mark, as in the source of JSON
            case "\u{2028}", "\u{2029}", "\u{85}": output += "⏎"
            default: output.unicodeScalars.append(character)
            }
        }
        return output
    }

    private static let rootStyle =
        "font-family:var(--n62-mono);font-size:0.9em;line-height:1.55;overflow-x:auto;tab-size:4;margin:0;"
    private static let muted = "color:var(--n62-text-muted);"
    private static let tagStyle = "color:var(--n62-accent);font-weight:600;"
    private static let attributeStyle = "color:var(--n62-text);"
    private static let valueStyle = "color:var(--n62-danger);"
    private static let plainStyle = ""
}
