import Foundation
import MarkdownKit

/// A request to write the note: the app writes `text` to the file and answers with `didSave(_:)`.
public struct SaveRequest: Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
        /// The debounce ran out, or the text did not stop changing for too long.
        case autosave
        /// `flush()`: the window loses focus or closes.
        case flush
    }

    public let text: String
    /// Counts the edits; a request is up to date while it equals `EditorSession.revision`.
    public let revision: Int
    /// Counts the notes opened in the session (`EditorSession.open(text:)`); the result of a write for an
    /// earlier note is ignored.
    public let generation: Int
    /// Tells this write from every other one; `didSave` and `saveFailed` take the request back, and a result
    /// for a request that is no longer the current write is ignored.
    public let token: Int
    public let reason: Reason
}

/// The three versions of a note when a change on disk meets unsaved changes in the editor.
public struct ExternalConflict: Sendable, Equatable {
    /// The text the editor was opened or last saved with.
    public let base: String
    /// The text in the editor.
    public let local: String
    /// The text on disk now.
    public let disk: String
}

/// What `EditorSession.externalChange(_:)` did.
public enum ExternalChangeResult: Sendable, Equatable {
    /// The disk has the text the editor knows (the echo of its own write, or the same text).
    case unchanged
    /// The editor had no unsaved changes: the new text is in the buffer, `TextDiff` is what changed.
    case merged(TextDiff)
    /// Unsaved changes and a different text on disk: nothing was changed, saving is paused until
    /// `resolveConflict(_:)`.
    case conflict(ExternalConflict)
}

public enum ConflictResolution: Sendable, Equatable {
    /// The editor text wins; the next save overwrites the disk.
    case keepLocal
    /// The disk text replaces the editor text.
    case useDisk
}

/// What the app is told about.
public enum EditorEvent: Sendable, Equatable {
    case dirtyChanged(Bool)
    case saveRequested(SaveRequest)
    case externalChangeMerged(TextDiff)
    case conflictDetected(ExternalConflict)
}

/// The model of one open note: whether it has unsaved changes, when to save, and what to do with a change on
/// disk. It does not write files (docs/01: the app does that through `VaultKit`); it asks with
/// `EditorEvent.saveRequested` and learns the result with `didSave(_:)`.
@MainActor
public final class EditorSession {
    /// Called for every event. Set it before the editor shows.
    public var onEvent: ((EditorEvent) -> Void)?
    /// The search in the text of the note (⌘F).
    public let find = EditorFind()
    /// Called after every change of the text: an edit of the user, a change merged from disk, a conflict
    /// settled with the text from disk, another note opened. Read `text` to get it (for the preview).
    public var onTextChange: (() -> Void)?
    /// Turns pasted or dropped files and images into the text to insert (the link of the stored attachment); `nil`:
    /// not handled. Without it no attachments. iOS loads first (``attachmentItemHandler``, `true` for a drop).
    public var attachmentProvider: ((EditorAttachment) -> String?)?
    public var attachmentPicker: (() -> Void)?
    /// Whether ``attachmentPicker`` has a picker to show; `nil`: a set one counts. Without: no "Attachment…".
    public var hasAttachmentPicker: (() -> Bool)?
    public var attachmentItemHandler: (([AttachmentItem], Bool) -> Void)?
    /// Opens the link that was ⌘-clicked (the second argument: in a new tab, ⌘⌥-click). Returns `false` when
    /// the link points nowhere, so the click is left to the text view. Without it ⌘-click does nothing special.
    public var linkOpener: ((EditorLink, Bool) -> Bool)?
    /// Shows the notes with a tag of the text (its name without `#`); nil where there is nothing to search.
    public var tagOpener: ((String) -> Void)?
    var textTagCache: (text: String, tags: [TextTag])?
    /// Tells how a link resolves. Links that point nowhere are underlined with dashes, ambiguous ones are
    /// orange (docs/03). Call ``linkStatesDidChange()`` when the answers change (a note was renamed).
    public var linkStateProvider: ((EditorLink) -> EditorLinkState)?
    /// The suggestions for the `[[` the caret is in; empty hides the list. Without it there is no list.
    public var suggestionProvider: ((LinkCompletionContext) -> [LinkSuggestion])?
    /// A job for a list that takes long (`[[` by name), run off the main thread; `nil`: ``suggestionProvider``.
    public var deferredSuggestionProvider: ((LinkCompletionContext) -> (@Sendable () -> [LinkSuggestion])?)?
    /// The text is a CSV file: the directive lines of a table are its `#` lines at the top (docs/22).
    public var isCSVFile = false
    /// The names of the columns of the CSV file that a note embeds, by the target as written in the embed; `nil`
    /// when the file cannot be read. Without it the lines of a comment above an embed have no hints.
    public var tableHeaderProvider: ((String, Bool) -> [String]?)?
    /// The tags of the vault with their counts, for the suggestions after `#` (docs/03). Without it the list
    /// has no tags.
    public var tagProvider: (() -> [EditorTag])?
    private var tagCache: (tags: [EditorTag], index: TagIndex)?
    /// The badges the vault uses already, the best first; the slash menu offers them.
    public var badgeProvider: (() -> [EditorBadge])?

    /// The prepared tags; rebuilt only when the provider returns other tags than the last time.
    private func tagIndex() -> TagIndex {
        let tags = tagProvider?() ?? []
        if let cache = tagCache, cache.tags == tags { return cache.index }
        let index = TagIndex(tags)
        tagCache = (tags, index)
        return index
    }
    /// The templates of the vault for the slash menu (`SlashMenu`); without it there is no such command.
    public var templateProvider: (() -> [SlashTemplate])?
    /// The edit that inserts the template at `path` into the given text over the given range (the app fills in its
    /// variables and merges its properties); `nil` when the template cannot be read.
    public var templateEdit: ((String, String, NSRange) -> TextEdit?)?
    /// Called after a suggestion was put into the text (to create the note of a "create" suggestion).
    public var suggestionAccepted: ((LinkSuggestion) -> Void)?

    /// Makes what the buffer shows from a text of the file (the stable ID, docs/02). What it adds is no edit: the note
    /// stays saved, nothing is written until the user edits, and the baseline stays the text of the file.
    public var prepare: ((String) -> String)?

    /// The text the editor is opened with; the buffer gets it when it is attached for the first time.
    public private(set) var initialText: String
    /// The text of the file as far as the editor knows: the text it was opened or last saved with, or the
    /// last text merged from disk.
    public private(set) var baseline: String
    public private(set) var isDirty = false
    /// Counts the edits of the user.
    public private(set) var revision = 0
    /// Set from the detection of a conflict until `resolveConflict(_:)`; no autosave meanwhile.
    public private(set) var conflict: ExternalConflict?
    /// The selection of the text view, for the outline, the status bar and the like.
    public internal(set) var selection = NSRange(location: 0, length: 0) { didSet { updateCursor() } }
    /// The line and column of the caret; ``onCursorChange`` hears its moves.
    public internal(set) var cursor = EditorCursor()
    public var onCursorChange: ((EditorCursor) -> Void)?
    /// Follows the edits of the view, so a move of the caret does not read the text.
    var lines = LineIndex()
    /// The conflicts Git left in the text, as far as the editor knows them (empty before a view shows the note, and for a
    /// diagram source). Kept by the highlighter; `onMergeConflictsChange` hears when their lines change.
    public internal(set) var mergeConflicts: [MergeConflict] = [] {
        didSet { onMergeConflictsChange?(mergeConflicts) }
    }
    public var onMergeConflictsChange: (([MergeConflict]) -> Void)?
    private var pendingRevealLine: EditorLine?
    private(set) var pendingCaret: CaretTarget?
    var pendingJump: (@MainActor (any EditorBuffer) -> Void)?

    weak var buffer: (any EditorBuffer)?
    /// The text of the buffer that was taken away (`detach()`), for the next one.
    var detachedText: String?
    private var generation = 0
    /// The last edit came from undo or redo: the save does not repair the stable ID (``repairForSave()``).
    private(set) var lastEditUndid = false
    private let autosaveDelay: Duration
    private let maxDelay: Duration
    private let clock: any Clock<Duration>
    private var debounceTask: Task<Void, Never>?
    private var maxWaitTask: Task<Void, Never>?
    private(set) var inFlight: SaveRequest?
    /// The write in progress was overtaken (a conflict, a change from disk): its result says nothing about the
    /// text the editor has now.
    private var inFlightIsStale = false
    private var nextToken = 0
    private var flushAfterSave = false

    /// - Parameters:
    ///   - autosaveDelay: how long after the last edit the note is saved.
    ///   - maxDelay: the longest a note stays unsaved while the user keeps typing.
    ///   - prepare: makes what the buffer shows from a text of the file (``prepare``).
    public init(
        text: String, autosaveDelay: Duration = .seconds(1), maxDelay: Duration = .seconds(10),
        clock: any Clock<Duration> = ContinuousClock(), prepare: ((String) -> String)? = nil
    ) {
        self.prepare = prepare
        initialText = prepare?(text) ?? text
        baseline = text
        self.autosaveDelay = autosaveDelay
        self.maxDelay = maxDelay
        self.clock = clock
        find.session = self
    }

    /// The text as it is now: the buffer's, or what the last buffer had when it went away.
    public var text: String { buffer?.text ?? detachedText ?? initialText }

    /// Replaces the text by `updated` (computed by somebody else from the current text, docs/07): one edit of the
    /// user, saved and undoable. Returns `false`, and changes nothing, when the text is the same.
    @discardableResult
    public func applyTextChange(to updated: String) -> Bool { replaceText(with: updated, byApp: false) }

    func replaceText(with updated: String, byApp: Bool) -> Bool {
        guard let buffer else {
            guard !currentText.utf8.elementsEqual(updated.utf8) else { return false }
            detachedText = updated
            userDidEdit()
            return true
        }
        guard !buffer.text.utf8.elementsEqual(updated.utf8) else { return false }  // By bytes, not `==`.
        let caret = min(selection.location, (updated as NSString).length)
        let edit = TextEdit.replacing(buffer.text, with: updated, selection: NSRange(location: caret, length: 0))
        if byApp { buffer.applyAppEdit(edit) } else { buffer.applyUserEdit(edit) }
        return true
    }

    /// Connects the text view. A first one shows `initialText`; one that replaces another shows what the other
    /// has (the edits are not lost when the view is created again).
    public func attach(_ buffer: any EditorBuffer) {
        let text = currentText
        self.buffer = buffer
        detachedText = nil
        lines = LineIndex()
        buffer.load(text)
        updateCursor()
        // The timers may have run out while no view was there (the save went out of the retained text); what
        // is still unsaved is waited for again.
        if isDirty, conflict == nil, inFlight == nil {
            scheduleAutosave()
            if maxWaitTask == nil { startMaxWait() }
        }
        if let line = pendingRevealLine {
            pendingRevealLine = nil
            reveal(line: line)
        }
        if let target = pendingCaret {
            pendingCaret = nil
            placeCaret(target)
        }
        if let action = pendingJump {
            pendingJump = nil
            action(buffer)
        }
    }

    /// The source line at the top after the user scrolled the editor (side by side with the preview, docs/09).
    public var onScroll: ((Double) -> Void)?

    /// Selects the 0-based `line` of the editor text and scrolls it into view (a heading of the outline). Before a
    /// text view is attached the request waits for it; a line beyond the end of the text selects the last line.
    public func reveal(line: EditorLine) {
        guard let buffer else {
            pendingRevealLine = line
            return
        }
        buffer.reveal(SourceJump.range(ofLines: line.value...line.value, in: buffer.text as NSString))
    }

    /// The same for a line of the file (opening a search result, a task of a view).
    public func reveal(line: DiskLine) { reveal(line: editorLine(line)) }

    /// Puts the caret (no selection) at `target` and gives the keyboard to the editor, so that typing goes on
    /// there (a new daily note). Before a text view is attached the request waits for it.
    public func placeCaret(_ target: CaretTarget) {
        guard let buffer else {
            pendingCaret = target
            return
        }
        buffer.beginWriting(at: caretOffset(target, in: buffer.text as NSString))
    }

    func caretOffset(_ target: CaretTarget, in text: NSString) -> Int {
        switch target {
        case .line(let line): CaretTarget.offset(ofLine: editorLine(line).value, in: text)
        case .end: text.length
        }
    }

    /// The text of the note now: the buffer's, or the retained one while no view is attached.
    var currentText: String { buffer?.text ?? detachedText ?? initialText }

    // MARK: Links

    /// The links of the text that point nowhere or are ambiguous, with their state (for the underline).
    public func linkStates() -> [(link: EditorLink, state: EditorLinkState)] {
        guard let provider = linkStateProvider else { return [] }
        return EditorLinks.links(in: text).compactMap { link in
            let state = provider(link)
            return state == .resolved ? nil : (link, state)
        }
    }

    /// The answers of ``linkStateProvider`` changed.
    public func linkStatesDidChange() {
        buffer?.linksDidChange()
    }

    /// The suggestions for the caret at `caret`, with the context they belong to; `nil` for none. Links need the
    /// `suggestionProvider`; `every …` and `#tag` are suggested by the session itself (tags from `tagProvider`).
    /// A suggestion that is what was typed already is left out, so Return after it still breaks the line.
    public func suggestions(at caret: Int) -> (context: LinkCompletionContext, suggestions: [LinkSuggestion])? {
        guard let context = completionContext(at: caret) else { return nil }
        var found: [LinkSuggestion]
        switch context.stage {
        case .recurrence:
            // A valid recurrence that is typed already (`every mon`) is not offered anything: Return must keep it
            // (and break the line), not replace it with the first longer match (`month`).
            guard !TokenCompletion.isCompleteRecurrence(context.query) else { return nil }
            found = TokenCompletion.recurrenceSuggestions(query: context.query)
        case .tag:
            found = tagIndex().suggestions(query: context.query)
        case .calloutClass:
            guard let buffer else { return nil }
            found = CalloutCompletion.suggestions(
                query: context.query, written: CalloutCompletion.written(in: buffer.text as NSString, caret: caret))
        case .badge: found = BadgeCompletion.suggestions(query: context.query)
        case .tableDirective:
            found =
                buffer.map {
                    TableDirectiveCompletion.suggestions(in: $0.text as NSString, context: context, isCSV: isCSVFile)
                } ?? []
        case .note, .heading, .block:
            guard let provider = suggestionProvider else { return nil }
            found = provider(context)
        case .slash:
            guard let buffer, let slash = slashContext(in: buffer.text as NSString, caret: caret) else { return nil }
            found = slashSuggestions(slash)
        }
        if context.stage == .recurrence || context.stage == .tag || context.stage == .calloutClass {
            found.removeAll { $0.insertText == context.query }
        }
        return found.isEmpty ? nil : (context, found)
    }

    /// Puts a suggestion into the text like a typed edit (undoable); the caret goes behind the link.
    public func accept(_ suggestion: LinkSuggestion, in context: LinkCompletionContext) {
        guard let buffer else { return }
        if acceptedByEditor(suggestion, in: context, buffer: buffer) { return }
        buffer.applyCommand(LinkCompletion.edit(accepting: suggestion, in: context))
        suggestionAccepted?(suggestion)
    }

    /// The text view goes away: the session keeps its text for the next one.
    public func detach() {
        pendingJump = nil
        guard let buffer else { return }
        detachedText = buffer.text
        self.buffer = nil
    }

    /// The text view `buffer` goes away: like ``detach()``, but only when it is the one attached. A view that
    /// is torn down after its successor was attached (another view of the same session) must not take the
    /// successor's buffer away.
    public func detach(_ buffer: any EditorBuffer) {
        guard self.buffer === buffer else { return }
        detach()
    }

    /// Opens other content in the same editor (the file was replaced, or another note is shown).
    public func open(text: String) {
        pendingJump = nil
        cancelTimers()
        generation += 1
        initialText = prepared(text)
        detachedText = nil
        baseline = text
        inFlight = nil
        inFlightIsStale = false
        conflict = nil
        flushAfterSave = false
        setDirty(false)
        buffer?.load(initialText)
        textChanged()
    }

    // MARK: Edits and saving

    /// The platform calls this after every edit of the user; `undoing` when undo or redo made it.
    public func userDidEdit(undoing: Bool = false) {
        lastEditUndid = undoing
        revision += 1
        setDirty(true)
        textChanged()
        guard conflict == nil else { return }
        if maxWaitTask == nil { startMaxWait() }
        scheduleAutosave()
    }

    /// Saves now when there are unsaved changes (the window loses focus, the note closes, ⌘S).
    public func flush() {
        requestSave(.flush)
    }

    /// The app wrote `saved` to disk by itself, without a `SaveRequest` (the note is closing, or a rename is
    /// about to rewrite the file): when that is the text of the editor, nothing is unsaved any more and no
    /// autosave is left to write the text over what the app does to the file next.
    public func didWriteDirectly(_ saved: String) {
        guard saved == text else { return }
        cancelTimers()
        flushAfterSave = false
        baseline = saved
        // A write that is still out is older than this one: its result must not become the baseline again.
        overtakeWrite()
        setDirty(false)
    }

    /// The app wrote `request` to disk.
    public func didSave(_ request: SaveRequest) {
        guard request.generation == generation, inFlight == request else { return }
        let overtaken = inFlightIsStale
        inFlight = nil
        inFlightIsStale = false
        if overtaken {
            // A conflict or a change from disk came while the write was out: its result does not say what the
            // disk has now. What is still unsaved goes out again (not during a conflict, `resolveConflict`
            // decides then).
            let reason: SaveRequest.Reason = flushAfterSave ? .flush : .autosave
            flushAfterSave = false
            if conflict == nil { requestSave(reason) }
            return
        }
        baseline = request.text
        if request.revision == revision {
            cancelTimers()
            setDirty(false)
        } else if isDirty, conflict == nil {
            // Edits made during the write: the waiting starts again.
            scheduleAutosave()
            if maxWaitTask == nil { startMaxWait() }
        }
        if flushAfterSave {
            flushAfterSave = false
            requestSave(.flush)
        }
    }

    /// The app could not write `request`. The changes stay unsaved and the save is tried again.
    public func saveFailed(_ request: SaveRequest) {
        guard request.generation == generation, inFlight == request else { return }
        inFlight = nil
        inFlightIsStale = false
        flushAfterSave = false
        if isDirty, conflict == nil {
            scheduleAutosave()
            if maxWaitTask == nil { startMaxWait() }
        }
    }

    private func requestSave(_ reason: SaveRequest.Reason) {
        guard isDirty, conflict == nil else { return }
        guard inFlight == nil else {
            // The write in progress is not the latest text: save once more when it finishes.
            if reason == .flush { flushAfterSave = true }
            return
        }
        repairForSave()
        cancelTimers()
        nextToken += 1
        let request = SaveRequest(
            text: currentText, revision: revision, generation: generation, token: nextToken, reason: reason)
        inFlight = request
        inFlightIsStale = false
        onEvent?(.saveRequested(request))
    }

    /// The state of the note changed in a way that makes the result of a write in progress meaningless.
    private func overtakeWrite() {
        if inFlight != nil { inFlightIsStale = true }
    }

    private func scheduleAutosave() {
        debounceTask?.cancel()
        let delay = autosaveDelay
        let clock = clock
        debounceTask = Task { [weak self] in
            guard (try? await clock.sleep(for: delay)) != nil, !Task.isCancelled else { return }
            self?.requestSave(.autosave)
        }
    }

    private func startMaxWait() {
        maxWaitTask?.cancel()
        let delay = maxDelay
        let clock = clock
        maxWaitTask = Task { [weak self] in
            guard (try? await clock.sleep(for: delay)) != nil, !Task.isCancelled else { return }
            // It has run out; the next edit starts a new one.
            self?.maxWaitTask = nil
            self?.requestSave(.autosave)
        }
    }

    private func cancelTimers() {
        debounceTask?.cancel()
        maxWaitTask?.cancel()
        debounceTask = nil
        maxWaitTask = nil
    }

    private func setDirty(_ value: Bool) {
        guard isDirty != value else { return }
        isDirty = value
        onEvent?(.dirtyChanged(value))
    }

    // MARK: Changes on disk

    /// The file on disk is known to hold `disk`, the text of the editor in its saved form (for example with the final
    /// newline added): it becomes the baseline, so that later reports of the same file are recognized, while the
    /// buffer is left as it is.
    public func acknowledgeDisk(_ disk: String) {
        baseline = disk
    }

    /// The app itself changed the file to `disk` (not the editor: a view, a link refactor) and `merged` is the text
    /// of the editor with that change made in it. The buffer takes `merged` as one edit of the user (so it is saved
    /// and can be undone) and `disk` becomes the baseline: that change is known, not a conflict. Returns `false`
    /// during a conflict, which has to be settled first.
    @discardableResult
    public func absorbOwnChange(disk: String, merged: String) -> Bool {
        guard conflict == nil else { return false }
        applyTextChange(to: merged)
        baseline = disk
        overtakeWrite()
        return true
    }

    /// The app read a file that changed outside the editor. Without unsaved changes the new text goes into the
    /// buffer (as the smallest replacement, so the caret stays), with them it is a conflict.
    @discardableResult
    public func externalChange(_ disk: String) -> ExternalChangeResult {
        let local = buffer?.text ?? detachedText ?? initialText
        if Self.same(disk, local) || (!isDirty && Self.same(prepared(disk), local)) {
            // The disk has what the editor has: nothing is unsaved, and an open conflict is gone.
            baseline = disk
            conflict = nil
            overtakeWrite()
            if inFlight == nil { cancelTimers() }
            setDirty(false)
            return .unchanged
        }
        // The echo of our own write, or nothing new.
        // The text of a write that was overtaken is not an echo: the disk changed under a conflict or a merge.
        let echo = inFlightIsStale ? nil : inFlight?.text
        if Self.same(disk, baseline) || echo.map({ Self.same(disk, $0) }) == true {
            if conflict != nil, Self.same(disk, baseline) {
                // The disk went back to the text the editor started from: no conflict, saving continues.
                conflict = nil
                overtakeWrite()
                if isDirty {
                    scheduleAutosave()
                    if maxWaitTask == nil { startMaxWait() }
                }
            }
            return .unchanged
        }
        if !isDirty {
            let target = prepared(disk)
            let diff =
                TextDiff.between(local, target) ?? TextDiff(range: NSRange(location: 0, length: 0), replacement: "")
            if let buffer {
                buffer.replace(diff.range, with: diff.replacement)
            } else {
                // No view now: the next one shows the new text.
                detachedText = target
            }
            baseline = disk
            overtakeWrite()
            onEvent?(.externalChangeMerged(diff))
            textChanged()
            return .merged(diff)
        }
        let found = ExternalConflict(base: baseline, local: local, disk: disk)
        conflict = found
        overtakeWrite()
        cancelTimers()
        onEvent?(.conflictDetected(found))
        return .conflict(found)
    }

    /// Whether two texts are the same scalars. `String ==` also treats canonically equivalent text (NFC and NFD)
    /// as equal and would hide a change that only recomposes characters.
    private static func same(_ first: String, _ second: String) -> Bool {
        first.unicodeScalars.elementsEqual(second.unicodeScalars)
    }

    /// Settles a conflict. Saving continues afterwards.
    public func resolveConflict(_ resolution: ConflictResolution) {
        guard let found = conflict else { return }
        conflict = nil
        baseline = found.disk
        overtakeWrite()
        switch resolution {
        case .keepLocal:
            scheduleAutosave()
            startMaxWait()
        case .useDisk:
            let target = prepared(found.disk)
            if let buffer {
                if let diff = TextDiff.between(buffer.text, target) {
                    buffer.replace(diff.range, with: diff.replacement)
                }
            } else {
                detachedText = target
            }
            cancelTimers()
            setDirty(false)
            textChanged()
        }
    }
}
