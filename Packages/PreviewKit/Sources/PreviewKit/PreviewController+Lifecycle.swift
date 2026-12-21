import Foundation
import OSLog

/// The way of a document to the page, for finding a preview that stays empty in the log of a user (issue #858):
/// loading the page, the page being ready, a document sent and rendered, what was rendered being discarded. Only
/// numbers (revisions, loads) are written, never a text or a path.
///
/// `log stream --predicate 'subsystem == "com.note62.PreviewKit" && category == "preview-lifecycle"'`
/// (add `--level debug` for every render while typing).
extension PreviewController {
    static let lifecycleLog = Logger(subsystem: "com.note62.PreviewKit", category: "preview-lifecycle")

    func logLoad(_ load: Int) {
        let revision = documentRevision
        Self.lifecycleLog.notice("load \(load, privacy: .public) started, revision \(revision, privacy: .public)")
    }

    func logReady(hasDocument: Bool, sendsAgain: Bool) {
        let load = loadCount
        Self.lifecycleLog.notice(
            "load \(load, privacy: .public) ready, document: \(hasDocument, privacy: .public), sent again: \(sendsAgain, privacy: .public)"
        )
    }

    func logDiscard() {
        let (revision, generation) = (documentRevision, discardGeneration)
        Self.lifecycleLog.notice(
            "rendered resources discarded, revision \(revision, privacy: .public), generation \(generation, privacy: .public)"
        )
    }

    /// A document for a page that does not hold this note yet is a notice; the renders while typing are debug.
    func logDocumentSent(revision: Int, load: Int, isNewToPage: Bool) {
        let level: OSLogType = isNewToPage ? .default : .debug
        Self.lifecycleLog.log(
            level: level, "sent: revision \(revision, privacy: .public), load \(load, privacy: .public)")
    }

    func logDocumentRendered(revision: Int, load: Int, isNewToPage: Bool) {
        let level: OSLogType = isNewToPage ? .default : .debug
        let shown = isRevealed
        Self.lifecycleLog.log(
            level: level,
            "rendered: revision \(revision, privacy: .public), load \(load, privacy: .public), shown: \(shown, privacy: .public)"
        )
        // Where the page that now holds the note is (issue #1022): a render that is shown but not seen.
        if isNewToPage { logPlacement("rendered revision \(revision)") }
    }

    func logAnswerOfAReplacedPage(revision: Int, load: Int) {
        let current = loadCount
        Self.lifecycleLog.error(
            "revision \(revision, privacy: .public) answered by load \(load, privacy: .public), replaced by \(current, privacy: .public)"
        )
    }
}
