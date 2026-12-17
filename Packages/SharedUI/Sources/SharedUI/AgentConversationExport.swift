import Foundation
import MarkdownKit

/// One part of a conversation as it is written into a note (docs/08, "Uložení konverzace do poznámky").
public enum AgentExportPart: Equatable, Sendable {
    /// What the person wrote.
    case user(String)
    /// What the agent answered.
    case agent(String)
    /// A step of the agent in words (the name and the target, never the output of a command or the content of a
    /// tool).
    case step(String)
}

/// The words of the saved note, looked up in the string catalog by the caller so the functions below stay pure.
public struct AgentExportLabels: Equatable, Sendable {
    /// The heading of the note (it names the agent).
    public var title: String
    /// The name of the agent, as written in the frontmatter (`agent`).
    public var agentName: String
    /// The titles of the callouts of what the person and the agent said.
    public var userHeading: String
    public var agentHeading: String

    public init(title: String, agentName: String, userHeading: String, agentHeading: String) {
        self.title = title
        self.agentName = agentName
        self.userHeading = userHeading
        self.agentHeading = agentHeading
    }
}

/// The conversation of the panel turned into a Markdown note: the name of the file and its text. Pure (the time is
/// passed in), so it is tested without a vault.
public enum AgentConversationExport {
    /// The name of the agent for a file name: lowercase letters and digits, the rest turned into single hyphens.
    /// `agent` when nothing is left.
    public static func slug(ofAgent name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        var result = ""
        var pendingHyphen = false
        for scalar in folded.unicodeScalars {
            let isLetter = scalar.value >= 97 && scalar.value <= 122
            let isDigit = scalar.value >= 48 && scalar.value <= 57
            if isLetter || isDigit {
                if pendingHyphen, !result.isEmpty { result.append("-") }
                pendingHyphen = false
                result.unicodeScalars.append(scalar)
            } else {
                pendingHyphen = true
            }
        }
        return result.isEmpty ? "agent" : result
    }

    /// A step as one line of the note: its title, and for a call that touched several notes or folders the targets
    /// too (`Read 3 notes: A, B, C`). A protected target has no name (the step says so), and the input and the output
    /// of the call are never used.
    public static func stepText(_ item: AgentStepItem) -> String {
        let targets = item.objects
        return targets.isEmpty ? item.title : "\(item.title): \(targets.joined(separator: ", "))"
    }

    /// The time stamp of a file name, `2026-12-13-2145` (no characters a file system dislikes).
    public static func stamp(_ date: Date, timeZone: TimeZone) -> String {
        let parts = components(of: date, timeZone: timeZone)
        return String(format: "%04d-%02d-%02d-%02d%02d", parts.year, parts.month, parts.day, parts.hour, parts.minute)
    }

    /// The name of the note without `.md`: `chat-<agent>-<stamp>`.
    public static func noteName(agent: String, date: Date, timeZone: TimeZone) -> String {
        "chat-\(slug(ofAgent: agent))-\(stamp(date, timeZone: timeZone))"
    }

    /// The text of the note: the frontmatter (`type: agent-conversation`, `agent`, `created`), a heading, then the
    /// messages in their order, each in a callout (`[!you]` and `[!agent]`). The steps of one run are a list at the
    /// end of the callout of the answer they belong to (a callout of their own when the run gave no answer).
    public static func markdown(
        parts: [AgentExportPart], labels: AgentExportLabels, date: Date, timeZone: TimeZone
    ) -> String {
        let frontmatter = [
            "---", "type: agent-conversation", "agent: \(yamlString(oneLine(labels.agentName)))",
            "created: \(isoDate(date, timeZone: timeZone))", "---",
        ]
        var blocks = [frontmatter.joined(separator: "\n"), "# \(inlineEscaped(oneLine(labels.title)))"]
        var steps: [String] = []
        /// Writes the callout of the agent: the answer and then the steps that came before it. Each is turned into
        /// lines on its own, so that nothing in the answer (a code block that is not closed) reaches the steps.
        func flushSteps(answer: String?) {
            guard answer != nil || !steps.isEmpty else { return }
            let answerLines = calloutLines(of: answer ?? "")
            let stepLines = calloutLines(of: steps.map { "- \($0)" }.joined(separator: "\n"))
            let body = [answerLines, stepLines].filter { !$0.isEmpty }.joined(separator: [">"])
            blocks.append(callout(type: "agent", title: labels.agentHeading, bodyLines: Array(body)))
            steps = []
        }
        for part in parts {
            switch part {
            case .step(let text):
                let line = oneLine(text)
                if !line.isEmpty { steps.append(line) }
            case .user(let text):
                flushSteps(answer: nil)
                blocks.append(callout(type: "you", title: labels.userHeading, text: text))
            case .agent(let text):
                flushSteps(answer: text)
            }
        }
        flushSteps(answer: nil)
        return blocks.joined(separator: "\n\n") + "\n"
    }

    /// One callout: the first line `> [!type] Title` and the lines of `text` after it, see ``calloutLines(of:)``.
    public static func callout(type: String, title: String, text: String) -> String {
        callout(type: type, title: title, bodyLines: calloutLines(of: text))
    }

    /// A callout with the lines of its body made by ``calloutLines(of:)``. A bare `>` always follows the first line:
    /// the body then never goes on with the paragraph of the title (a line of `-` or `=` would make a heading of
    /// it, a delimiter row a table, and the preview would show no callout).
    static func callout(type: String, title: String, bodyLines: [String]) -> String {
        let name = inlineEscaped(oneLine(title))
        let header = name.isEmpty ? "> [!\(type)]" : "> [!\(type)] \(name)"
        return ([header] + (bodyLines.isEmpty ? [] : [">"] + bodyLines)).joined(separator: "\n")
    }

    /// `text` with what the Markdown would take for something other than text escaped: a backslash, a backtick, a
    /// bracket and the percent sign (`%%` is a hidden comment that the editor pairs over the whole note).
    static func inlineEscaped(_ text: String) -> String {
        var result = ""
        for character in text {
            if "\\`[]%".contains(character) { result.append("\\") }
            result.append(character)
        }
        return result
    }

    /// Any Markdown text as the lines of the body of a callout: every line starts with `> ` (a blank line is a
    /// bare `>`, so the callout goes on through it). Nothing in the text can make a callout of its own, end the
    /// callout or leak into what follows it:
    /// - every kind of line break (CRLF, CR, NEL, line and paragraph separators) is a plain `\n`, and a tab in the
    ///   indent of a line (outside code) is spaces, because the `> ` in front of it would shift the tab stops;
    /// - a `[!` that would open a callout (at the start of a line, behind quote marks, list markers and spaces) is
    ///   escaped as `\[!`, except in a fenced code block, where the text is code. What is code is what MarkdownKit,
    ///   the parser of the editor, finds as a fenced block (also in a list item or a quote), without what the
    ///   preview takes for an HTML block (a fence in it is no fence there): the lines the two do not agree on are
    ///   escaped;
    /// - a fenced code block that is not closed gets its closing fence, so the code never runs into what follows;
    /// - a `%%` that is not closed is escaped (the editor pairs them over the whole note).
    ///
    /// The blank lines at the ends of the text go; an empty text gives no lines.
    public static func calloutLines(of text: String) -> [String] {
        var unified = text
        for separator in ["\r\n", "\r", "\u{85}", "\u{2028}", "\u{2029}"] {
            unified = unified.replacingOccurrences(of: separator, with: "\n")
        }
        var lines = unified.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        while let first = lines.first, isBlank(first) { lines.removeFirst() }
        while let last = lines.last, isBlank(last) { lines.removeLast() }
        let expanded = lines.map(expandingIndent)
        let blocks = blockLines(in: expanded)
        let code = blocks.code
        // The text of a code line stays as it is (a tab in it is code), unless it could be a fence (`\t```` behind
        // `> ` closes a block, as the tab then reaches only the second column); the others have spaces for tabs.
        var contents = lines.indices.map { index in
            code.contains(index) && !expanded[index].drop(while: { $0 == " " }).hasPrefix("`")
                && !expanded[index].drop(while: { $0 == " " }).hasPrefix("~") ? lines[index] : expanded[index]
        }
        var markers: [(line: Int, offset: Int)] = []
        for index in contents.indices {
            if code.contains(index) { continue }
            contents[index] = escapingCalloutMarker(contents[index])
            markers += commentMarkerOffsets(in: contents[index]).map { (index, $0) }
        }
        // The editor pairs the `%%` of a note over its whole length (the preview only inside a block), so a `%%` that
        // is not closed in its message would hide everything up to the next one. The last one is escaped then.
        if markers.count % 2 == 1, let last = markers.last {
            var scalars = Array(contents[last.line].unicodeScalars)
            scalars.insert("\\", at: last.offset)
            contents[last.line] = String(String.UnicodeScalarView(scalars))
        }
        var result = contents.map { isBlank($0) ? ">" : "> " + $0 }
        if let closing = blocks.closing { result.append("> " + closing) }
        return result
    }

    /// `line` with the tabs in its indent turned into spaces (tab stops of 4 from the start of the line).
    private static func expandingIndent(_ line: String) -> String {
        let indent = line.prefix { $0 == " " || $0 == "\t" }
        guard indent.contains("\t") else { return line }
        var column = 0
        for character in indent { column = character == "\t" ? (column / 4 + 1) * 4 : column + 1 }
        return String(repeating: " ", count: column) + line.dropFirst(indent.count)
    }

    /// The lines that are code for the editor and for the preview (the lines of the fenced blocks MarkdownKit finds,
    /// fences included, except the lines of an HTML block as far as a loose reading of CommonMark finds them), and
    /// the lines of HTML blocks.
    private static func blockLines(in lines: [String]) -> BlockLines {
        let html = htmlBlockLines(in: lines)
        let blocks = fencedBlocks(in: lines).filter { !html.contains($0.line) }
        var code = Set<Int>()
        for block in blocks { code.formUnion(block.line...block.lastLine) }
        // A block of the text that is not closed: the closing fence, when that closes it (a fence in a list item or
        // a quote ends with its container, and a fence at the margin would only start another one).
        var closing: String?
        let unclosed = blocks.filter { !$0.isClosed }
        if let last = unclosed.last, let fence = Fence(opening: lines[last.line]) {
            let after = fencedBlocks(in: lines + [fence.closing]).filter { !html.contains($0.line) && !$0.isClosed }
            if after.count < unclosed.count { closing = fence.closing }
        }
        return BlockLines(code: code, closing: closing)
    }

    private struct BlockLines {
        /// The lines that are code for both the editor and the preview.
        var code: Set<Int>
        /// The closing fence of a block that is not closed, when that closes it.
        var closing: String?
    }

    private struct FencedBlock {
        var line: Int
        var lastLine: Int
        var isClosed: Bool
    }

    /// The fenced blocks MarkdownKit finds in `lines`, with the first and the last line (0-based).
    private static func fencedBlocks(in lines: [String]) -> [FencedBlock] {
        // A line in front of the text, so that a `---` on the first line is no frontmatter.
        let document = MarkdownDocument("\n" + lines.joined(separator: "\n"))
        return document.codeBlocks.map {
            FencedBlock(
                line: $0.location.lines.lowerBound - 1, lastLine: $0.location.lines.upperBound - 1,
                isClosed: $0.isClosed)
        }
    }

    private static let htmlBlockNames: Set<String> = [
        "address", "article", "aside", "base", "basefont", "blockquote", "body", "caption", "center", "col",
        "colgroup", "dd", "details", "dialog", "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure",
        "footer", "form", "frame", "frameset", "h1", "h2", "h3", "h4", "h5", "h6", "head", "header", "hr", "html",
        "iframe", "legend", "li", "link", "main", "menu", "menuitem", "nav", "noframes", "ol", "optgroup", "option",
        "p", "param", "search", "section", "summary", "table", "tbody", "td", "tfoot", "th", "thead", "title", "tr",
        "track", "ul",
    ]

    /// The lines that are in an HTML block (CommonMark, types 1 to 7), found from the line without the marks of
    /// quotes and list items in front of it. Loose on purpose: a line taken for HTML that is none only gets
    /// escaped more.
    private static func htmlBlockLines(in lines: [String]) -> Set<Int> {
        var result = Set<Int>()
        var end: String??  // inside a block: its closing text, `.some(nil)` for the end at a blank line
        for (index, line) in lines.enumerated() {
            let core = withoutContainerMarks(line)
            if let closing = end {
                if let closing {
                    result.insert(index)
                    if core.lowercased().contains(closing) { end = nil }
                } else if isBlank(core) {
                    end = nil
                } else {
                    result.insert(index)
                }
                continue
            }
            guard core.hasPrefix("<") else { continue }
            let lower = core.lowercased()
            let closing: String??
            if let tag = ["script", "pre", "style", "textarea"].first(where: { lowerStartsTag(lower, $0) }) {
                closing = .some("</\(tag)>")
            } else if lower.hasPrefix("<!--") {
                closing = .some("-->")
            } else if lower.hasPrefix("<?") {
                closing = .some("?>")
            } else if lower.hasPrefix("<![cdata[") {
                closing = .some("]]>")
            } else if lower.hasPrefix("<!"), lower.dropFirst(2).first?.isLetter == true {
                closing = .some(">")
            } else if isBlockTag(lower) || isLoneTag(core) {
                closing = .some(nil)
            } else {
                continue
            }
            result.insert(index)
            // Types 1 to 5 end on the line when it holds the end already.
            if let outer = closing, let text = outer, lower.dropFirst().contains(text) { continue }
            end = closing
        }
        return result
    }

    private static func lowerStartsTag(_ line: String, _ name: String) -> Bool {
        guard line.hasPrefix("<" + name) else { return false }
        let rest = line.dropFirst(name.count + 1)
        return rest.isEmpty || rest.first == " " || rest.first == "\t" || rest.first == ">"
    }

    private static func isBlockTag(_ lower: String) -> Bool {
        var rest = lower.dropFirst()
        if rest.first == "/" { rest = rest.dropFirst() }
        let name = rest.prefix { $0.isLetter || $0.isNumber }
        guard htmlBlockNames.contains(String(name)) else { return false }
        let after = rest.dropFirst(name.count)
        return after.isEmpty || after.first == " " || after.first == "\t" || after.first == ">" || after.hasPrefix("/>")
    }

    /// A line of nothing but one open or closing tag.
    private static func isLoneTag(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("<"), trimmed.hasSuffix(">"), trimmed.count > 2 else { return false }
        let name = trimmed.dropFirst(trimmed.hasPrefix("</") ? 2 : 1)
        return name.first?.isLetter == true && !trimmed.dropFirst().contains("<")
    }

    /// `line` without the spaces, quote marks and list markers in front of it.
    private static func withoutContainerMarks(_ line: String) -> String {
        var index = line.startIndex
        while index < line.endIndex {
            if line[index] == " " || line[index] == "\t" || line[index] == ">" {
                index = line.index(after: index)
            } else if let marker = listMarkerEnd(in: line, at: index) {
                index = marker
            } else {
                break
            }
        }
        return String(line[index...])
    }

    /// The positions (in scalars) of the `%%` of a line that start or end a hidden comment: not escaped, not in
    /// inline code.
    private static func commentMarkerOffsets(in line: String) -> [Int] {
        let scalars = Array(line.unicodeScalars)
        var offsets: [Int] = []
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "\\" {
                // An escaped punctuation mark is plain text.
                index += index + 1 < scalars.count && isASCIIPunctuation(scalars[index + 1]) ? 2 : 1
            } else if scalar == "`" {
                var run = 0
                while index + run < scalars.count, scalars[index + run] == "`" { run += 1 }
                index = codeSpanEnd(in: scalars, from: index + run, length: run) ?? index + run
            } else if scalar == "%", index + 1 < scalars.count, scalars[index + 1] == "%" {
                offsets.append(index)
                index += 2
            } else {
                index += 1
            }
        }
        return offsets
    }

    private static func isASCIIPunctuation(_ scalar: Unicode.Scalar) -> Bool {
        (33...47).contains(scalar.value) || (58...64).contains(scalar.value) || (91...96).contains(scalar.value)
            || (123...126).contains(scalar.value)
    }

    /// The index after the closing backtick run of the length `length`, searched from `start`; `nil` without one.
    private static func codeSpanEnd(in scalars: [Unicode.Scalar], from start: Int, length: Int) -> Int? {
        var index = start
        while index < scalars.count {
            if scalars[index] == "`" {
                var run = 0
                while index + run < scalars.count, scalars[index + run] == "`" { run += 1 }
                if run == length { return index + run }
                index += run
            } else {
                index += 1
            }
        }
        return nil
    }

    private static func isBlank(_ line: String) -> Bool {
        line.allSatisfy { $0 == " " || $0 == "\t" }
    }

    /// An opened fenced code block of the text: the character and the length of the fence.
    private struct Fence {
        let character: Character
        let length: Int

        var closing: String { String(repeating: character, count: length) }

        init?(opening line: String) {
            let indent = line.prefix { $0 == " " }.count
            guard indent <= 3 else { return nil }
            let rest = line.dropFirst(indent)
            guard let first = rest.first, first == "`" || first == "~" else { return nil }
            let run = rest.prefix { $0 == first }.count
            guard run >= 3 else { return nil }
            // The info string of a backtick fence has no backtick, else the line is code in a line.
            if first == "`", rest.dropFirst(run).contains("`") { return nil }
            character = first
            length = run
        }

        func isClosed(by line: String) -> Bool {
            let indent = line.prefix { $0 == " " }.count
            guard indent <= 3 else { return false }
            let rest = line.dropFirst(indent)
            let run = rest.prefix { $0 == character }.count
            return run >= length && rest.dropFirst(run).allSatisfy { $0 == " " || $0 == "\t" }
        }
    }

    /// `line` with a `[!` that starts a quote (or a list item, or a quote in it) escaped, so it cannot be a callout.
    private static func escapingCalloutMarker(_ line: String) -> String {
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            if character == " " || character == "\t" || character == ">" {
                index = line.index(after: index)
            } else if let marker = listMarkerEnd(in: line, at: index) {
                index = marker
            } else {
                break
            }
        }
        guard line[index...].hasPrefix("[!") else { return line }
        return String(line[..<index]) + "\\" + String(line[index...])
    }

    /// The index after a list marker (`-`, `+`, `*`, `1.`, `1)`) with the space behind it, `nil` when there is none.
    private static func listMarkerEnd(in line: String, at start: String.Index) -> String.Index? {
        var index = start
        if "-+*".contains(line[index]) {
            index = line.index(after: index)
        } else {
            var digits = 0
            while index < line.endIndex, line[index].isASCII, line[index].isNumber, digits < 9 {
                index = line.index(after: index)
                digits += 1
            }
            guard digits > 0, index < line.endIndex, line[index] == "." || line[index] == ")" else { return nil }
            index = line.index(after: index)
        }
        guard index < line.endIndex, line[index] == " " || line[index] == "\t" else { return nil }
        return line.index(after: index)
    }

    /// A value of the frontmatter as a double-quoted YAML string (the backslash, the quote and control characters
    /// escaped), so no name of an agent can end the string or add a key.
    static func yamlString(_ value: String) -> String {
        var result = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\": result += "\\\\"
            case "\"": result += "\\\""
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F || scalar.value == 0x85 {
                    result += String(format: "\\u%04X", scalar.value)
                } else {
                    result.unicodeScalars.append(scalar)
                }
            }
        }
        return result + "\""
    }

    /// The moment as an ISO 8601 date and time with the offset of the time zone: `2026-12-13T21:45:00+01:00`
    /// (`Z` for UTC), what a YAML timestamp is.
    static func isoDate(_ date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let offset = timeZone.secondsFromGMT(for: date)
        let sign = offset < 0 ? "-" : "+"
        let zone = offset == 0 ? "Z" : String(format: "%@%02d:%02d", sign, abs(offset) / 3600, abs(offset) % 3600 / 60)
        let day = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        let time = String(format: "%02d:%02d:%02d", parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
        return "\(day)T\(time)\(zone)"
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    private struct Moment {
        var year = 0
        var month = 0
        var day = 0
        var hour = 0
        var minute = 0
    }

    private static func components(of date: Date, timeZone: TimeZone) -> Moment {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return Moment(
            year: parts.year ?? 0, month: parts.month ?? 0, day: parts.day ?? 0, hour: parts.hour ?? 0,
            minute: parts.minute ?? 0)
    }
}
