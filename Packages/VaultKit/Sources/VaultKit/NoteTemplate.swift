import Foundation

/// A template with its variables filled in.
public struct RenderedTemplate: Equatable, Sendable {
    /// The text of the new note.
    public var text: String
    /// The 0-based line of `{{cursor}}`, where the caret goes once the note is open.
    public var cursorLine: Int?
    /// The UTF-16 offset of `{{cursor}}` in ``text``.
    public var cursorOffset: Int?
    /// The folder the template asks for (`folder:` in its front matter), already checked to stay in the vault.
    public var folder: String?
}

/// Fills in the variables of a template (docs/03): `{{title}}`, `{{date}}`, `{{date:YYYY-MM-DD}}`, `{{time}}`,
/// `{{time:HH:mm}}`, `{{yesterday}}`, `{{tomorrow}}` and `{{cursor}}`. Text that is not a known variable stays as
/// it is, and what a variable stands for is never read as a variable again (a title may contain `{{`).
public enum NoteTemplate {
    public static let defaultDateFormat = "YYYY-MM-DD"
    public static let defaultTimeFormat = "HH:mm"

    private static let variable: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\{\{\s*([A-Za-z]+)\s*(?::([^{}]*))?\}\}"#)

    /// - Parameters:
    ///   - title: the name of the new note.
    ///   - date: the day the note is for: `{{date}}`, `{{yesterday}}` and `{{tomorrow}}` follow it (a daily note
    ///     of another day than today has the date of that day).
    ///   - now: the current time, for `{{time}}`.
    ///   - settings: `{{yesterday}}` and `{{tomorrow}}` are written in the format of the daily notes.
    public static func render(
        _ template: String, title: String, date: Date, now: Date, settings: VaultSettings = VaultSettings(),
        calendar: Calendar = NoteDates.calendar
    ) -> RenderedTemplate {
        let (body, folder) = extractFolder(template)
        var output = ""
        var cursorLine: Int?
        var cursorOffset: Int?
        var rest = body.startIndex
        let matches = variable?.matches(in: body, range: NSRange(body.startIndex..., in: body)) ?? []
        for match in matches {
            guard let whole = Range(match.range, in: body), let nameRange = Range(match.range(at: 1), in: body)
            else { continue }
            let name = body[nameRange].lowercased()
            let argument = Range(match.range(at: 2), in: body)
                .map { body[$0].trimmingCharacters(in: .whitespaces) }
                .flatMap { $0.isEmpty ? nil : $0 }
            let value: String?
            switch name {
            case "title": value = title
            case "date": value = NoteDates.format(argument ?? defaultDateFormat, date: date, calendar: calendar)
            case "time": value = NoteDates.format(argument ?? defaultTimeFormat, date: now, calendar: calendar)
            case "yesterday":
                value = NoteDates.format(
                    argument ?? settings.dailyFormat, date: DailyNote.day(-1, from: date, calendar: calendar),
                    calendar: calendar)
            case "tomorrow":
                value = NoteDates.format(
                    argument ?? settings.dailyFormat, date: DailyNote.day(1, from: date, calendar: calendar),
                    calendar: calendar)
            case "cursor": value = ""
            default: value = nil
            }
            guard let value else { continue }
            output += body[rest..<whole.lowerBound]
            if name == "cursor", cursorLine == nil {
                cursorLine = output.filter { $0 == "\n" }.count
                cursorOffset = output.utf16.count
            }
            output += value
            rest = whole.upperBound
        }
        output += body[rest...]
        return RenderedTemplate(text: output, cursorLine: cursorLine, cursorOffset: cursorOffset, folder: folder)
    }

    /// Takes the `folder:` key out of the front matter of the template (it is an instruction for Note62, not
    /// data of the note) and returns it when it names a folder inside the vault. A front matter that was only
    /// that key goes away completely.
    static func extractFolder(_ template: String) -> (text: String, folder: String?) {
        var lines = template.components(separatedBy: "\n")
        func trimmed(_ line: String) -> String { line.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let first = lines.first, trimmed(first) == "---",
            let close = lines.indices.dropFirst().first(where: { ["---", "..."].contains(trimmed(lines[$0])) })
        else { return (template, nil) }
        guard let index = lines.indices.dropFirst().first(where: { $0 < close && isFolderKey(lines[$0]) }) else {
            return (template, nil)
        }
        let value = lines[index].drop(while: { $0 != ":" }).dropFirst()
        var text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count >= 2, let quote = text.first, quote == "\"" || quote == "'", text.last == quote {
            text = String(text.dropFirst().dropLast())
        }
        lines.remove(at: index)
        if close - 1 == 1 {  // `---` and `---` with nothing between
            lines.removeSubrange(0...1)
        }
        let folder = VaultSettings.safeFolder(text).flatMap { $0.isEmpty ? nil : $0 }
        return (lines.joined(separator: "\n"), folder)
    }

    private static func isFolderKey(_ line: String) -> Bool {
        guard line.hasPrefix("folder"), let colon = line.firstIndex(of: ":") else { return false }
        return line[line.index(line.startIndex, offsetBy: 6)..<colon].allSatisfy { $0 == " " || $0 == "\t" }
    }
}
