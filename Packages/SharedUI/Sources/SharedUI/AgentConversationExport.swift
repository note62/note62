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
    /// bracket, the percent sign (`%%` is a hidden comment) and `<` (raw HTML: an opened `<textarea>` or `<!--` would
    /// swallow the rest of the preview).
    static func inlineEscaped(_ text: String) -> String {
        var result = ""
        for character in text {
            if "\\`[]%<".contains(character) { result.append("\\") }
            result.append(character)
        }
        return result
    }

    /// Any Markdown text as the lines of the body of a callout: every line starts with `> ` (a blank line is a
    /// bare `>`, so the callout goes on through it). The text keeps its Markdown, but nothing in it can make a
    /// callout, end the callout, hide text or bring in HTML, and the editor and the preview read it the same way.
    ///
    /// The rule has no exception that depends on how a parser reads the text, because MarkdownKit and markdown-it
    /// differ at the edges (indented quote marks, fences in lists and quotes, lazy lines):
    /// - **Code is only what this function writes as code.** A fenced block of the message (its fence on a line with
    ///   no quote mark) is written again in one form that every parser reads the same: a backtick fence at the margin
    ///   of the callout, longer than every run of backticks in the code, always closed and with no info string (the
    ///   info string is a line of text above it, so a message makes no diagram, list of tasks or view of the vault,
    ///   and hides no word in it). The lines of the code are kept as they are.
    /// - **Every other line is text and escaped**, whatever a parser takes it for (a paragraph, indented code, a
    ///   fence in a quote): escaped text is safe as Markdown, and as code it only shows a backslash too many. On such
    ///   a line, behind its quote marks, list markers and spaces, a `[!` is escaped (no callout) and so is a fence (no
    ///   code that one parser sees and the other does not). In the whole line every `$` (no formula: KaTeX can hide
    ///   text, and a block of it drops what follows its end), every `%` of a run of two or more (a hidden comment),
    ///   every `<` that starts a tag, a comment or a declaration (raw HTML), a `:` behind a `]` (no definition of a
    ///   link or a footnote), a `{` behind a `]` (no span with classes), a `^` in front of `[` (no footnote, whose
    ///   text the preview moves out of the callout) and a `!` in front of `[[` (no embedded note) are escaped. Each
    ///   of these is one character or two side by side, so the escape does not depend on where a parser starts or
    ///   ends anything.
    /// - A quote mark or a list marker from column ``maxMarkColumn`` of a line on is escaped, so the text nests no
    ///   deeper than the preview draws (markdown-it drops blocks below 100 levels).
    /// - Every kind of line break (CRLF, CR, NEL, line and paragraph separators) is a plain `\n` and every tab is
    ///   spaces (behind `> ` a tab would reach other columns).
    ///
    /// The blank lines at the ends of the text go; an empty text gives no lines.
    public static func calloutLines(of text: String) -> [String] {
        var unified = text
        for separator in ["\r\n", "\r", "\u{85}", "\u{2028}", "\u{2029}"] {
            unified = unified.replacingOccurrences(of: separator, with: "\n")
        }
        var lines = unified.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        lines = Array(lines.drop { isBlank($0) })
        while let last = lines.last, isBlank(last) { lines.removeLast() }
        let source = lines.map(expandingTabs)
        var result: [String] = []
        var index = 0
        while index < source.count {
            guard let fence = Fence(opening: source[index]) else {
                result.append(quoted(escapingText(source[index])))
                index += 1
                continue
            }
            var code: [String] = []
            index += 1
            while index < source.count, !fence.isClosed(by: source[index]) {
                code.append(fence.content(of: source[index]))
                index += 1
            }
            index += 1  // the closing fence, past the end when the block is not closed
            // The info string is text above the block: the preview shows no info string, and a language would make
            // a diagram, a list of tasks or a view of the vault of the code.
            if !fence.info.isEmpty { result.append(quoted(escapingText(fence.info))) }
            result += codeBlock(lines: code)
        }
        return result
    }

    /// The column from which a quote mark or a list marker is text. Every level of nesting takes a column at least,
    /// so the text of a message nests about 40 levels deep at most (markdown-it draws 100).
    static let maxMarkColumn = 40

    private static func quoted(_ line: String) -> String {
        isBlank(line) ? ">" : "> " + line
    }

    /// A block of code in the callout: a backtick fence at the margin, longer than every run of backticks in the
    /// code, the lines as they are, and the closing fence.
    private static func codeBlock(lines: [String]) -> [String] {
        let longest = lines.map { longestRun(of: "`", in: $0) }.max() ?? 0
        let fence = String(repeating: "`", count: max(3, longest + 1))
        return ["> " + fence] + lines.map(quoted) + ["> " + fence]
    }

    private static func longestRun(of character: Character, in line: String) -> Int {
        var longest = 0
        var current = 0
        for each in line {
            current = each == character ? current + 1 : 0
            longest = max(longest, current)
        }
        return longest
    }

    /// `line` with every tab turned into spaces (tab stops of 4 columns from the start of the line).
    private static func expandingTabs(_ line: String) -> String {
        guard line.contains("\t") else { return line }
        var result = ""
        var column = 0
        for character in line {
            if character == "\t" {
                let width = 4 - column % 4
                result += String(repeating: " ", count: width)
                column += width
            } else {
                result.append(character)
                column += 1
            }
        }
        return result
    }

    /// A line of text of a message, escaped: the quote marks, list markers and spaces in front stay (from
    /// ``maxMarkColumn`` on a mark is escaped and the text starts), a `[!` (a callout) or a fence at the start of
    /// the text is escaped, and the rest as in ``escapingInline(_:)``.
    private static func escapingText(_ line: String) -> String {
        let characters = Array(line)
        var result = ""
        var index = 0
        while index < characters.count {
            if characters[index] == " " {
                result.append(" ")
                index += 1
                continue
            }
            let markEnd = characters[index] == ">" ? index + 1 : listMarkerEnd(in: characters, at: index)
            guard let end = markEnd else { break }
            let mark = characters[index..<end]
            let column = index
            index = end
            if column >= maxMarkColumn {
                // The punctuation of the mark escaped: `\>`, `\-`, `1\.`.
                let digits = mark.prefix { $0.isASCII && $0.isNumber }
                result += String(digits) + "\\" + String(mark.dropFirst(digits.count))
                break
            }
            result += String(mark)
        }
        let text = characters[index...]
        if text.starts(with: ["[", "!"]) || opensFence(text) { result.append("\\") }
        return result + escapingInline(String(text))
    }

    /// Whether `text` starts with a fence: three or more backticks (with no backtick after them) or tildes.
    private static func opensFence(_ text: ArraySlice<Character>) -> Bool {
        guard let first = text.first, first == "`" || first == "~" else { return false }
        let run = text.prefix { $0 == first }.count
        return run >= 3 && !(first == "`" && text.dropFirst(run).contains("`"))
    }

    /// The index after a list marker (`-`, `+`, `*`, `1.`, `1)`) at `start` and the space behind it (or the end of
    /// the line), `nil` when there is none.
    private static func listMarkerEnd(in characters: [Character], at start: Int) -> Int? {
        var index = start
        if "-+*".contains(characters[index]) {
            index += 1
        } else {
            while index < characters.count, index - start < 9, characters[index].isASCII, characters[index].isNumber {
                index += 1
            }
            guard index > start, index < characters.count, characters[index] == "." || characters[index] == ")"
            else { return nil }
            index += 1
        }
        if index == characters.count { return index }
        return characters[index] == " " ? index + 1 : nil
    }

    /// `line` with every `$` (a formula), every `%` of a run of two or more (`%%` is a hidden comment), every `<` that starts a tag, a
    /// comment or a declaration, a `{` behind a `]` (`[text]{.class}` is a span with classes, `.callout` too), a `:`
    /// behind a `]` (`[x]:` and `[^x]:` define a link or a footnote, whose text the preview does not show where it is,
    /// and the label may start lines before), a `^` in front of `[` (a footnote in the line, which the preview shows
    /// below the callouts) and a `!` in front of `[[` (an embedded note, which could hold callouts) escaped, behind
    /// a backslash that escapes as it is. Code spans are no exception: where a backtick starts a span and where another construct (a link title,
    /// a destination, an autolink, a wikilink) takes it is for the parsers to say, and they differ; an escape too
    /// many only shows a backslash in the code.
    private static func escapingInline(_ line: String) -> String {
        let scalars = Array(line.unicodeScalars)
        var result = String.UnicodeScalarView()
        var index = 0
        func next(_ offset: Int) -> Unicode.Scalar? {
            index + offset < scalars.count ? scalars[index + offset] : nil
        }
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "\\" {
                // An escaped punctuation mark is plain text.
                let length = next(1).map(isASCIIPunctuation) == true ? 2 : 1
                result.append(contentsOf: scalars[index..<index + length])
                index += length
            } else if scalar == "$" {
                result.append(contentsOf: ["\\", "$"])
                index += 1
            } else if scalar == "%", next(1) == "%" {
                while index < scalars.count, scalars[index] == "%" {
                    result.append("\\")
                    result.append("%")
                    index += 1
                }
            } else if scalar == "]", let after = next(1), after == "{" || after == ":" {
                result.append(contentsOf: ["]", "\\", after])
                index += 2
            } else if escapesItself(at: index, in: scalars) {
                result.append("\\")
                result.append(scalar)
                index += 1
            } else {
                result.append(scalar)
                index += 1
            }
        }
        return String(result)
    }

    /// Whether `scalar`, with the two characters after it, starts raw HTML (`<` and a tag), a footnote in the line
    /// (`^[`) or an embedded note (`![[`).
    private static func escapesItself(at index: Int, in scalars: [Unicode.Scalar]) -> Bool {
        let next = index + 1 < scalars.count ? scalars[index + 1] : nil
        switch scalars[index] {
        case "<": return next.map(startsMarkup) == true
        case "^": return next == "["
        case "!": return next == "[" && index + 2 < scalars.count && scalars[index + 2] == "["
        default: return false
        }
    }

    /// Whether the character behind a `<` makes it the start of a tag (a letter), a closing tag, a comment or a
    /// declaration, an instruction.
    private static func startsMarkup(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "/" || scalar == "!" || scalar == "?" || (scalar.isASCII && scalar.properties.isAlphabetic)
    }

    private static func isASCIIPunctuation(_ scalar: Unicode.Scalar) -> Bool {
        (33...47).contains(scalar.value) || (58...64).contains(scalar.value) || (91...96).contains(scalar.value)
            || (123...126).contains(scalar.value)
    }

    private static func isBlank(_ line: String) -> Bool {
        line.allSatisfy { $0 == " " || $0 == "\t" }
    }

    /// The opening fence of a block of code of the message: on a line with no quote mark, behind spaces and list
    /// markers (a fence in a list item is code, too). Where the block ends is read here, not by a parser: the block
    /// is written again in a form that leaves the parsers nothing to differ on (``codeBlock(lines:)``).
    private struct Fence {
        let character: Character
        let length: Int
        /// The column of the fence: the lines of the code lose as many spaces at their start.
        let indent: Int
        /// The info string (the language and what follows it).
        let info: String

        init?(opening line: String) {
            let characters = Array(line)
            var index = 0
            while index < characters.count {
                if characters[index] == " " {
                    index += 1
                } else if let end = AgentConversationExport.listMarkerEnd(in: characters, at: index) {
                    index = end
                } else {
                    break
                }
            }
            let rest = characters[index...]
            guard AgentConversationExport.opensFence(rest), let first = rest.first else { return nil }
            character = first
            length = rest.prefix { $0 == first }.count
            indent = index
            info = String(rest.dropFirst(length)).trimmingCharacters(in: .whitespaces)
        }

        /// Whether `line` closes the block: the same character, as many or more, and nothing but spaces after.
        func isClosed(by line: String) -> Bool {
            let spaces = line.prefix { $0 == " " }.count
            guard spaces <= indent + 3 else { return false }
            let rest = line.dropFirst(spaces)
            let run = rest.prefix { $0 == character }.count
            return run >= length && rest.dropFirst(run).allSatisfy { $0 == " " }
        }

        /// A line of the code: without the spaces of the indent of the fence.
        func content(of line: String) -> String {
            String(line.dropFirst(min(indent, line.prefix { $0 == " " }.count)))
        }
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
