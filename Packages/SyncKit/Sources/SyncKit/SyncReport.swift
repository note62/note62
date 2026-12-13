import Foundation

/// What one run of ``SyncEngine/sync()`` did.
public struct SyncReport: Sendable, Equatable {
    public struct Move: Sendable, Equatable {
        public var from: String
        public var to: String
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
    public var moved: [Move] = []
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
    /// Paths still changing on the remote side while the run tried to write them; the next run decides again.
    public var deferred: [String] = []
    /// What the remote listing of this run left out (see ``ListingIssue``). An incremental listing reports only what
    /// it saw, so a caller that keeps the list between runs replaces it only when ``listingWasComplete``.
    public var listingIssues: [ListingIssue] = []
    /// The listing of this run covered the whole remote tree.
    public var listingWasComplete = true
    /// The saved state was unreadable or belonged to another remote, so everything was compared by content.
    public var stateWasReset = false

    public init() {}

    /// True when nothing was transferred, moved, merged or resolved.
    public var madeNoChanges: Bool {
        uploaded.isEmpty && downloaded.isEmpty && deletedRemote.isEmpty && deletedLocal.isEmpty && moved.isEmpty
            && merged.isEmpty && conflicts.isEmpty
    }
}
