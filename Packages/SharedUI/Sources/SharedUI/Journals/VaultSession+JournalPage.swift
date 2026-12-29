import Foundation

extension VaultSession {
    /// Shows the page of a journal in the middle column, in a tab like a view of tasks.
    public func showJournal(atPath path: String) { openInTab(.journal(path)) }

    /// The journal whose page the middle column shows.
    public var shownJournalPath: String? {
        openAttachmentPath == nil ? activeTab?.view?.journalPath : nil
    }
}
