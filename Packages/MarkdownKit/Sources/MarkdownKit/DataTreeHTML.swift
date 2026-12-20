import Foundation

/// The texts of the tree of a data file that the host localizes.
public struct DataTreeLabels: Sendable {
    /// "Error on line N: reason".
    public var syntaxError: @Sendable (_ error: DataSyntaxError) -> String
    /// "… and N more" for the items that are not shown.
    public var more: @Sendable (_ count: Int) -> String
    /// The heading of the n-th document of a YAML file (from 1).
    public var document: @Sendable (_ number: Int) -> String

    public init(
        syntaxError: @escaping @Sendable (DataSyntaxError) -> String, more: @escaping @Sendable (Int) -> String,
        document: @escaping @Sendable (Int) -> String
    ) {
        self.syntaxError = syntaxError
        self.more = more
        self.document = document
    }
}

/// The preview of a JSON or YAML file as a collapsible, colored tree (docs/04, #832): HTML of `<details>` that the
/// page of the preview keeps (it sanitizes, but leaves these tags and the colors of the theme). The page needs no
/// script: a click on a row folds or unfolds it. Big files are cut: only the first levels are open, a container
/// shows its first items, and the whole tree has a limit of rows.
public enum DataTreeHTML {
    /// The largest text that is turned into a tree (5 MiB: about 0.1 s to read, see docs/05); a bigger file is shown as source.
    public static let maxBytes = 5 * 1024 * 1024
    /// The items of one container that are shown (a guard only: an ordinary container shows all of its items).
    static let maxItems = 5000
    /// The rows of the whole tree, folded containers included (a guard against a huge file; a file of a few
    /// hundred KB fits).
    static let maxRows = 40000
    /// The characters of a string that are shown on its row; a longer string unfolds on a click to its full text.
    static let maxText = 240
    /// The characters of a string that its unfolded text holds.
    static let maxFullText = 100_000
    /// The characters of the full text of all long strings of one file (a YAML alias to a long string would repeat it
    /// at every use); above it a long string is only cut on its row.
    static let maxExpandedText = 2_000_000
    /// The container levels that start open.
    static let openLevels = 2

    /// The HTML block of a tree (one block, no blank line in it, so a Markdown parser keeps it whole). `lines` are the
    /// lines of the file that the tree shows (from 0, the end is exclusive): the page takes them for Option-click and
    /// for the scrolling that follows the editor, as for the lines of any other block.
    public static func tree(of value: DataValue, lines: Range<Int>? = nil, labels: DataTreeLabels) -> String {
        var rows = 0
        var fullText = maxExpandedText
        return tree(of: value, lines: lines, labels: labels, rows: &rows, fullText: &fullText)
    }

    /// tree(of:lines:labels:) that counts its rows in , so several trees share one limit.
    private static func tree(
        of value: DataValue, lines: Range<Int>?, labels: DataTreeLabels, rows: inout Int,
        fullText: inout Int
    ) -> String {
        var renderer = Renderer(labels: labels)
        renderer.rows = rows
        renderer.fullText = fullText
        defer {
            rows = renderer.rows
            fullText = renderer.fullText
        }
        let source = lines.map { " data-line=\"\($0.lowerBound)\" data-line-end=\"\($0.upperBound)\"" } ?? ""
        renderer.lines.append("<div class=\"n62-data-tree\"\(source) style=\"\(rootStyle)\">")
        renderer.render(value, key: nil, level: 0)
        renderer.lines.append("</div>")
        return renderer.lines.joined(separator: "\n")
    }

    /// The tree of every document of a YAML file (`lineCount` lines); several documents each get a heading.
    public static func documents(_ documents: [DataTree.Document], lineCount: Int, labels: DataTreeLabels) -> String {
        if documents.count == 1 { return tree(of: documents[0].value, lines: 0..<max(lineCount, 1), labels: labels) }
        var blocks: [String] = []
        var rows = 0
        var fullText = maxExpandedText
        var shown = 0
        for (number, document) in documents.prefix(maxItems).enumerated() where rows < maxRows {
            let start = number == 0 ? 0 : document.line
            let end = number + 1 < documents.count ? documents[number + 1].line : max(lineCount, start + 1)
            blocks.append(
                "<div style=\"\(headingStyle)\">\(escape(labels.document(number + 1)))</div>\n\n"
                    + tree(
                        of: document.value, lines: start..<max(end, start + 1), labels: labels, rows: &rows,
                        fullText: &fullText))
            shown += 1
        }
        if shown < documents.count {
            blocks.append("<div style=\"\(mutedStyle)\">\(escape(labels.more(documents.count - shown)))</div>")
        }
        return blocks.joined(separator: "\n\n")
    }

    /// The strip above the source of a file that cannot be read.
    public static func errorStrip(_ error: DataSyntaxError, labels: DataTreeLabels) -> String {
        let text = escape(labels.syntaxError(error))
        return "<div class=\"n62-data-error\" style=\"\(errorStyle)\">\(text)</div>"
    }

    // MARK: Rows

    /// The rows of one tree, in the order they are shown, and how many of them there are.
    private struct Renderer {
        let labels: DataTreeLabels
        var rows = 0
        /// What is left of the budget for the full text of long strings (all of the tree, aliases of YAML included).
        var fullText = DataTreeHTML.maxExpandedText
        var lines: [String] = []

        mutating func render(_ value: DataValue, key: String?, level: Int) {
            rows += 1
            switch value {
            case .object(let members):
                container(key, summary: "{\(members.count)}", count: members.count, level: level) { renderer, index in
                    renderer.render(members[index].value, key: members[index].key, level: level + 1)
                }
            case .array(let items):
                container(key, summary: "[\(items.count)]", count: items.count, level: level) { renderer, index in
                    renderer.render(items[index], key: String(index), level: level + 1)
                }
            case .string(let text):
                lines.append(DataTreeHTML.stringRow(key, text, fullText: &fullText))
            case .number(let text):
                lines.append(DataTreeHTML.leaf(key, DataTreeHTML.escape(text), color: "var(--n62-danger)"))
            case .bool(let flag):
                lines.append(
                    DataTreeHTML.leaf(key, flag ? "true" : "false", color: "var(--n62-text-muted)", bold: true))
            case .null:
                lines.append(DataTreeHTML.leaf(key, "null", color: "var(--n62-text-muted)", bold: true))
            }
        }

        private mutating func container(
            _ key: String?, summary: String, count: Int, level: Int, child: (inout Renderer, Int) -> Void
        ) {
            let open = level < DataTreeHTML.openLevels && count > 0 ? " open" : ""
            let name = key.map { "<span style=\"\(DataTreeHTML.keyStyle)\">\(DataTreeHTML.escape($0))</span>: " } ?? ""
            let head =
                "<summary style=\"cursor:pointer\">\(name)<span style=\"\(DataTreeHTML.mutedStyle)\">\(summary)</span></summary>"
            lines.append("<details\(open) style=\"\(DataTreeHTML.rowStyle)\">" + head)
            var shownCount = 0
            for index in 0..<min(count, DataTreeHTML.maxItems) where rows < DataTreeHTML.maxRows {
                child(&self, index)
                shownCount += 1
            }
            if shownCount < count {
                let more = DataTreeHTML.escape(labels.more(count - shownCount))
                lines.append("<div style=\"\(DataTreeHTML.rowStyle)\(DataTreeHTML.mutedStyle)\">\(more)</div>")
            }
            lines.append("</details>")
        }
    }

    private static func leaf(_ key: String?, _ text: String, color: String, bold: Bool = false) -> String {
        let name = key.map { "<span style=\"\(keyStyle)\">\(escape($0))</span>: " } ?? ""
        let weight = bold ? "font-weight:600;" : ""
        return "<div style=\"\(rowStyle)\">\(name)<span style=\"color:\(color);\(weight)\">\(text)</span></div>"
    }

    /// The row of a string: on one row, in quotes. A long string is cut on its row and unfolds on a click to the whole
    /// text (wrapped, line breaks kept as they are), up to `maxFullText` characters.
    private static func stringRow(_ key: String?, _ text: String, fullText: inout Int) -> String {
        let color = "var(--n62-accent)"
        guard text.count > maxText else { return leaf(key, "“" + escape(flat(text)) + "”", color: color) }
        let name = key.map { "<span style=\"\(keyStyle)\">\(escape($0))</span>: " } ?? ""
        let cut = "“" + escape(String(flat(text).prefix(maxText))) + "…”"
        let full = text.count > maxFullText ? String(text.prefix(maxFullText)) + "…" : text
        guard full.count <= fullText else { return leaf(key, cut, color: color) }
        fullText -= full.count
        let body = full.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false).map { escape(String($0)) }
            .joined(separator: "<br>")
        return "<details style=\"\(rowStyle)\"><summary style=\"cursor:pointer\">\(name)"
            + "<span style=\"color:\(color);\">\(cut)</span></summary>"
            + "<div style=\"\(rowStyle)color:\(color);white-space:pre-wrap;\">\(body)</div></details>"
    }

    private static func flat(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: " ⏎ ")
            .replacingOccurrences(of: "\n", with: " ⏎ ").replacingOccurrences(of: "\r", with: " ⏎ ")
    }

    static func escape(_ text: String) -> String {
        var output = ""
        for character in text {
            switch character {
            case "&": output += "&amp;"
            case "<": output += "&lt;"
            case ">": output += "&gt;"
            case "\"": output += "&quot;"
            default: output.append(character.isNewline ? " " : character)
            }
        }
        return output
    }

    // MARK: Look (the colors come from the theme of the preview)

    static let rootStyle =
        "font-family:var(--n62-mono);font-size:0.9em;line-height:1.55;overflow-wrap:anywhere;"
    private static let rowStyle = "margin-left:1.2em;"
    static let keyStyle = "color:var(--n62-text);font-weight:600;"
    static let mutedStyle = "color:var(--n62-text-muted);"
    private static let headingStyle =
        "font-weight:600;margin:1em 0 0.3em;padding-top:0.6em;border-top:1px solid var(--n62-border);"
    static let errorStyle =
        "margin:0 0 0.8em;padding:0.5em 0.8em;border-left:4px solid var(--n62-danger);"
        + "background:var(--n62-chrome);color:var(--n62-danger);font-weight:600;"
}
