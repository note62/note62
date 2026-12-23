import Foundation
import Observation

/// What the search of a note looks in.
public enum FindTarget: Sendable, Equatable {
    /// The text of the editor: all the options, replacing.
    case editor
    /// The rendered preview, when the editor is not on screen: the web view searches (no count, no options but the
    /// case, no replacing).
    case preview
}

/// The search in the text of one note (⌘F): what is searched for, the matches, the one the user is at, and the
/// replacing. The bar shows it, the menu drives it. The matching itself is `TextSearch`; the text view only shows
/// the matches (`EditorBuffer.showSearchMatches`) and applies the edits, so a replacing is an ordinary edit that
/// ⌘Z undoes in one step.
@MainActor @Observable
public final class EditorFind {
    public var isVisible = false
    /// The row with the replacement is open.
    public var showsReplace = false
    public var query = "" {
        didSet { if query != oldValue, !isSettingBoth { queryDidChange() } }
    }
    public var replacement = ""
    public var options = SearchOptions() {
        didSet { if options != oldValue, !isSettingBoth { queryDidChange() } }
    }
    public var target = FindTarget.editor {
        didSet { if target != oldValue { targetDidChange() } }
    }
    /// The matches in the text of the editor, in order.
    public private(set) var matches: [NSRange] = []
    /// The match the user is at: an index into `matches`.
    public private(set) var current: Int?
    /// The query is a regular expression that does not compile.
    public private(set) var isInvalid = false
    /// Whether the last search of the preview found something; `nil` before any.
    public private(set) var previewFound: Bool?
    /// Bumped to ask the bar to focus the field of the query (⌘F again while the bar is open).
    public private(set) var focusRequest = 0
    /// Whether the editor accepts changes (a read-only note searches but does not replace). The text view sets it.
    public var isEditable = true {
        didSet { if !canReplace { showsReplace = false } }
    }
    /// Searches the rendered preview: the query, whether the case matters, whether to go backward; returns whether
    /// something was found. The app sets it where there is a preview.
    /// Gives the keyboard to the preview (the bar was closed while only the preview is on screen).
    @ObservationIgnored public var focusPreview: (@MainActor () -> Void)?
    @ObservationIgnored public var previewSearch: (@MainActor (String, Bool, Bool) async -> Bool)?

    @ObservationIgnored weak var session: EditorSession?
    @ObservationIgnored private var isSettingBoth = false

    public init() {}

    /// Replacing is possible: the editor shows the text and accepts changes.
    public var canReplace: Bool { isEditable && target == .editor }

    private var buffer: (any EditorBuffer)? { session?.buffer }

    // MARK: Showing

    /// ⌘F (or ⌥⌘F with `replace`): shows the bar and focuses the field of the query. A read-only note gets no
    /// replacing.
    public func open(replace: Bool = false) {
        isVisible = true
        if replace && canReplace { showsReplace = true }
        focusRequest += 1
        refresh(selecting: true)
    }

    /// Esc: hides the bar and gives the keyboard back to the editor.
    public func close() {
        guard isVisible else { return }
        isVisible = false
        previewTask?.cancel()
        buffer?.showSearchMatches([], current: nil)
        // With only the preview on screen the editor is hidden: the keyboard must not go to it.
        if target == .preview { focusPreview?() } else { buffer?.focusEditor() }
    }

    /// The query and the options at once, searched once (the system find panel gives both). The same ones again
    /// search the text as it is now.
    public func search(_ newQuery: String, options newOptions: SearchOptions) {
        isSettingBoth = true
        options = newOptions
        query = newQuery
        isSettingBoth = false
        queryDidChange()
    }

    // MARK: Going through the matches

    public func next() { move(forward: true) }

    public func previous() { move(forward: false) }

    private func move(forward: Bool) {
        guard !query.isEmpty else {
            open()
            return
        }
        if target == .preview {
            searchPreview(backwards: !forward)
            return
        }
        refresh(selecting: false)
        let selection = buffer?.currentSelection() ?? NSRange(location: 0, length: 0)
        guard let index = TextSearch.neighbor(of: selection, in: matches, forward: forward) else { return }
        select(index)
    }

    private func select(_ index: Int) {
        current = index
        buffer?.reveal(matches[index])
        showMatches()
    }

    // MARK: Replacing

    /// Replaces the match that is selected in the text and goes to the next one. The matches are found again first
    /// (the text may have been typed in since), and when the selection is not a match (the caret was moved) it
    /// only goes to the next match from the caret: nothing is replaced blindly.
    public func replaceCurrent() {
        guard canReplace, let buffer, let session else { return }
        refresh(selecting: false)
        let selection = buffer.currentSelection() ?? NSRange(location: 0, length: 0)
        guard let index = matches.firstIndex(of: selection) else {
            if let next = TextSearch.start(from: selection.location, in: matches) { select(next) }
            return
        }
        let range = matches[index]
        guard
            let text = TextSearch.replacement(
                for: range, query: query, template: replacement, in: session.text, options: options)
        else { return }
        let caret = range.location + (text as NSString).length
        buffer.applyCommand(
            TextEdit(range: range, replacement: text, selection: NSRange(location: caret, length: 0)))
        refresh(selecting: true)
    }

    /// Replaces all the matches in one edit (one step of the undo history).
    public func replaceAll() {
        guard canReplace, let buffer, let session,
            let result = TextSearch.replaceAll(query, with: replacement, in: session.text, options: options)
        else { return }
        buffer.applyCommand(result.edit)
        refresh(selecting: false)
    }

    // MARK: Following the text

    /// The text changed (typing, undo, a change from disk): the matches are found again. Nothing moves.
    public func textDidChange() {
        guard isVisible, target == .editor else { return }
        refresh(selecting: false)
    }

    /// The user moved the selection: the match the bar is at is the one that is selected, if any.
    public func selectionDidChange() {
        guard isVisible, target == .editor else { return }
        let selection = buffer?.currentSelection() ?? NSRange(location: 0, length: 0)
        let index = matches.firstIndex(of: selection)
        guard index != current else { return }
        current = index
        showMatches()
    }

    private func queryDidChange() {
        previewFound = nil
        guard isVisible else { return }
        if target == .preview {
            searchPreview(backwards: false)
        } else {
            refresh(selecting: true)
        }
    }

    private func targetDidChange() {
        previewFound = nil
        if target == .editor { previewTask?.cancel() }
        if target == .editor { showsReplace = showsReplace && canReplace }
        if isVisible { refresh(selecting: false) }
    }

    /// Finds the matches again. With `selecting` the user is taken to the first one from the caret on.
    private func refresh(selecting: Bool) {
        guard target == .editor, let session else {
            matches = []
            current = nil
            isInvalid = false
            // The query that came with the bar is searched in the preview now.
            if target == .preview, isVisible { searchPreview(backwards: false) }
            return
        }
        switch TextSearch.search(query, in: session.text, options: options) {
        case .invalidPattern:
            matches = []
            current = nil
            isInvalid = true
        case .matches(let found):
            matches = found
            isInvalid = false
            let selection = buffer?.currentSelection() ?? NSRange(location: 0, length: 0)
            if selecting {
                current = TextSearch.start(from: selection.location, in: found)
                if let current { buffer?.reveal(found[current]) }
            } else {
                current = found.firstIndex(of: selection)
            }
        }
        showMatches()
    }

    private func showMatches() {
        guard isVisible else { return }
        buffer?.showSearchMatches(matches, current: current.map { matches[$0] })
    }

    /// The search of the preview that is running; a new one, closing the bar and leaving the note cancel it, so
    /// that a search that waited for a render never lands in the note that is shown by then.
    @ObservationIgnored var previewTask: Task<Void, Never>?

    private func searchPreview(backwards: Bool) {
        previewTask?.cancel()
        guard let previewSearch, !query.isEmpty else { return }
        let query = query
        let caseSensitive = options.caseSensitive
        previewTask = Task { @MainActor in
            let found = await previewSearch(query, caseSensitive, backwards)
            guard !Task.isCancelled, query == self.query else { return }
            previewFound = found
        }
    }

    /// The note is left (the preview is shared with the next one): no search of this note goes on, and the preview
    /// is not touched any more.
    public func detachPreview() {
        previewTask?.cancel()
        previewTask = nil
        previewSearch = nil
        focusPreview = nil
    }
}

/// The find panel of the system (iOS), which the text view owns. On the Mac the bar of the app is used instead.
extension EditorSession {
    public func presentFindPanel(replace: Bool = false) { buffer?.presentFindPanel(replace: replace) }

    /// ⌘G (`forward`) and ⇧⌘G.
    public func findAgain(forward: Bool) { buffer?.findAgain(forward: forward) }

    public func dismissFindPanel() { buffer?.dismissFindPanel() }
}
