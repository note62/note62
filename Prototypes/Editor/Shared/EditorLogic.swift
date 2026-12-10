import Foundation

/// A replacement of `range` with `text`, and where the caret goes afterwards.
struct TextEdit {
    var range: NSRange
    var text: String
    var caret: Int
}

enum ListContinuation {
    /// Enter pressed with the caret at `caret` (no selection). Returns nil for default behaviour.
    /// `blockState` is the tokenizer's state at the start of the caret line; inside code blocks and frontmatter Enter is a plain newline.
    static func edit(for text: NSString, caret: Int, blockState: BlockState = .normal) -> TextEdit? {
        guard blockState == .normal || blockState == .docStart else { return nil }
        let line = text.lineRange(for: NSRange(location: caret, length: 0))
        var content = text.substring(with: line)
        while content.hasSuffix("\n") || content.hasSuffix("\r") { content.removeLast() }
        let u = Array(content.utf16)
        let n = u.count
        var i = 0
        while i < n, u[i] == 32 || u[i] == 9 { i += 1 }
        let indent = String(decoding: u[0..<i], as: UTF16.self)
        var quote = ""
        // optional quote prefix "> "
        if i < n, u[i] == 62 {
            var q = i + 1
            if q < n, u[q] == 32 { q += 1 }
            quote = String(decoding: u[i..<q], as: UTF16.self)
            i = q
        }
        var marker = ""
        var nextMarker = ""
        var m = i
        if m < n, u[m] == 45 || u[m] == 42 || u[m] == 43 {
            m += 1
            guard m < n, u[m] == 32 else { return nil }
            marker = String(decoding: u[i...m], as: UTF16.self)
            nextMarker = marker
        } else {
            var d = m
            while d < n, u[d] >= 48 && u[d] <= 57 { d += 1 }
            // CommonMark: an ordered list marker has at most 9 digits; anything longer is plain text
            guard d > m, d - m <= 9, d < n, u[d] == 46, d + 1 < n, u[d + 1] == 32 else { return nil }
            marker = String(decoding: u[i...(d + 1)], as: UTF16.self)
            guard let num = Int(String(decoding: u[m..<d], as: UTF16.self)) else { return nil }
            let (next, overflow) = num.addingReportingOverflow(1)
            guard !overflow else { return nil }
            nextMarker = "\(next). "
            m = d + 1
        }
        var contentStart = m + 1
        // task box
        if contentStart + 2 < n, u[contentStart] == 91, u[contentStart + 2] == 93,
           contentStart + 3 == n || u[contentStart + 3] == 32 {
            marker += String(decoding: u[contentStart...(contentStart + 2)], as: UTF16.self) + " "
            nextMarker += "[ ] "
            contentStart = min(n, contentStart + 4)
        }
        let lineStart = line.location
        let caretInLine = caret - lineStart
        // caret inside the marker -> default
        guard caretInLine >= contentStart || (contentStart >= n && caretInLine >= n) else { return nil }
        let rest = contentStart <= n ? String(decoding: u[min(contentStart, n)..<n], as: UTF16.self) : ""
        if rest.trimmingCharacters(in: .whitespaces).isEmpty {
            // empty item -> end the list: remove the marker
            let contentLen = (content as NSString).length
            return TextEdit(range: NSRange(location: lineStart, length: contentLen), text: "", caret: lineStart)
        }
        let insert = "\n" + indent + quote + nextMarker
        return TextEdit(range: NSRange(location: caret, length: 0), text: insert, caret: caret + (insert as NSString).length)
    }
}

enum TaskToggle {
    /// Edit that flips `[ ]`/`[@]` to `[x]` and `[x]`/`[-]` to `[ ]`. `boxStart` is the index of `[`.
    static func edit(for text: NSString, boxStart: Int) -> TextEdit? {
        guard boxStart + 3 <= text.length, text.character(at: boxStart) == 91, text.character(at: boxStart + 2) == 93 else { return nil }
        let c = text.character(at: boxStart + 1)
        let new: String
        switch c {
        case 32, 64: new = "x"       // open, in progress -> done
        case 120, 88, 45: new = " "  // done, cancelled -> open
        default: return nil
        }
        return TextEdit(range: NSRange(location: boxStart + 1, length: 1), text: new, caret: -1)
    }
}

/// `@2026-12-11 09:30` text <-> Date.
enum DateText {
    static let cal = Calendar.current
    static func parse(_ s: String) -> (date: Date, hasTime: Bool)? {
        var t = s
        if t.hasPrefix("@") { t.removeFirst() }
        let parts = t.split(separator: " ")
        guard let d = parts.first else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = parts.count > 1 ? "yyyy-MM-dd H:mm" : "yyyy-MM-dd"
        guard let date = f.date(from: parts.count > 1 ? "\(d) \(parts[1])" : String(d)) else { return nil }
        return (date, parts.count > 1)
    }

    static func format(_ date: Date, hasTime: Bool) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = hasTime ? "yyyy-MM-dd HH:mm" : "yyyy-MM-dd"
        return "@" + f.string(from: date)
    }

    static func nextMonday(from d: Date) -> Date {
        cal.nextDate(after: d, matching: DateComponents(weekday: 2), matchingPolicy: .nextTime) ?? d
    }

    /// Quick choices in the popover.
    static func quick(_ i: Int, now: Date = Date()) -> Date {
        switch i {
        case 0: return now
        case 1: return cal.date(byAdding: .day, value: 1, to: now) ?? now
        case 2: return cal.date(byAdding: .day, value: 7, to: now) ?? now
        default: return nextMonday(from: now)
        }
    }
    static var quickTitles: [String] {
        [String(localized: "quick.today"), String(localized: "quick.tomorrow"), String(localized: "quick.nextWeek"), String(localized: "quick.nextMonday")]
    }
}

/// Shared by both platforms: the state of the single "chip" popover session.
final class DatePickSession {
    var range: NSRange          // text range currently occupied by `@…` (or the bare `@`)
    var date: Date
    var hasTime: Bool
    init(range: NSRange, date: Date, hasTime: Bool) {
        self.range = range; self.date = date; self.hasTime = hasTime
    }
    var text: String { DateText.format(date, hasTime: hasTime) }
}

/// Caret / chip state read by the layout fragments.
final class EditorChrome {
    var selection = NSRange(location: 0, length: 0)
    /// A chip is shown raw (as text) while the caret is inside it or the selection overlaps it.
    func isRevealed(_ r: NSRange) -> Bool {
        if selection.length > 0 { return NSIntersectionRange(selection, r).length > 0 }
        return selection.location > r.location && selection.location < r.location + r.length
    }
}
