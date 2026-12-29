import Foundation
import IndexKit
import VaultKit

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// What the write tools (docs/13, docs/08) need from their host and how they check a path. The tools themselves
// are in `NoteWriteTools.swift`; the host (`note62d`, later the app) supplies the three services below.

/// How a write ended; the audit log has one entry per call.
public enum WriteOutcome: String, Sendable, Equatable {
    /// The vault was changed.
    case applied
    /// Nothing was changed in the note, a proposal was written to the inbox instead (mode "proposals").
    case proposed
    /// The requested text was already there; nothing was written.
    case unchanged
    /// Refused: a path or a value the token may not use.
    case refused
    /// Somebody else changed the note meanwhile; nothing was written.
    case conflict
    /// An error of the file system or of a service.
    case failed
}

/// One line of the audit log: who did what and where, never the text of a note.
public struct WriteAuditEntry: Sendable, Equatable {
    public var time: Date
    /// The name of the token (never its secret).
    public var token: String
    public var tool: String
    public var path: String?
    /// The new path of a move.
    public var destination: String?
    public var outcome: WriteOutcome
    /// A short description of the change (sizes, counts, states), cut and cleaned by ``clean(_:)``.
    public var summary: String
    /// The id of the version in the history that holds the replaced content, so it can be restored.
    public var version: String?
    /// The note a proposal was written to.
    public var proposal: String?

    public init(
        time: Date, token: String, tool: String, path: String?, destination: String? = nil, outcome: WriteOutcome,
        summary: String, version: String? = nil, proposal: String? = nil
    ) {
        self.time = time
        self.token = token
        self.tool = tool
        self.path = path
        self.destination = destination
        self.outcome = outcome
        self.summary = summary
        self.version = version
        self.proposal = proposal
    }

    /// Text that is safe in one line of a log: no control characters, at most 300 characters.
    public static func clean(_ text: String) -> String {
        let flat = String(
            String.UnicodeScalarView(text.unicodeScalars.map { $0.value < 0x20 || $0.value == 0x7f ? " " : $0 }))
        return flat.count > 300 ? String(flat.prefix(300)) + "…" : flat
    }
}

/// Where the audit log goes. Appending must be durable (the host decides how) and must never be reachable through
/// the vault.
public protocol WriteAuditSink: Sendable {
    /// Called before a change is made: throws when the log cannot be written, so nothing is changed unlogged.
    func prepare() async throws
    func append(_ entry: WriteAuditEntry) async throws
}

/// Keeps the content a write replaces, so it can be restored (docs/06, "Historie verzí").
public protocol NoteVersionRecorder: Sendable {
    /// Saves `data` as a version of the note at `path` before it is replaced. Returns the id of the version
    /// (nil when the history already had this exact content as the newest version and gives no id).
    /// Throws when it could not be saved; the write is then not made. The versions in `protecting` belong to the same
    /// operation (a move keeps the text of every note it rewrites) and must not be dropped to make room.
    func preserve(path: String, data: Data, tool: String, protecting: [String]) async throws -> String?

    /// The same for a write of a named client, whose name is kept with the version (``NoteVersionInfo/client``).
    func preserve(
        path: String, data: Data, tool: String, client: String?, protecting: [String]
    ) async throws -> String?

    /// Forgets every version of the note: it was locked while its text was being kept.
    func forget(path: String) async throws

    /// Forgets one version (the one just saved, when it cannot be told whether the note is locked now).
    func forget(version: String) async throws

    /// The versions of the note at `path`, newest first (`list_versions`).
    func versions(of path: String) async throws -> [NoteVersionInfo]

    /// The bytes of one version of the note at `path` (`read_version`, `restore_version`).
    func data(ofVersion id: String, path: String) async throws -> Data
}

/// One saved version of a note, as the history tools show it.
public struct NoteVersionInfo: Sendable, Equatable {
    public var id: String
    public var date: Date
    public var size: Int
    /// Why the version was saved (`saved`, `replacedByAgent`, `replacedByRemote` …).
    public var reason: String
    /// The named client whose write replaced this text; `nil` for an agent and for every other reason.
    public var client: String?

    public init(id: String, date: Date, size: Int, reason: String, client: String? = nil) {
        self.id = id
        self.date = date
        self.size = size
        self.reason = reason
        self.client = client
    }
}

extension NoteVersionRecorder {
    public func preserve(
        path: String, data: Data, tool: String, client: String?, protecting: [String]
    ) async throws -> String? {
        try await preserve(path: path, data: data, tool: tool, protecting: protecting)
    }

    public func versions(of path: String) async throws -> [NoteVersionInfo] {
        throw ToolError("The version history cannot be read here.")
    }

    public func data(ofVersion id: String, path: String) async throws -> Data {
        throw ToolError("The version history cannot be read here.")
    }

    public func preserve(path: String, data: Data, tool: String) async throws -> String? {
        try await preserve(path: path, data: data, tool: tool, protecting: [])
    }
}

/// Runs the part of a write that changes files so that no other writer of the host changes files meanwhile.
/// `note62d` runs it on the queue of its WebDAV writes, so an agent and a sync client never write at the same moment.
public protocol WriteSerializer: Sendable {
    func exclusively<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T
}

/// A serializer of its own, for hosts that have no other writers (and for tests).
public final class LocalWriteSerializer: WriteSerializer {
    private let queue = DispatchQueue(label: "note62.mcp.writes")

    public init() {}

    public func exclusively<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }
}

/// One write tool call at a time per vault. The calls of the tools read, keep a version and replace the note in several
/// steps; run in turn, they do not compete with one another for the same note (the check of the replacement still
/// guards against writers outside the tools, like a sync client).
public actor WriteGate {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init() {}

    private func acquire() async {
        if busy {
            await withCheckedContinuation { waiters.append($0) }  // the gate is handed over, `busy` stays set
        } else {
            busy = true
        }
    }

    private func release() {
        if waiters.isEmpty {
            busy = false
        } else {
            waiters.removeFirst().resume()
        }
    }

    public nonisolated func exclusively<T>(_ body: () async throws -> T) async rethrows -> T {
        await acquire()
        do {
            let result = try await body()
            await release()
            return result
        } catch {
            await release()
            throw error
        }
    }
}

/// Who writes: the name of the token and whether its changes are only proposals.
public struct WriteActor: Sendable, Equatable {
    public var name: String
    /// Writes go to the inbox as notes with a diff instead of changing the vault (docs/13, "jen návrhy").
    public var proposalsOnly: Bool
    /// The name was given to a program by the user (``MCPNamedClient``), so the version history shows it.
    public var isNamedClient: Bool

    public init(name: String, proposalsOnly: Bool = false, isNamedClient: Bool = false) {
        self.name = name
        self.proposalsOnly = proposalsOnly
        self.isNamedClient = isNamedClient
    }

    /// What the history keeps with a version.
    var client: String? { isNamedClient ? name : nil }
}

/// What the write tools work on and the limits they keep.
public struct NoteWriteConfiguration: Sendable {
    public var notes: NoteToolsConfiguration
    public var serializer: any WriteSerializer
    let gate = WriteGate()
    public var history: any NoteVersionRecorder
    public var audit: any WriteAuditSink
    /// The largest text one call may send (`text`, `content`, `old_text`, `new_text`).
    public var maxInputBytes = 1_048_576
    /// The largest file `write_attachment` takes. A call is at most 1 MiB with the base64 text, which is a third
    /// bigger than the file.
    public var maxAttachmentBytes = 700_000
    /// The tool of the host that takes bigger files (an upload link), named when a file is too big.
    public var uploadTool: String?
    /// Whether a write gives a note that has no stable ID a random one (docs/02, "Stable note ID"). Only the app does
    /// (`true` there); note62d only reads and keeps the IDs. A rewrite keeps the ID the note had either way.
    public var assignsStableIDs = false
    /// How many times an edit is tried again when somebody changes the note between reading and writing.
    public var maxAttempts = 4
    /// Where proposals go when the vault has no folder with the inbox role.
    public var inboxFolder = "Inbox"
    /// The deepest folder nesting of a new note.
    public var maxDepth = 16
    /// The longest `old_text` of `edit_note`, in bytes (the search takes time in proportion to it).
    public var maxSearchBytes = 65_536
    /// The most places one `edit_note` may replace.
    public var maxReplacements = 10_000
    /// The most notes whose links one `move_note` may rewrite; a move that touches more is refused, because it holds
    /// back every other writer of the vault while it runs.
    public var maxRewrittenNotes = 200
    /// How many proposals of one token may wait in the inbox, and how many bytes they may take together.
    public var maxPendingProposals = 20
    public var maxPendingProposalBytes = 4_194_304
    /// The write calls one token may make in a minute (0 = no limit). The calls over it are refused, and logged.
    public var writesPerMinute = 60
    let limiter = WriteRateLimiter()
    /// Told after `move_note` moved files and rewrote links, with what was done and the path before and after: the
    /// index keeps the identity (the id) of the tasks that were rewritten (`- [ ] [[Old]]` became `[[New]]`).
    public var moved: (@Sendable (LinkChangeReceipt, String, String) async -> Void)?
    /// Called before a tool moves or deletes a note, with its path, so that a host that has the note open in an editor
    /// can save what is typed in it first (an editor that is left behind would write the note back to the old place).
    public var settle: (@Sendable ([String]) async -> Void)?
    /// Called before `move_note` makes its plan: a host saves what is typed in every window of the vault (the plan reads
    /// the files, and the notes that use an attachment decide whether it goes with the moved note). `false`: something
    /// could not be saved, the move is refused.
    public var settleVault: (@Sendable () async -> Bool)?
    /// Called with every path a tool is about to change (a folder stands for what is below it). A host that holds
    /// changes of its own to that path throws a `ToolError` to refuse the call.
    public var changing: (@Sendable (String) throws -> Void)?
    /// The name of the quick note `capture` makes in the inbox when the vault has none. Nil: it is chosen in the app.
    public var quickNoteName: String?
    /// Writes a new entry of a journal, encrypted in a protected one, and returns its path. The app has it: it has the
    /// key and the journals it may write to without reading them. Without it only journals open to agents take one.
    public var addJournalEntry: (@Sendable (_ journal: String, JournalDate, _ text: String) async throws -> String)?
    /// What a caller is told when the entry of a journal cannot be written from outside the app.
    public static let entryNeedsApp =
        "An entry of this journal can only be written in the Note62 app. Nothing was written: open New Entry there."
    /// Told about what goes wrong that the caller cannot be told (a failed log of an already made change).
    public var log: @Sendable (String) -> Void = { _ in }

    public init(
        notes: NoteToolsConfiguration, serializer: any WriteSerializer = LocalWriteSerializer(),
        history: any NoteVersionRecorder, audit: any WriteAuditSink
    ) {
        self.notes = notes
        self.serializer = serializer
        self.history = history
        self.audit = audit
    }
}

/// Counts the write calls of each token in the last minute.
actor WriteRateLimiter {
    enum Decision: Equatable {
        /// `flush` is the number of refusals not yet logged, to be logged now that the token writes again.
        case allowed(flush: Int?)
        /// Refused. `log` is set for the first refusal of a minute: the entry for the audit log says how many calls
        /// were refused since the last entry, so a flood of refusals neither fills the log nor costs a flush each.
        case refused(log: Int?)
    }

    private var calls: [String: [Date]] = [:]
    private var refused: [String: (count: Int, lastLogged: Date?)] = [:]

    func decide(_ token: String, limit: Int, now: Date) -> Decision {
        guard limit > 0 else { return .allowed(flush: nil) }
        var recent = (calls[token] ?? []).filter { now.timeIntervalSince($0) < 60 }
        defer { calls[token] = recent }
        if recent.count < limit {
            recent.append(now)
            let unlogged = refused[token]?.count ?? 0
            if unlogged > 0 { refused[token] = (0, refused[token]?.lastLogged) }
            return .allowed(flush: unlogged > 0 ? unlogged : nil)
        }
        var state = refused[token] ?? (0, nil)
        state.count += 1
        if let last = state.lastLogged, now.timeIntervalSince(last) < 60 {
            refused[token] = state
            return .refused(log: nil)
        }
        let count = state.count
        refused[token] = (0, now)
        return .refused(log: count)
    }
}

/// The folders of the vault that are protected by a password (docs/16): `.note62/locked-folders/<id>.json` with
/// `{"version":1,"path":"…"}`. A note created in one is stored encrypted by the app, which a server cannot do
/// without the key, so no tool writes into, out of or inside them. Read here and not through `LockKit`, so this
/// package stays free of cryptography. It fails closed: when the markers cannot be listed or one cannot be read or
/// understood, the init throws and no write is made (a damaged marker must not switch the protection off).
public struct ProtectedFolders: Sendable {
    public let folders: [String]

    public static let unreadableMessage =
        "The protected folders of this vault cannot be read, so agents cannot write now. Tell the owner of the vault."

    public init(vault: Vault) throws {
        let directory = vault.rootURL.appendingPathComponent(".note62/locked-folders", isDirectory: true)
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        } catch {
            guard isMissing(error) else { throw ToolError(Self.unreadableMessage) }
            folders = []  // no folder was ever protected
            return
        }
        var found: [String] = []
        for name in names where name.lowercased().hasSuffix(".json") && !name.hasPrefix(".") {
            guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)),
                let object = JSONValue.parse(data)?.objectValue, let path = object["path"]?.stringValue
            else { throw ToolError(Self.unreadableMessage) }
            let normalized = VaultPath.components(path).joined(separator: "/")
            guard !normalized.isEmpty else { throw ToolError(Self.unreadableMessage) }
            found.append(normalized)
        }
        folders = found
    }

    /// True when `path` is a protected folder or lies below one (compared without case and Unicode spelling).
    public func contains(_ path: String) -> Bool {
        folders.contains { NoteAccess.isInFolder(path, $0) }
    }
}

/// The rules for the paths the write tools accept, in one place. Every check that says no says the same thing
/// to the caller, who learns the rule and not what is in the vault.
struct WritePolicy: Sendable {
    let access: NoteAccess
    let vault: Vault
    let maxDepth: Int
    /// ``NoteWriteConfiguration/changing``.
    var changing: (@Sendable (String) throws -> Void)?

    static let unavailable = "This path is not available to agents."
    static let protectedMessage =
        "This folder is protected with a password. Agents cannot create, change or move notes in it or out of it."

    /// A note path given by the caller: relative, with `.md`, safe names, below the depth limit.
    func notePath(_ argument: String, role: String = "path") throws -> String {
        guard !argument.isEmpty, !argument.hasPrefix("/"), !argument.contains("\\") else {
            throw ToolError("Invalid \(role): use a vault-relative path such as 'Projects/Plan.md'.")
        }
        let parts = VaultPath.components(argument)
        guard !parts.isEmpty, parts.count <= maxDepth else {
            throw ToolError("Invalid \(role): use a vault-relative path of at most \(maxDepth) levels.")
        }
        for part in parts {
            try Self.checkName(part, role: role)
        }
        let path = parts.joined(separator: "/")
        guard path.lowercased().hasSuffix(".md"), !NoteAccess.isLocked(path), parts[parts.count - 1].count > 3 else {
            throw ToolError("Invalid \(role): a note is a Markdown file whose name ends with '.md'.")
        }
        return path
    }

    /// The path of a file that is not a note (an attachment, a diagram): relative, safe names, below the depth limit.
    /// A locked (encrypted) file and a note are not accepted here.
    func filePath(_ argument: String, role: String = "path") throws -> String {
        guard !argument.isEmpty, !argument.hasPrefix("/"), !argument.contains("\\") else {
            throw ToolError("Invalid \(role): use a vault-relative path such as 'attachments/photo.png'.")
        }
        let parts = VaultPath.components(argument)
        guard !parts.isEmpty, parts.count <= maxDepth else {
            throw ToolError("Invalid \(role): use a vault-relative path of at most \(maxDepth) levels.")
        }
        for part in parts {
            try Self.checkName(part, role: role)
        }
        return parts.joined(separator: "/")
    }

    /// One name: no control characters, no `:` (it becomes `/` in Finder) or `\`, no reserved prefix, not too long,
    /// not `.`, `..` or empty, no trailing space.
    static func checkName(_ name: String, role: String) throws {
        let bad = name.unicodeScalars.contains {
            $0.value < 0x20 || $0.value == 0x7f || $0 == ":" || $0 == "\\" || $0 == "\u{2028}" || $0 == "\u{2029}"
        }
        guard !name.isEmpty, name != ".", name != "..", !bad, name.utf8.count <= 255, !name.hasSuffix(" "),
            !name.hasPrefix(".n62d-tmp-"), name != ".note62d", name != ".note62", name != ".trash"
        else {
            throw ToolError("Invalid \(role): a name in it is empty, too long or has characters that are not allowed.")
        }
    }

    /// A note an agent may change: not hidden, not protected, not locked (`X.md.n62lock` stands for it), a plain
    /// file. Throws what the caller is told.
    /// `writing` is false where the note is only read or listed.
    func existing(_ path: String, writing: Bool = true) throws {
        try allowed(path, writing: writing)
        guard access.canReveal(path) else { throw ToolError("Note not found: \(path)") }
    }

    /// A place an agent may write to (the note may or may not exist).
    /// `isDirectory` is for a folder: a pattern that ignores only folders (`Private/`) applies to it too.
    func allowed(_ path: String, isDirectory: Bool = false, writing: Bool = true) throws {
        try access.requireReadableJournals()
        if access.isHidden(path, isDirectory: isDirectory) { throw ToolError(Self.unavailable) }
        if try ProtectedFolders(vault: vault).contains(path) { throw ToolError(Self.protectedMessage) }
        if try lockedTwin(path) { throw ToolError(lockedMessage) }
        if writing { try changing?(path) }
    }

    /// Is there a locked note of this name? A plain note would shadow it. Found by listing the folder and comparing
    /// without case and Unicode spelling, so `tajná.md` is refused next to `Tajná.md.n62lock` (a volume that tells
    /// them apart, like Linux, can be synced to one that does not, like macOS).
    func lockedTwin(_ path: String) throws -> Bool {
        try entries(like: path, suffix: Vault.lockedSuffix).isEmpty == false
    }

    /// The paths of everything in the vault whose name equals `path` (plus `suffix` for the last name) when case and
    /// Unicode spelling are ignored, in the folder and in every folder that spells the folder names differently.
    func entries(like path: String, suffix: String = "") throws -> [String] {
        let parts = VaultPath.components(path)
        guard let last = parts.last else { return [] }
        var folders: [(path: String, url: URL)] = [("", vault.rootURL)]
        for part in parts.dropLast() {
            var next: [(path: String, url: URL)] = []
            for folder in folders {
                for name in try names(in: folder.url) where NoteAccess.key(name) == NoteAccess.key(part) {
                    let url = folder.url.appendingPathComponent(name, isDirectory: true)
                    // A link to a folder is not a folder of the vault (the vault does not follow links).
                    let type = try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
                    if type == .typeDirectory { next.append((VaultPath.join(folder.path, name), url)) }
                }
            }
            folders = next
        }
        let wanted = NoteAccess.key(last + suffix)
        var found: [String] = []
        for folder in folders {
            for name in try names(in: folder.url) where NoteAccess.key(name) == wanted {
                found.append(VaultPath.join(folder.path, name))
            }
        }
        return found
    }

    private func names(in folder: URL) throws -> [String] {
        do {
            return try FileManager.default.contentsOfDirectory(atPath: folder.path)
        } catch {
            if isMissing(error) { return [] }
            throw ToolError("The folder cannot be read, so agents cannot write there now.")
        }
    }

    /// The text a note may hold: valid for a note (no locked payload), within the size limits.
    func checkText(_ text: String, limit: Int) throws {
        if Self.looksLocked(text) { throw ToolError("This text looks like the payload of a locked note.") }
        if text.utf8.count > limit { throw ToolError("The note would be larger than \(limit) bytes.") }
        if text.unicodeScalars.contains("\0") { throw ToolError("The text must not contain NUL characters.") }
    }

    /// The payload of a locked note starts with `N62LOCK` (after an optional BOM): not for a note.
    static func looksLocked(_ text: String) -> Bool {
        text.drop(while: { $0 == "\u{FEFF}" }).hasPrefix("N62LOCK")
    }
}

/// The rules of the write tools for a path, for the commands of the host that change notes too (`note62d restore`):
/// a note the agent could not write is not written by them either.
public struct WriteGuard: Sendable {
    let policy: WritePolicy

    let log: @Sendable (String) -> Void

    public init(
        vault: Vault, excludedFolders: [String], maxDepth: Int = 16,
        log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.log = log
        policy = WritePolicy(
            access: NoteAccess(vault: vault, excludedFolders: excludedFolders), vault: vault, maxDepth: maxDepth)
    }

    /// Throws what the caller is told when `path` is not a note a tool may write.
    public func check(_ path: String) throws {
        try policy.allowed(try policy.notePath(path))
    }

    /// The paths among `paths` that are locked now (`X.md.n62lock` stands for them) or lie in a protected folder: a
    /// history must not keep their plain text. Only what is certain is returned. When the markers of the protected
    /// folders cannot be read, this throws (the caller does nothing and tries again later: a failure that comes and
    /// goes must not be taken for "everything is locked"). A path whose folder cannot be listed is left out and
    /// logged.
    public func certainlyLocked(among paths: [String]) throws -> [String] {
        let protected = try ProtectedFolders(vault: policy.vault)
        var locked: [String] = []
        for path in paths {
            if protected.contains(path) {
                locked.append(path)
                continue
            }
            do {
                if try policy.lockedTwin(path) { locked.append(path) }
            } catch {
                log("cannot tell whether \(path) is locked, so its history is left as it is: \(error)")
            }
        }
        return locked
    }
}

/// True when the error says that a file or folder does not exist.
func isMissing(_ error: Error) -> Bool {
    let error = error as NSError
    if error.domain == NSPOSIXErrorDomain { return error.code == Int(ENOENT) }
    guard error.domain == NSCocoaErrorDomain else { return false }
    if error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError { return true }
    return (error.userInfo[NSUnderlyingErrorKey] as? NSError).map { $0.code == Int(ENOENT) } ?? false
}
