import Foundation

/// What a remote store can do. The engine adapts to it (see `docs/06-sync.md`, ADR 0003).
public struct SyncCapabilities: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// `write` honours ``WriteCondition`` (`If-Match`, `If-None-Match: *`) and answers
    /// ``SyncAdapterError/preconditionFailed(_:)`` instead of overwriting. Without it the engine checks the remote
    /// version with `stat` before every overwrite or delete (best effort, the window between the two remains).
    public static let conditionalWrite = SyncCapabilities(rawValue: 1 << 0)
    /// `list(since:)` understands a change token and returns only the changes since it (`note62d`, CloudKit).
    public static let changeToken = SyncCapabilities(rawValue: 1 << 1)
    /// Folders have an ETag that changes with their content, so unchanged subtrees can be skipped while listing.
    /// Purely an optimization inside the adapter; the engine never sees folders.
    public static let folderVersions = SyncCapabilities(rawValue: 1 << 2)
    /// `move` is cheaper than upload (WebDAV `MOVE`, S3 copy + delete, CloudKit field change).
    public static let serverSideMove = SyncCapabilities(rawValue: 1 << 3)
    /// ``RemoteFileInfo/contentHash`` is filled in listings, so the engine can compare content without downloading.
    public static let contentHash = SyncCapabilities(rawValue: 1 << 4)
    /// Folders are synchronized too, so that an empty one reaches the other devices (#982): listings name them in
    /// ``RemoteListing/folders``, and ``SyncAdapter/createFolder(_:)`` and ``SyncAdapter/deleteFolder(_:)`` work.
    public static let folders = SyncCapabilities(rawValue: 1 << 5)

    /// Everything a good server offers.
    public static let full: SyncCapabilities = [.conditionalWrite, .serverSideMove]
}

/// One file on the remote side.
public struct RemoteFileInfo: Sendable, Equatable {
    public var path: String
    /// ETag (WebDAV, S3) or record change tag (CloudKit). Compared as an opaque string, a weak prefix `W/` is ignored.
    public var version: String
    public var size: Int64
    /// SHA-256 of the content when the server knows it (see ``SyncCapabilities/contentHash``).
    public var contentHash: String?
    /// The version may not change when the content changes again: the server derives it from a time with a coarse
    /// resolution (an ETag from size and seconds, a weak ETag) and the file was written too recently to be sure.
    /// The engine then compares content before it trusts the version ("racy" remote entry, `docs/06-sync.md`).
    public var isRacy: Bool
    /// When the server got this content (`Last-Modified`, seconds since 1970), if a download says it. Not the time of
    /// the edit on the other device: the format does not carry that one.
    public var modified: Double?

    public init(
        path: String, version: String, size: Int64, contentHash: String? = nil, isRacy: Bool = false,
        modified: Double? = nil
    ) {
        self.path = path
        self.version = version
        self.size = size
        self.contentHash = contentHash
        self.isRacy = isRacy
        self.modified = modified
    }
}

/// Result of ``SyncAdapter/list(since:)``.
public struct RemoteListing: Sendable, Equatable {
    /// Files that exist (a complete listing) or were created or changed since the token (an incremental one).
    public var entries: [RemoteFileInfo]
    /// Paths deleted since the token. Always empty in a complete listing (absence means deletion there). A path
    /// stands for itself and for everything below it (a deleted folder).
    public var deleted: [String]
    /// Token for the next call, if the adapter supports tokens.
    public var token: String?
    /// True when `entries` is the whole remote tree. An adapter may answer a request with a token by a complete
    /// listing (token expired, first run).
    public var isComplete: Bool
    /// Folders of an incremental listing whose files are all in `entries`: a file known below such a folder that is
    /// not in `entries` is gone.
    public var completeFolders: [String]
    /// Folders that exist (a complete listing), or that were created since the token or lie in one of
    /// ``completeFolders`` (an incremental one). Filled only by an adapter with ``SyncCapabilities/folders``.
    public var folders: [String]

    public init(
        entries: [RemoteFileInfo], deleted: [String] = [], token: String? = nil, isComplete: Bool = true,
        completeFolders: [String] = [], folders: [String] = []
    ) {
        self.entries = entries
        self.deleted = deleted
        self.token = token
        self.isComplete = isComplete
        self.completeFolders = completeFolders
        self.folders = folders
    }
}

public struct RemoteFile: Sendable, Equatable {
    public var info: RemoteFileInfo
    public var data: Data

    public init(info: RemoteFileInfo, data: Data) {
        self.info = info
        self.data = data
    }
}

/// Precondition of a remote write.
public enum WriteCondition: Sendable, Equatable {
    /// The file must not exist (`If-None-Match: *`).
    case createOnly
    /// The file must still have this version (`If-Match`).
    case matches(version: String)
}

public enum SyncAdapterError: Error, Equatable, Sendable {
    /// The condition of a write, move or delete did not hold (HTTP 412): the remote side changed meanwhile.
    case preconditionFailed(String)
    case notFound(String)
    /// `move` destination exists (`Overwrite: F` gives 412 on WebDAV).
    case alreadyExists(String)
    /// Network is down, timeout, connection reset. The operation may or may not have been applied.
    case network(String)
    /// Server answered 5xx or something unexpected.
    case server(String)
    /// Authentication failed. The engine stops and reports it, retrying does not help.
    case unauthorized
    /// The file is over the limit of the server or a proxy.
    case tooLarge(String)
    /// The server refused this one request (HTTP 400, 403, 409, 423 ...) without a problem of the account or the
    /// connection: the file is reported as failed and the run goes on with the others.
    case rejected(String)

    /// Errors that end the whole run (the rest are per file).
    var abortsRun: Bool {
        switch self {
        case .network, .server, .unauthorized: return true
        case .preconditionFailed, .notFound, .alreadyExists, .tooLarge, .rejected: return false
        }
    }
}

/// A remote store of vault files: WebDAV, S3, CloudKit or the in-memory test double. Files are addressed by
/// vault-relative paths in NFC (`/`-separated). `write` and `move` create missing folders; only an adapter with
/// ``SyncCapabilities/folders`` lists folders and creates or deletes them on their own. Implementations are responsible for NFC normalization of names
/// and for hiding folders, quota and protocol details from the engine.
public protocol SyncAdapter: Sendable {
    /// Identifies the remote store (URL and root folder); a change of it resets the sync state.
    var identifier: String { get }
    var capabilities: SyncCapabilities { get }

    /// Lists the remote tree, or the changes since `token` when ``SyncCapabilities/changeToken`` is supported.
    func list(since token: String?) async throws -> RemoteListing
    /// The current state of one file, `nil` when it does not exist.
    func stat(_ path: String) async throws -> RemoteFileInfo?
    func read(_ path: String) async throws -> RemoteFile
    /// Writes a file under the condition. Without conditional support the condition is ignored by the adapter.
    func write(_ path: String, data: Data, condition: WriteCondition) async throws -> RemoteFileInfo
    /// Moves a file without overwriting. Throws ``SyncAdapterError/alreadyExists(_:)`` or `notFound`.
    func move(from source: String, to destination: String) async throws -> RemoteFileInfo
    /// Deletes a file, only when it still has `version` (if given). A missing file is not an error.
    func delete(_ path: String, ifVersion version: String?) async throws
    /// What the latest listings left out (names the store cannot address, collisions); the engine reports it in
    /// ``SyncReport/listingIssues``. Adapters that leave nothing out keep the default (none).
    func listingProblems() async -> [ListingIssue]
    /// Deletes the object a ``ListingIssue/Kind/nameNotNFC`` issue names, by the name the server reports (not
    /// normalized), so that the local file of the same name in NFC can take its place on the next run. Only the user
    /// asks for it, and only for a file that exists locally. A missing object is not an error. The default refuses.
    func removeUnaddressableName(_ issue: ListingIssue) async throws
    /// Creates the folder and the missing folders above it; one that exists is not an error. Throws
    /// ``SyncAdapterError/preconditionFailed(_:)`` when the server has the folder only in another spelling (a server
    /// that folds case). Only with ``SyncCapabilities/folders``, the default refuses.
    func createFolder(_ path: String) async throws
    /// Deletes the folder only when nothing is in it: a folder with a file or a folder in it stays and the call
    /// throws ``SyncAdapterError/preconditionFailed(_:)``. A missing folder is not an error. Only with
    /// ``SyncCapabilities/folders``, the default refuses. Returns false, without deleting anything and without an
    /// error, when the store cannot check and delete in one step: a file another device puts into the folder meanwhile
    /// would go with it, so the empty folder stays on the server (#1017). True when the folder is gone.
    @discardableResult
    func deleteFolder(_ path: String) async throws -> Bool
}

extension SyncAdapter {
    public func createFolder(_ path: String) async throws { throw SyncAdapterError.rejected("no folders: \(path)") }
    public func deleteFolder(_ path: String) async throws -> Bool {
        throw SyncAdapterError.rejected("no folders: \(path)")
    }
}

enum RemoteVersion {
    /// Versions are equal ignoring the weak validator prefix (`W/"abc"` and `"abc"`, ADR 0003 point 4).
    static func same(_ a: String, _ b: String) -> Bool { strip(a) == strip(b) }

    private static func strip(_ version: String) -> Substring {
        version.hasPrefix("W/") ? version.dropFirst(2) : Substring(version)
    }
}
