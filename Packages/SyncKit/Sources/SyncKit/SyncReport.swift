import Foundation

/// What one run of ``SyncEngine/sync()`` did.
public struct SyncReport: Sendable, Equatable {
    public struct Move: Sendable, Equatable {
        public var from: String
        public var to: String
        /// The move was made on the server by this device (a local rename that was passed on), not here.
        public var wasUploaded = false
    }

    public struct Conflict: Sendable, Equatable {
        /// The file in conflict; the local version stays there.
        public var path: String
        /// Where the other (remote) version was saved.
        public var copyPath: String
    }

    public struct Failure: Sendable, Equatable {
        public var path: String
        public var message: String
    }

    public var uploaded: [String] = []
    public var downloaded: [String] = []
    public var deletedRemote: [String] = []
    /// Moved to the vault trash because they were deleted remotely.
    public var deletedLocal: [String] = []
    /// Starter files of a new vault (the welcome note) that were still untouched when the vault was joined to a
    /// server that already holds files: moved to the vault trash instead of being uploaded.
    public var removedStarterFiles: [String] = []
    /// Local files moved to the vault trash because the user chose the server's content on the first run
    /// (``FirstSyncMode/useServer``).
    public var trashedForServer: [String] = []
    public var moved: [Move] = []
    /// Folders made on the server or here, and folders deleted there or here, because the other side did so (#982).
    public var foldersCreatedRemote: [String] = []
    public var foldersCreatedLocal: [String] = []
    public var foldersDeletedRemote: [String] = []
    public var foldersDeletedLocal: [String] = []
    /// Text files whose concurrent changes were merged automatically (diff3).
    public var merged: [String] = []
    public var conflicts: [Conflict] = []
    /// Not synchronized because they are over the size limit.
    public var skipped: [String] = []
    /// Groups of paths that differ only in letter case. A case-insensitive volume keeps them as one file, so
    /// they are left alone (neither downloaded, uploaded nor deleted) until the user renames one of them.
    public var collisions: [[String]] = []
    /// Paths that failed for a reason that concerns only them; the rest of the run went on.
    public var failed: [Failure] = []
    /// Paths still changing on the remote side while the run tried to write them, and folders whose new spelling
    /// waits for the old one to go (a rename only in case); the next run decides again.
    public var deferred: [String] = []
    /// Files that are not synchronized because their content is not on this device (iCloud Drive and other providers,
    /// docs/06): new here and never sent, changed here, or waiting for the download of a change of the server. A file
    /// that is in sync and only has no content here is not listed.
    public var notDownloaded: [String] = []
    /// Readable files whose encrypted twin arrived (a note or attachment locked on another device), erased without
    /// the trash and the history.
    public var lockErased: [String] = []
    /// Files of the lock transition that could not be finished yet (the keys are missing); they are neither
    /// uploaded nor deleted until a later run.
    public var lockDeferred: [String] = []
    /// Those of ``lockDeferred`` whose readable file is still on the server because the adapter did not delete it
    /// (with the error of the deletion).
    public var lockRefused: [Failure] = []
    /// Lock journal files that could not be transferred. They never fail the run: notes sync without them.
    public var lockJournalFailures: [Failure] = []
    /// Marks of journals (`.note62/journals/`) that could not be transferred, mostly by a server that does not accept
    /// them yet: the journals are not synchronized. They never fail the run.
    public var journalFailures: [Failure] = []
    /// The server refused a mark it does not have, as a `note62d` from before the journals does: it needs an update.
    public var journalsRefused = false
    /// What the remote listings left out, as the state knows it after this run (see ``ListingIssue``): a complete
    /// listing replaces it, an incremental one only adds to it.
    public var listingIssues: [ListingIssue] = []
    /// The listing of this run covered the whole remote tree.
    public var listingWasComplete = true
    /// The saved state was unreadable or belonged to another remote, so everything was compared by content.
    public var stateWasReset = false
    /// Why this run got no answer about the shared ID of the vault (#1026): the kind of error of
    /// ``SharedVaultID/resolve(local:adapter:)`` (``SharedVaultID/reason(_:)``), no path and no name. It never
    /// fails the run; the next run asks again.
    public var sharedVaultIDFailure: String?

    public init() {}

    /// True when nothing was transferred, moved, merged or resolved.
    public var madeNoChanges: Bool {
        uploaded.isEmpty && downloaded.isEmpty && deletedRemote.isEmpty && deletedLocal.isEmpty && moved.isEmpty
            && merged.isEmpty && conflicts.isEmpty && lockErased.isEmpty
            && removedStarterFiles.isEmpty && foldersCreatedRemote.isEmpty && foldersCreatedLocal.isEmpty
            && foldersDeletedRemote.isEmpty && foldersDeletedLocal.isEmpty
            && trashedForServer.isEmpty
    }
}
