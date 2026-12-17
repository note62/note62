import Foundation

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
        var blocks = [frontmatter.joined(separator: "\n"), "# \(oneLine(labels.title))"]
        var steps: [String] = []
        /// Writes the callout of the agent: the answer and then the steps that came before it.
        func flushSteps(answer: String?) {
            guard answer != nil || !steps.isEmpty else { return }
            let list = steps.map { "- \($0)" }.joined(separator: "\n")
            let text = [answer ?? "", list].filter { !$0.isEmpty }.joined(separator: "\n\n")
            blocks.append(callout(type: "agent", title: labels.agentHeading, text: text))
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
        let name = oneLine(title)
        let header = name.isEmpty ? "> [!\(type)]" : "> [!\(type)] \(name)"
        return ([header] + calloutLines(of: text)).joined(separator: "\n")
    }

    /// Any Markdown text as the lines of the body of a callout: every line starts with `> ` (a blank line is a
    /// bare `>`, so the callout goes on through it). Nothing in the text can make a callout of its own, end the
    /// callout or leak into what follows it:
    /// - every kind of line break (CRLF, CR, NEL, line and paragraph separators) is a plain `\n`;
    /// - a `[!` that would open a callout (at the start of a line, behind quote marks, list markers and spaces) is
    ///   escaped as `\[!`, except in a fenced code block, where the text is code;
    /// - a fenced code block that is not closed gets its closing fence, so the code never runs into the next message.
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
        // The body goes on with the first paragraph, the one with the marker, until a blank line. A line of `-` or `=`
        // in it would make a heading of the whole paragraph (the preview then shows no callout), a delimiter row of a
        // table would make the marker line its header: a blank line behind the marker line keeps it on its own.
        let paragraph = lines.prefix { !isBlank($0) }
        if paragraph.contains(where: { isSetextUnderline($0) || isTableDelimiterRow($0) }) { lines.insert("", at: 0) }
        var fence: Fence?
        var contents: [String] = []
        var markers: [(line: Int, offset: Int)] = []
        for line in lines {
            var content = line
            if let open = fence {
                if open.isClosed(by: line) { fence = nil }
            } else if let opened = Fence(opening: line) {
                fence = opened
            } else {
                content = escapingCalloutMarker(line)
                markers += commentMarkerOffsets(in: content).map { (contents.count, $0) }
            }
            contents.append(content)
        }
        // The editor pairs the `%%` of a note over its whole length (the preview only inside a block), so a `%%` that
        // is not closed in its message would hide everything up to the next one. The last one is escaped then.
        if markers.count % 2 == 1, let last = markers.last {
            var scalars = Array(contents[last.line].unicodeScalars)
            scalars.insert("\\", at: last.offset)
            contents[last.line] = String(String.UnicodeScalarView(scalars))
        }
        var result = contents.map { isBlank($0) ? ">" : "> " + $0 }
        if let fence { result.append("> " + fence.closing) }
        return result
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

    /// A line of `=` or of `-` only (up to three spaces before, spaces behind), the underline of a heading.
    private static func isSetextUnderline(_ line: String) -> Bool {
        let trimmed = line.drop { $0 == " " }
        guard line.count - trimmed.count <= 3, let first = trimmed.first, first == "-" || first == "=" else {
            return false
        }
        return trimmed.allSatisfy { $0 == first || $0 == " " || $0 == "\t" }
    }

    /// A line that could be the delimiter row of a table: only `|`, `-`, `:` and spaces, with a `-` in it.
    private static func isTableDelimiterRow(_ line: String) -> Bool {
        line.contains("-") && line.allSatisfy { "|-: \t".contains($0) }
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
