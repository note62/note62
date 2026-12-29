#if canImport(AppKit) || canImport(UIKit)
import Foundation
import MarkdownKit
import TasksKit

#if canImport(AppKit)
import AppKit

typealias StorageEditActions = NSTextStorageEditActions
#else
import UIKit

typealias StorageEditActions = NSTextStorage.EditActions
#endif

/// Keeps the attributes of a text storage in line with the tokens of `MarkdownKit` (docs/03).
///
/// On open the first screens are styled at once and the rest in short slices on the main thread, so the
/// note shows quickly. After an edit the tokenizer scans the lines around it (and, when the block context
/// changes, as many more as it takes) and the styles of exactly that range are replaced.
@MainActor
final class HighlightController: NSObject, NSTextStorageDelegate {
    let storage: NSTextStorage
    var style: EditorStyle {
        didSet { restyleAll() }
    }
    private(set) var syntax = SyntaxModel("")
    /// The conflicts Git left in the note, drawn on top of the tokens (`HighlightController+Conflicts`).
    var conflicts: [MergeConflict] = []
    /// The note has a line that looks like a conflict marker, also one in a code block (then an edit of the block
    /// around it can bring it out).
    var hasMarkerLines = false
    /// An edit left the tokenizer's work to the slices, so the conflicts are looked for when it is done (the scan
    /// reads the tokens of the blocks).
    var conflictScanPending = false
    /// Every change of the characters, also one that is not highlighted: the edited range and the change of length.
    var onCharactersEdited: ((NSRange, Int) -> Void)?
    /// Called when the lines of the conflicts changed: the strip above the note shows how many there are.
    var onConflictsChange: (([MergeConflict]) -> Void)?
    /// The text is not Markdown (a diagram source): it has the base style only and no tokens. Set before the text
    /// is loaded; changing it restyles what is there.
    var isPlainText = false {
        didSet {
            guard isPlainText != oldValue else { return }
            syntax = SyntaxModel(isPlainText ? "" : storage.string)
            loadConflicts()
            fileModel = makeFileModel()
            isHabit = readsHabit()
            restyleAll()
        }
    }
    /// The note has the key `habit`: the heading of its record is shown as a word of the app.
    private var isHabit = false
    /// The language of a plain text that is the source of a diagram (a diagram file): it is highlighted with
    /// the tokens of `fileModel`. Only used while `isPlainText`.
    var diagramLanguage: DiagramLanguage? {
        didSet {
            guard diagramLanguage != oldValue, isPlainText else { return }
            fileModel = makeFileModel()
            restyleAll()
        }
    }
    /// The language of a plain text that is a data file (JSON, YAML): highlighted as code, through `fileModel`.
    var codeLanguage: CodeFileLanguage? {
        didSet {
            guard codeLanguage != oldValue, isPlainText else { return }
            fileModel = makeFileModel()
            restyleAll()
        }
    }
    /// The tokens of the diagram source or of the data file, `nil` for a note and for a plain text without a diagram language.
    private(set) var fileModel: (any FileTokenModel)?
    /// The tokens of the diagram code blocks of the note, by the start of the block; dropped with every edit (see
    /// `HighlightController+Diagrams`). The scans count is for the tests.
    var diagramBlockCache: [Int: DiagramBlockTokens] = [:]
    private(set) var diagramBlockScans = 0
    /// The names of the columns of a CSV file that a note embeds below a `<!-- table` comment (docs/22), by the
    /// target of the embed; `nil` when the file cannot be read. Without it such a comment has no hints.
    var embeddedTableHeader: ((String, Bool) -> [String]?)?
    /// The plain text is a CSV file, whose `# table` lines at the top are directives of its table (docs/22).
    var isCSV = false {
        didSet {
            guard isCSV != oldValue else { return }
            repaintCSVDirectives()
        }
    }
    /// Where the directives of the CSV file ended when they were last marked (what is to be cleared).
    var csvDirectiveEnd = 0
    /// Everything before this offset is styled with the current tokens; what follows is waiting for a slice.
    var styledEnd = 0
    private var suppressed = false
    private var slicePending = false
    /// Edits with a bigger rescanned range than this (UTF-16 units) are not styled at once.
    private let synchronousLimit = 40_000
    /// How many lines after an edit the tokenizer scans before it hands the rest to a slice.
    private let lineBudget = 300
    func countDiagramBlockScan() { diagramBlockScans += 1 }
    /// Called when the whole note is styled.
    var onFullyStyled: (() -> Void)?

    // Measurements for the tests.
    private(set) var lastEditMicroseconds = 0.0
    private(set) var editMicroseconds: [Double] = []
    var recordsTimings = false

    /// The CPU time of this thread. The timings measure the work of an edit, not how long the machine made it wait:
    /// on a loaded machine the thread is paused in the middle of an edit, and a wall clock counts that too.
    private static func threadCPUMicroseconds() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000
    }

    init(storage: NSTextStorage, style: EditorStyle) {
        self.storage = storage
        self.style = style
        super.init()
        storage.delegate = self
    }

    var isFullyStyled: Bool {
        if isPlainText { return fileModel == nil || styledEnd >= storage.length }
        return styledEnd >= storage.length && !syntax.needsRecompute && !conflictScanPending
    }

    // MARK: Loading

    /// Replaces the whole text and styles the first `initialUnits` characters at once.
    func load(_ text: String, initialUnits: Int = 20_000) {
        suppressed = true
        storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: text)
        suppressed = false
        diagramBlockCache.removeAll()
        syntax = SyntaxModel(isPlainText ? "" : storage.string)
        loadConflicts()
        fileModel = makeFileModel()
        isHabit = readsHabit()
        storage.setAttributes(style.baseAttributes, range: NSRange(location: 0, length: storage.length))
        styledEnd = 0
        csvDirectiveEnd = 0
        repaintCSVDirectives()
        if isPlainText && fileModel == nil { return }
        styleNext(maxUnits: initialUnits)
        scheduleSlice()
    }

    /// Styles everything now (tests, and the first use of a feature that needs the whole note).
    func styleAllNow() {
        if isPlainText && fileModel == nil { return }
        finishRecompute()
        runPendingConflictScan()
        styleNext(maxUnits: Int.max)
    }

    /// Styles the note at least up to `offset` now, without waiting for the slices: the view measures a position
    /// there (the place to stay at after a restyle).
    func style(through offset: Int) {
        guard offset >= styledEnd, offset <= storage.length else { return }
        if isPlainText && fileModel == nil { return }
        finishRecompute()
        styleNext(maxUnits: offset - styledEnd + 1)
    }

    private func restyleAll() {
        guard storage.length > 0 else { return }
        storage.setAttributes(style.baseAttributes, range: NSRange(location: 0, length: storage.length))
        styledEnd = 0
        csvDirectiveEnd = 0
        repaintCSVDirectives()
        if isPlainText && fileModel == nil { return }
        styleNext(maxUnits: 20_000)
        scheduleSlice()
    }

    // MARK: Painting

    /// Styles the lines that follow `styledEnd`, about `maxUnits` characters.
    private func styleNext(maxUnits: Int) {
        let length = storage.length
        guard styledEnd < length, !syntax.needsRecompute else { return }
        let string = storage.string as NSString
        let target = maxUnits >= length - styledEnd ? length : styledEnd + maxUnits
        let end = target >= length ? length : NSMaxRange(string.lineRange(for: NSRange(location: target, length: 0)))
        paint(styledEnd..<end)
        styledEnd = end
    }

    /// Replaces the attributes of whole lines with the styles of their tokens.
    func paint(_ range: Range<Int>) {
        guard !range.isEmpty else { return }
        if isPlainText {
            paintDiagramFile(range)
            return
        }
        paint(tokens: syntax.tokens(in: range), range: range)
    }

    private func paint(tokens: [Token], range: Range<Int>) {
        let string = storage.string as NSString
        storage.setAttributes(style.baseAttributes, range: NSRange(location: range.lowerBound, length: range.count))
        let runs = StylePlanner.runs(for: tokens, in: range)
        for run in runs {
            storage.addAttributes(
                style.attributes(for: run.style),
                range: NSRange(location: run.range.lowerBound, length: run.range.count))
        }
        paintMath(tokens: tokens, runs: runs, range: range)
        paintDiagramBlocks(tokens: tokens, range: range)
        paintConflicts(in: range)
        paintTableDirectives(in: range)
        paintRecordHeadings(tokens: tokens, range: range)
        let hanging = StylePlanner.hangingIndents(for: tokens) { offset in
            string.lineRange(for: NSRange(location: offset, length: 0)).location
        }
        for item in hanging where item.columns > 0 {
            let line = string.lineRange(for: NSRange(location: item.lineStart, length: 0))
            storage.addAttribute(.paragraphStyle, value: style.hangingStyle(columns: item.columns), range: line)
        }
        paintDirections(tokens: tokens, range: range, hanging: hanging)
    }

    /// The frontmatter is at the start of the note; a longer one than this is not looked at.
    private static let habitScanLimit = 20_000

    private func readsHabit() -> Bool {
        let string = storage.string as NSString
        guard !isPlainText, string.hasPrefix("---") || string.hasPrefix("\u{FEFF}---") else { return false }
        return HabitRecord.isHabit(note: string.substring(to: min(string.length, Self.habitScanLimit)))
    }

    private func paintRecordHeadings(tokens: [Token], range: Range<Int>) {
        guard isHabit else { return }
        let string = storage.string as NSString
        let word = Bundle.module.localizedString(forKey: "habit.record", value: nil, table: nil)
        for token in tokens {
            guard case .heading = token.kind, token.range.lowerBound < string.length else { continue }
            let line = string.lineRange(for: NSRange(location: token.range.lowerBound, length: 0))
            guard range.contains(line.location),
                let found = HabitRecord.headingWord(inLine: string.substring(with: line))
            else { continue }
            storage.addAttribute(
                .editorRecordHeading, value: word,
                range: NSRange(location: line.location + found.location, length: found.length))
        }
    }

    private func repaintRecordHeadings() {
        let styled = 0..<min(styledEnd, storage.length)
        guard !styled.isEmpty else { return }
        storage.beginEditing()
        defer { storage.endEditing() }
        paint(styled)
    }

    private func scheduleSlice() {
        guard !slicePending else { return }
        guard !isFullyStyled else {
            onFullyStyled?()
            return
        }
        slicePending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.slicePending = false
            self.runSlice()
            self.scheduleSlice()
        }
    }

    /// One time-boxed slice: finishes the tokenizer's open work, or styles the next lines.
    private func runSlice() {
        let deadline = ContinuousClock.now + .milliseconds(6)
        storage.beginEditing()
        defer { storage.endEditing() }
        repeat {
            if syntax.needsRecompute {
                guard let update = syntax.continueRecompute(maxLines: 1000) else { break }
                apply(update)
            } else if conflictScanPending {
                runPendingConflictScan()
            } else if styledEnd < storage.length {
                styleNext(maxUnits: 8_000)
            } else {
                break
            }
        } while ContinuousClock.now < deadline
    }

    func finishRecompute() {
        while syntax.needsRecompute {
            // In ranges, not all at once: the lines that wait for a label may lie at both ends of the note.
            guard let update = syntax.continueRecompute(maxLines: 1000) else { break }
            apply(update)
        }
    }

    /// Paints the range the tokenizer rescanned, when it is next to the styled part of the note.
    private func apply(_ update: MarkdownTokenizer.Update) {
        guard update.range.lowerBound <= styledEnd else { return }
        // The blocks the tokenizer went over again: what was scanned of them rests on the earlier Markdown tokens.
        diagramBlockCache = diagramBlockCache.filter { !$0.value.lines.overlaps(update.range) }
        let widened = widenedForDiagramBlocks(update)
        paint(tokens: widened.tokens, range: widened.range)
        styledEnd = max(styledEnd, update.range.upperBound)
        // Lines of a block too long to style at once are left for the slices.
        if let dirtyFrom = widened.dirtyFrom { styledEnd = min(styledEnd, dirtyFrom) }
    }

    // MARK: Editing

    nonisolated func textStorage(
        _ textStorage: NSTextStorage, didProcessEditing editedMask: StorageEditActions, range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        MainActor.assumeIsolated {
            guard editedMask.contains(.editedCharacters) else { return }
            onCharactersEdited?(editedRange, delta)
            guard !suppressed else { return }
            diagramBlockCache.removeAll()
            if !isPlainText {
                didEdit(range: editedRange, changeInLength: delta)
            } else if fileModel != nil {
                didEditDiagramFile(range: editedRange, changeInLength: delta)
            } else if isCSV {
                repaintCSVDirectives(delta: delta)
            }
        }
    }

    private func didEdit(range edited: NSRange, changeInLength delta: Int) {
        let started = Self.threadCPUMicroseconds()
        // The key `habit` came or went: every heading of the record looks different.
        var habitChanged = false
        if edited.location < Self.habitScanLimit {
            let habit = readsHabit()
            habitChanged = habit != isHabit
            isHabit = habit
        }
        defer { if habitChanged { repaintRecordHeadings() } }
        let oldLength = edited.length - delta
        let replacement = (storage.string as NSString).substring(with: edited)
        let update = syntax.replace(
            edited.location..<(edited.location + oldLength), with: replacement, budget: lineBudget)
        // Where the styled part ends after the edit.
        if edited.location + oldLength <= styledEnd {
            styledEnd += delta
        } else if edited.location < styledEnd {
            styledEnd = edited.location + edited.length
        }
        let conflictRegion = refreshConflicts(afterEdit: edited, oldLength: oldLength)
        defer { if let conflictRegion { repaintConflicts(in: conflictRegion) } }
        if update.range.count <= synchronousLimit {
            apply(update)
        } else {
            // A note with an unclosed `%%` or frontmatter is scanned in full after every edit; styling all of
            // it would stall the typing. The lines around the caret are styled, the rest in slices.
            let string = storage.string as NSString
            let window = NSRange(location: edited.location, length: edited.length)
            let lines = string.lineRange(for: window)
            let lower = max(update.range.lowerBound, lines.location - 2_000)
            let upper = min(update.range.upperBound, NSMaxRange(lines) + 4_000)
            let aligned = string.lineRange(for: NSRange(location: lower, length: upper - lower))
            paint(
                tokens: syntax.tokens(in: aligned.location..<NSMaxRange(aligned)),
                range: aligned.location..<NSMaxRange(aligned))
            styledEnd = min(styledEnd, update.range.lowerBound)
        }
        if recordsTimings {
            lastEditMicroseconds = Self.threadCPUMicroseconds() - started
            editMicroseconds.append(lastEditMicroseconds)
        }
        if !isFullyStyled { scheduleSlice() }
    }

    /// An edit of a diagram file: the model scans the lines around it, and those are styled again.
    private func didEditDiagramFile(range edited: NSRange, changeInLength delta: Int) {
        let started = Self.threadCPUMicroseconds()
        let oldLength = edited.length - delta
        let replacement = (storage.string as NSString).substring(with: edited)
        guard let dirty = fileModel?.replace(edited.location..<(edited.location + oldLength), with: replacement)
        else { return }
        if edited.location + oldLength <= styledEnd {
            styledEnd += delta
        } else if edited.location < styledEnd {
            styledEnd = edited.location + edited.length
        }
        if dirty.count <= synchronousLimit {
            if dirty.lowerBound <= styledEnd {
                paint(dirty)
                styledEnd = max(styledEnd, dirty.upperBound)
            }
        } else {
            // An unclosed block comment is scanned to the end of the file after every edit; the lines around the
            // caret are styled at once, the rest in slices.
            let string = storage.string as NSString
            let lines = string.lineRange(for: edited)
            let lower = max(dirty.lowerBound, lines.location - 2_000)
            let upper = min(dirty.upperBound, NSMaxRange(lines) + 4_000)
            let aligned = string.lineRange(for: NSRange(location: lower, length: upper - lower))
            paint(aligned.location..<NSMaxRange(aligned))
            styledEnd = min(styledEnd, dirty.lowerBound)
        }
        if recordsTimings {
            lastEditMicroseconds = Self.threadCPUMicroseconds() - started
            editMicroseconds.append(lastEditMicroseconds)
        }
        if !isFullyStyled { scheduleSlice() }
    }

    // MARK: Context

    /// What the line at `location` is, or `nil` when the answer is not cheap: while the tokenizer still has work
    /// pending (the answer would force all of it on the spot) and on the empty last line of the note (it is told
    /// by tokenizing a copy of the whole note). For what only wants a hint (the buttons above the keyboard).
    func settledLineKind(at location: Int) -> LineKind? {
        if isPlainText { return .plain }
        guard !syntax.needsRecompute else { return nil }
        let string = storage.string as NSString
        let line = string.lineRange(for: NSRange(location: min(location, string.length), length: 0))
        guard line.length > 0 else { return nil }
        return syntax.lineKind(in: line.location..<NSMaxRange(line))
    }

    /// What the keyboard may do at `selection`, `nil` while the tokenizer has work pending.
    func settledTypingMode(at selection: NSRange) -> TypingMode? {
        TypingMode.at(selection, in: storage.string as NSString, syntax: syntax, isPlainText: isPlainText)
    }

    /// Whether the line at `location` is the last row of a table, `nil` while the tokenizer has work pending (the
    /// answer would force all of it on the spot): Enter and Tab then do what they always do.
    func settledIsLastTableLine(at location: Int) -> Bool? {
        if isPlainText { return false }
        guard !syntax.needsRecompute else { return nil }
        return syntax.isLastTableLine(at: location, in: storage.string as NSString)
    }

    /// Whether the character before `location` is in a `%% comment %%` or in inline code: no command of the
    /// slash menu applies there (the menu's lines of code and frontmatter are told by ``lineKind(at:)``).
    func isInCommentOrInlineCode(before location: Int) -> Bool {
        if isPlainText { return false }
        finishRecompute()
        guard location > 0, location <= storage.length else { return false }
        return syntax.tokens(in: (location - 1)..<location).contains { $0.kind == .comment || $0.kind == .inlineCode }
    }

    /// Whether `range` touches syntax that is no plain text for a badge: code, a comment, math, a link, a callout
    /// marker or a checkbox.
    func excludesBadge(in range: NSRange) -> Bool {
        finishRecompute()
        guard range.location >= 0, range.length > 0, NSMaxRange(range) <= storage.length else { return false }
        return syntax.tokens(in: range.location..<NSMaxRange(range)).contains { token in
            switch token.kind {
            case .inlineCode, .comment, .math, .link, .image, .linkReference, .imageReference, .linkTarget,
                .footnoteReference, .wikilink, .embed, .calloutMarker, .taskCheckbox, .inlineHTML, .badgeAttributes,
                .url:
                true
            default: false
            }
        }
    }

    /// What the line at `location` is, for the keys.
    func lineKind(at location: Int) -> LineKind {
        if isPlainText { return .plain }
        finishRecompute()
        let string = storage.string as NSString
        let line = string.lineRange(for: NSRange(location: min(location, string.length), length: 0))
        return syntax.lineKind(in: line.location..<NSMaxRange(line))
    }
}
#endif
