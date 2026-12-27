import Foundation
import MarkdownKit
import Observation

/// The line under the icons of the bottom bar of the iPhone (#1379, docs/09): what it says for a screen and a state of
/// the synchronization. Drawing it is the job of the app.
public enum PhoneStatusLine {
    public enum Screen: Equatable, Sendable {
        /// Notes and the other lists; nil while the index is not ready.
        case list(notes: Int?)
        case tasks(overdue: Int, today: Int)
        /// An open note; `words` is nil until they are counted. Without a note (locked, not readable) both are nil.
        case note(words: Int?, save: SaveStatus?)
    }

    public enum Sync: Equatable, Sendable {
        case notSetUp
        case synced(Date)
        case syncing
        case paused
        case offline
        case needsDecision
        case failed
        case conflicts
        case incomplete

        /// - Parameters:
        ///   - isTested: a tested connection is stored, so a synchronization that is off was paused.
        ///   - isOffline: the phone has no network at all.
        public init(
            isEnabled: Bool, isTested: Bool, indicator: SyncIndicator, needsDecision: Bool, lastRun: Date?,
            isOffline: Bool
        ) {
            guard isEnabled else {
                self = isTested ? .paused : .notSetUp
                return
            }
            if needsDecision {
                self = .needsDecision
            } else if isOffline {
                self = .offline
            } else {
                switch indicator {
                case .error: self = .failed
                case .conflicts: self = .conflicts
                case .incomplete: self = .incomplete
                // A run that follows a good one keeps the time, so the line does not flicker.
                case .off, .synced, .syncing: self = lastRun.map(Sync.synced) ?? .syncing
                }
            }
        }
    }

    public enum Tone: Equatable, Sendable {
        case plain
        case overdue
        /// The note is not written: red with the sign of an alert, as the footer of the note.
        case saveFailed
        /// The synchronization is wrong or waits for the person.
        case attention
    }

    public struct Part: Equatable, Sendable {
        public var text: String
        public var tone: Tone
        /// Stays when the line is shortened.
        public var isKept: Bool

        public init(_ text: String, tone: Tone = .plain, isKept: Bool = false) {
            self.text = text
            self.tone = tone
            self.isKept = isKept
        }
    }

    /// The whole line, in the order it is read.
    public static func parts(
        _ screen: Screen, sync: Sync, now: Date = Date(), locale: Locale = .current, calendar: Calendar = .current
    ) -> [Part] {
        var parts: [Part] = []
        switch screen {
        case .list(let notes):
            if let notes { parts.append(Part(String(localized: "\(notes) notes"))) }
        case .tasks(let overdue, let today):
            if overdue > 0 { parts.append(Part(String(localized: "\(overdue) overdue"), tone: .overdue)) }
            parts.append(Part(String(localized: "\(today) today")))
        case .note(let words, let save):
            if let words { parts.append(Part(String(localized: "\(words) words"))) }
            switch save {
            case .saved: parts.append(Part(String(localized: "Saved")))
            case .unsaved, .saving: parts.append(Part(String(localized: "Saving…"), isKept: true))
            case .failed: parts.append(Part(String(localized: "Not saved"), tone: .saveFailed, isKept: true))
            case nil: break
            }
        }
        if let part = part(of: sync, now: now, locale: locale, calendar: calendar) { parts.append(part) }
        return parts
    }

    /// What fits: the whole line first, then without one part more from the end (the synchronization goes first).
    /// An unsaved note is never left out.
    public static func shortenings(_ parts: [Part]) -> [[Part]] {
        var result = [parts]
        var rest = parts
        while rest.count > 1, let index = rest.lastIndex(where: { !$0.isKept }) {
            rest.remove(at: index)
            result.append(rest)
        }
        return result
    }

    /// Whether the space under the bar holds the line: the portrait inset of a phone with a home indicator.
    public static func fits(bottomInset: Double) -> Bool { bottomInset >= 28 }

    private static func part(of sync: Sync, now: Date, locale: Locale, calendar: Calendar) -> Part? {
        switch sync {
        case .notSetUp: nil
        case .synced(let date):
            Part(String(localized: "Synced \(time(of: date, now: now, locale: locale, calendar: calendar))"))
        case .syncing: Part(String(localized: "Syncing…"))
        case .paused: Part(String(localized: "Sync Paused"))
        case .offline: Part(String(localized: "Offline"))
        case .needsDecision: Part(String(localized: "Sync Needs Your Decision"), tone: .attention)
        case .failed: Part(String(localized: "Sync Error"), tone: .attention)
        case .conflicts: Part(String(localized: "Sync Conflicts"), tone: .attention)
        case .incomplete: Part(String(localized: "Not Fully Synchronized"), tone: .attention)
        }
    }

    /// The time of a run of today, the day of an older one.
    static func time(of date: Date, now: Date, locale: Locale, calendar: Calendar) -> String {
        var style =
            calendar.isDate(date, inSameDayAs: now)
            ? Date.FormatStyle(date: .omitted, time: .shortened)
            : Date.FormatStyle().day().month()
        style.locale = locale
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }
}

/// The words of the open note for the status line: counted off the main thread, and only once the typing pauses.
@MainActor
@Observable
public final class PhoneWordCount {
    public private(set) var words: Int?
    @ObservationIgnored private var path: String?
    @ObservationIgnored private let pause: Duration
    @ObservationIgnored private let count: @Sendable (String) -> Int

    public init(
        pause: Duration = .milliseconds(500),
        count: @escaping @Sendable (String) -> Int = { PhoneWordCount.words(in: $0) }
    ) {
        self.pause = pause
        self.count = count
    }

    /// Counts what the user sees: the hidden stable ID of the note (docs/02) is left out.
    nonisolated public static func words(in text: String) -> Int {
        NoteIdentity.visibleText(text).split(whereSeparator: \.isWhitespace).count
    }

    /// Call it from a task keyed by the text: the next change cancels this one before it counts anything.
    public func update(path: String, text: String) async {
        if path == self.path {
            try? await Task.sleep(for: pause)
        } else {
            // Another note: the number of the last one must not stand beside it.
            self.path = path
            words = nil
        }
        guard !Task.isCancelled else { return }
        let count = count
        let result = await Task.detached(priority: .utility) { count(text) }.value
        guard !Task.isCancelled, path == self.path else { return }
        words = result
    }
}
