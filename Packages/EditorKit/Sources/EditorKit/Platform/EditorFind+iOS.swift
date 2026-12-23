#if canImport(UIKit) && !canImport(AppKit)
import UIKit

/// The system find panel over the search of the note (`EditorFind`): the panel only asks and shows the count, the
/// matching and the replacing are those of the Mac, so a replacing is an edit like typing (one step of undo).
final class NoteFindSession: UIFindSession {
    private let editorSession: EditorSession

    private var find: EditorFind { editorSession.find }

    init(session: EditorSession) {
        editorSession = session
        super.init()
    }

    override var resultCount: Int { find.matches.count }

    override var highlightedResultIndex: Int { find.current ?? NSNotFound }

    /// Nothing is replaced in a note with a conflict: the user decides about the two versions first.
    override var supportsReplacement: Bool { find.canReplace && editorSession.conflict == nil }

    override var allowsReplacementForCurrentlyHighlightedResult: Bool { supportsReplacement && find.current != nil }

    override func performSearch(query: String, options: UITextSearchOptions?) {
        find.search(query, options: Self.searchOptions(options))
    }

    override func highlightNextResult(in direction: UITextStorageDirection) {
        if direction == .backward { find.previous() } else { find.next() }
    }

    override func performSingleReplacement(
        query: String, replacementString: String, options: UITextSearchOptions?
    ) {
        guard supportsReplacement else { return }
        prepare(query, replacementString, options)
        find.replaceCurrent()
    }

    override func replaceAll(searchQuery: String, replacementString: String, options: UITextSearchOptions?) {
        guard supportsReplacement else { return }
        prepare(searchQuery, replacementString, options)
        find.replaceAll()
    }

    override func invalidateFoundResults() {
        find.search("", options: find.options)
    }

    private func prepare(_ query: String, _ replacement: String, _ options: UITextSearchOptions?) {
        let wanted = Self.searchOptions(options)
        if query != find.query || wanted != find.options { find.search(query, options: wanted) }
        find.replacement = replacement
    }

    private static func searchOptions(_ options: UITextSearchOptions?) -> SearchOptions {
        SearchOptions(
            caseSensitive: options.map { !$0.stringCompareOptions.contains(.caseInsensitive) } ?? false,
            wholeWord: options?.wordMatchMethod == .fullWord, wordStart: options?.wordMatchMethod == .startsWith)
    }
}

extension EditorController: UIFindInteractionDelegate {
    /// The most matches that are drawn (as on the Mac).
    private static let markedMatchLimit = 2000

    func findInteraction(_ interaction: UIFindInteraction, sessionFor view: UIView) -> UIFindSession? {
        NoteFindSession(session: core.session)
    }

    func findInteraction(_ interaction: UIFindInteraction, didBegin session: UIFindSession) {
        core.session.find.open()
    }

    func findInteraction(_ interaction: UIFindInteraction, didEnd session: UIFindSession) {
        core.session.find.close()
    }

    func presentFindPanel(replace: Bool) {
        let find = core.session.find
        findInteraction.searchText = find.query
        findInteraction.presentFindNavigator(showingReplace: replace && find.canReplace)
    }

    /// ⌘G and ⇧⌘G: with the panel closed it goes on with the last query, or opens the panel when there is none.
    func findAgain(forward: Bool) {
        if findInteraction.isFindNavigatorVisible {
            if forward { findInteraction.findNext() } else { findInteraction.findPrevious() }
        } else if core.session.find.query.isEmpty {
            presentFindPanel(replace: false)
        } else if forward {
            core.session.find.next()
        } else {
            core.session.find.previous()
        }
    }

    func dismissFindPanel() {
        guard findInteraction.isFindNavigatorVisible else { return }
        findInteraction.dismissFindNavigator()
    }

    /// The text or the selection changed: the matches and the count of the panel follow.
    func refreshFindPanel(textChanged: Bool) {
        guard findInteraction.isFindNavigatorVisible else { return }
        // After the edit is done: the delegate is called in the middle of it.
        Task { @MainActor [weak self] in
            guard let self else { return }
            if textChanged { core.session.find.textDidChange() } else { core.session.find.selectionDidChange() }
            findInteraction.updateResultCount()
        }
    }

    /// Draws the matches as a background of the text (rendering attributes of the layout: the text storage, the
    /// highlighting and the undo history are not touched). `current` gets a stronger one.
    func showSearchMatches(_ ranges: [NSRange], current: NSRange?) {
        guard let manager = textView.textLayoutManager else { return }
        manager.removeRenderingAttribute(.backgroundColor, for: manager.documentRange)
        let others = UIColor.systemYellow.withAlphaComponent(0.3)
        for range in ranges.prefix(Self.markedMatchLimit) where range != current {
            if let found = layoutRange(range) {
                manager.addRenderingAttribute(.backgroundColor, value: others, for: found)
            }
        }
        if let current, let found = layoutRange(current) {
            manager.addRenderingAttribute(
                .backgroundColor, value: UIColor.systemOrange.withAlphaComponent(0.6), for: found)
        }
    }

    func layoutRange(_ range: NSRange) -> NSTextRange? {
        guard let content = textView.textLayoutManager?.textContentManager,
            NSMaxRange(range) <= textView.textStorage.length,
            let start = content.location(content.documentRange.location, offsetBy: range.location),
            let end = content.location(start, offsetBy: range.length)
        else { return nil }
        return NSTextRange(location: start, end: end)
    }
}

extension EditorTextView {
    override func find(_ sender: Any?) { findHandler?(.open(replace: false)) }

    override func findAndReplace(_ sender: Any?) { findHandler?(.open(replace: true)) }

    override func findNext(_ sender: Any?) { findHandler?(.again(forward: true)) }

    override func findPrevious(_ sender: Any?) { findHandler?(.again(forward: false)) }
}

/// What the menu of the system (⌘F, ⌥⌘F, ⌘G, ⇧⌘G) asks of the editor.
enum FindCommand {
    case open(replace: Bool)
    case again(forward: Bool)
}
#endif
