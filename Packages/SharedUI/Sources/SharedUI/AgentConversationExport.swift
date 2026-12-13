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
    /// The name of the agent, as written under the heading.
    public var agentName: String
    /// "Agent" and "Date", the captions of the two lines under the heading.
    public var agentCaption: String
    public var dateCaption: String
    /// The headings of what the person and the agent said.
    public var userHeading: String
    public var agentHeading: String

    public init(
        title: String, agentName: String, agentCaption: String, dateCaption: String, userHeading: String,
        agentHeading: String
    ) {
        self.title = title
        self.agentName = agentName
        self.agentCaption = agentCaption
        self.dateCaption = dateCaption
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

    /// The text of the note: a heading, the agent and the date, then the messages in their order. The steps of one run
    /// are a list under the answer they belong to.
    public static func markdown(
        parts: [AgentExportPart], labels: AgentExportLabels, date: Date, timeZone: TimeZone
    ) -> String {
        let when = components(of: date, timeZone: timeZone)
        let dateText = String(
            format: "%04d-%02d-%02d %02d:%02d", when.year, when.month, when.day, when.hour, when.minute)
        var blocks = [
            "# \(oneLine(labels.title))",
            "**\(labels.agentCaption):** \(oneLine(labels.agentName))",
            "**\(labels.dateCaption):** \(dateText)",
        ]
        var steps: [String] = []
        func flushSteps() {
            if !steps.isEmpty { blocks.append(steps.map { "- \($0)" }.joined(separator: "\n")) }
            steps = []
        }
        for part in parts {
            switch part {
            case .step(let text):
                let line = oneLine(text)
                if !line.isEmpty { steps.append(line) }
            case .user(let text):
                flushSteps()
                blocks.append("## \(labels.userHeading)\n\n\(text.trimmingCharacters(in: .whitespacesAndNewlines))")
            case .agent(let text):
                flushSteps()
                blocks.append("## \(labels.agentHeading)\n\n\(text.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
        }
        flushSteps()
        return blocks.joined(separator: "\n\n") + "\n"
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
