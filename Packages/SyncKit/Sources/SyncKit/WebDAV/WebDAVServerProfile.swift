import Foundation

/// What `note62d` announces in the answer to `OPTIONS` (see `docs/13-headless.md`): the header
/// `X-Note62-Server: note62d/<version>` and `X-Note62-Features: changes, notify` (comma separated). `changes` makes
/// the adapter list what changed since a cursor, `notify` lets the app open the WebSocket of the notifications.
public struct Note62dInfo: Codable, Sendable, Equatable {
    public var version: String
    public var features: [String]

    public init(version: String, features: [String]) {
        self.version = version
        self.features = features
    }

    public func supports(_ feature: String) -> Bool { features.contains(feature) }

    /// A `DELETE` with the header `X-Note62-Delete-If-Empty` deletes only an empty folder, in one step with the
    /// check, and answers 412 otherwise (#1017). The server knows this of itself, so no timed probe has to prove it.
    public static let deleteIfEmpty = "delete-if-empty"

    static func parse(headers: [String: String]) -> Note62dInfo? {
        guard let server = headers["x-note62-server"], server.lowercased().hasPrefix("note62d") else { return nil }
        let version = server.split(separator: "/", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
        let features = (headers["x-note62-features"] ?? "")
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        return Note62dInfo(version: version, features: features)
    }
}

/// Measured behavior of one server (result of ``WebDAVAdapter/probe(baseURL:credentials:transport:sleep:)``),
/// saved with the account and shown in settings. See ADR 0003 for the servers measured so far.
public struct WebDAVServerProfile: Codable, Sendable, Equatable {
    /// Files have an ETag and it changes when the content is rewritten (also after a second, the probe waits).
    public var usableETags = false
    /// `PUT` with a wrong `If-Match` answers 412.
    public var conditionalMatch = false
    /// `PUT` with `If-None-Match: *` on an existing file answers 412.
    public var conditionalCreate = false
    /// Two rewrites of the same size in quick succession got the same ETag (an ETag made of size and a time in
    /// seconds: Apache on some file systems, Nextcloud): a version cannot be trusted for a file written within the
    /// last seconds, so the engine checks the content of such files (`RemoteFileInfo.isRacy`).
    public var unreliableETags = false
    /// Folders have an ETag that changes when something directly inside changes (informational; the adapter skips
    /// folders only by ``folderETagsDeep``).
    public var folderETags = false
    /// The ETag of a folder is stable while nothing changes and changes when anything below it is created, rewritten
    /// or deleted, at any depth, and so does the ETag of every folder on the way. Only then may the adapter skip a
    /// subfolder whose ETag it has seen before (``SyncCapabilities/folderVersions``). Measured by the probe, never
    /// guessed from the name of the server.
    public var folderETagsDeep = false
    /// `PROPFIND` with `Depth: infinity` works (informational, the adapter never uses it).
    public var depthInfinity = false
    /// Contents of the `DAV` header of `OPTIONS`.
    public var davHeader = ""
    public var note62d: Note62dInfo?

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case usableETags, conditionalMatch, conditionalCreate, unreliableETags, folderETags, folderETagsDeep
        case depthInfinity, davHeader, note62d
    }

    // A profile saved by an older version has no `folderETagsDeep`: it reads as "not proven", never as an error that
    // would make the whole account unreadable.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        usableETags = try container.decode(Bool.self, forKey: .usableETags)
        conditionalMatch = try container.decode(Bool.self, forKey: .conditionalMatch)
        conditionalCreate = try container.decode(Bool.self, forKey: .conditionalCreate)
        unreliableETags = try container.decode(Bool.self, forKey: .unreliableETags)
        folderETags = try container.decode(Bool.self, forKey: .folderETags)
        folderETagsDeep = try container.decodeIfPresent(Bool.self, forKey: .folderETagsDeep) ?? false
        depthInfinity = try container.decode(Bool.self, forKey: .depthInfinity)
        davHeader = try container.decode(String.self, forKey: .davHeader)
        note62d = try container.decodeIfPresent(Note62dInfo.self, forKey: .note62d)
    }

    /// Full protection against concurrent writes: both conditions work and versions are ETags.
    public var protectsConcurrentWrites: Bool { usableETags && conditionalMatch && conditionalCreate }

    /// Limited mode (ADR 0003, recommendations 2 and 3): no ETags or no working `If-Match`. The engine checks the
    /// remote version with `stat` before every overwrite; the window between the check and the write remains.
    public var isLimited: Bool { !protectsConcurrentWrites }

    /// `note62d` deletes a folder only when it is empty, in one step (``Note62dInfo/deleteIfEmpty``).
    var deletesOnlyEmptyFolders: Bool { note62d?.supports(Note62dInfo.deleteIfEmpty) == true }

    /// An empty folder can be deleted so that a file another device puts into it meanwhile makes the deletion fail
    /// instead of going with the folder: `note62d` deletes only an empty folder, and elsewhere the folder's ETag goes
    /// in `If-Match`, which needs folder ETags that follow every change below them (proven by the probe) and a
    /// server that honors `If-Match`. Without either the adapter never deletes a folder (#1017).
    public var deletesFoldersSafely: Bool { deletesOnlyEmptyFolders || (conditionalMatch && folderETagsDeep) }

    /// Text for settings ("ochrana proti souběžným zápisům"): `yes`, `partial` or `no`.
    public enum Protection: String, Sendable { case yes, partial, no }

    public var protection: Protection {
        if protectsConcurrentWrites { return .yes }
        return usableETags || conditionalMatch || conditionalCreate ? .partial : .no
    }

    var capabilities: SyncCapabilities {
        var result: SyncCapabilities = [.serverSideMove, .folders]
        if conditionalMatch && conditionalCreate && usableETags { result.insert(.conditionalWrite) }
        if folderETagsDeep { result.insert(.folderVersions) }
        if note62d?.supports("changes") == true { result.insert(.changeToken) }
        return result
    }
}

extension WebDAVAdapter {
    /// Tries the server in a temporary folder inside the root folder (which has to exist) and removes it again.
    /// Needs about 30 requests and a pause of a little over a second (so that a server with ETags that only change
    /// per second, like Nextcloud, is measured right).
    public static func probe(
        baseURL: URL, credentials: any WebDAVCredentialProvider, transport: any WebDAVTransport = URLSessionTransport(),
        extraHeaders: [String: String] = [:],
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) },
        now: @escaping @Sendable () -> Date = { Date() }
    ) async throws -> WebDAVServerProfile {
        let session = WebDAVSession(
            baseURL: baseURL, credentials: credentials, transport: transport, extraHeaders: extraHeaders, sleep: sleep)
        var profile = WebDAVServerProfile()

        let options = try await session.send("OPTIONS", "", collection: true)
        guard (200..<300).contains(options.status) else {
            throw WebDAVSession.failure(options, "OPTIONS", path: "")
        }
        profile.davHeader = options.headers["dav"] ?? ""
        profile.note62d = Note62dInfo.parse(headers: options.headers)

        let folder = Self.probeFolderPrefix + UUID().uuidString.lowercased()
        let file = folder + "/probe.txt"
        try await session.ensureFolder(folder)
        do {
            let clock = ProbeClock(sleep: sleep, now: now)
            try await measure(session: session, folder: folder, file: file, clock: clock, into: &profile)
        } catch {
            await Self.removeProbeFolder(folder, session: session)
            throw error
        }
        await Self.removeProbeFolder(folder, session: session)
        return profile
    }

    /// The name every temporary folder of a probe starts with: no listing shows it and nothing synchronizes it.
    public static let probeFolderPrefix = ".note62-probe-"

    /// Removes the temporary folder, also when the probe was cancelled: a cancelled task would have its request
    /// cancelled at once and the folder would stay on the server for ever.
    private static func removeProbeFolder(_ folder: String, session: WebDAVSession) async {
        await Task.detached { _ = try? await session.send("DELETE", folder, collection: true) }.value
    }

    private static func measure(
        session: WebDAVSession, folder: String, file: String, clock: ProbeClock, into profile: inout WebDAVServerProfile
    ) async throws {
        func put(_ text: String, _ headers: [String: String] = [:]) async throws -> WebDAVResponse {
            try await session.send("PUT", file, headers: headers, body: Data(text.utf8))
        }
        func etag(_ path: String, collection: Bool) async throws -> String? {
            try await session.propfind(path, depth: "0", collection: collection)?.first?.etag
        }
        func succeeded(_ response: WebDAVResponse) -> Bool { (200..<300).contains(response.status) }

        let folderBefore = try await etag(folder, collection: true)
        guard succeeded(try await put("a", ["If-None-Match": "*"])) else {
            throw SyncAdapterError.server("probe: the server does not accept PUT")
        }
        let first = try await etag(file, collection: false)
        // Rewrites of the same size right after one another: the same ETag twice means it is made of coarse time.
        var previous = first
        for text in ["b", "c", "d", "e", "f", "g"] {
            guard succeeded(try await put(text)) else { throw SyncAdapterError.server("probe: PUT failed") }
            let current = try await etag(file, collection: false)
            if let previous, let current, previous == current { profile.unreliableETags = true }
            previous = current
        }
        // A file two folders down, for the check of the folder ETags below: it is set up before the pause, so that
        // the changes made after it are a second away from it.
        let subfolder = folder + "/sub"
        let deepFile = subfolder + "/deep.txt"
        try await session.ensureFolder(subfolder)
        func putDeep(_ text: String) async throws -> Bool {
            succeeded(try await session.send("PUT", deepFile, body: Data(text.utf8)))
        }
        guard try await putDeep("1") else { throw SyncAdapterError.server("probe: PUT to a subfolder failed") }
        func folderTags() async throws -> (top: String?, sub: String?) {
            async let top = etag(folder, collection: true)
            async let sub = etag(subfolder, collection: true)
            return (try await top, try await sub)
        }
        let settled = try await folderTags()
        let again = try await folderTags()
        let stable = settled.top != nil && settled.sub != nil && again == settled

        await clock.sleep(1.1)
        guard succeeded(try await put("h")) else { throw SyncAdapterError.server("probe: later PUT failed") }
        let second = try await etag(file, collection: false)
        profile.usableETags = first != nil && second != nil && first != second
        let folderAfter = try await etag(folder, collection: true)
        profile.folderETags = folderBefore != nil && folderAfter != nil && folderBefore != folderAfter
        if stable {
            profile.folderETagsDeep = try await foldersFollowChanges(folderTags, now: clock.now) { change in
                switch change {
                case .rewrite: return try await putDeep("22")
                case .create:
                    return succeeded(try await session.send("PUT", subfolder + "/new.txt", body: Data("n".utf8)))
                case .delete:
                    return succeeded(try await session.send("DELETE", subfolder + "/new.txt"))
                }
            }
        }

        // `If-Match` with a version nobody has: a server that honors conditions answers 412 and keeps the file.
        let wrong = try await put("c", ["If-Match": "\"note62-probe-no-such-version\""])
        profile.conditionalMatch = try honorsCondition(wrong, "If-Match")
        let existing = try await put("d", ["If-None-Match": "*"])
        profile.conditionalCreate = try honorsCondition(existing, "If-None-Match")

        let infinity = try await session.send(
            "PROPFIND", folder, collection: true, headers: ["Depth": "infinity"], body: WebDAVSession.propfindBody)
        profile.depthInfinity = infinity.status == 207
    }

    /// 412 says the condition is honored, a success says it is ignored. Anything else (a rate limit, a failing
    /// server) says nothing: the probe fails, so a passing error cannot take the protection away for a week.
    private static func honorsCondition(_ response: WebDAVResponse, _ header: String) throws -> Bool {
        if response.status == 412 { return true }
        if (200..<300).contains(response.status) { return false }
        throw SyncAdapterError.server("probe: HTTP \(response.status) for a PUT with \(header)")
    }

    /// The pauses and the time of a probe (tests do not wait and move the clock themselves).
    private struct ProbeClock {
        let sleep: @Sendable (TimeInterval) async -> Void
        let now: @Sendable () -> Date
    }

    private enum DeepChange: CaseIterable { case rewrite, create, delete }

    /// Does the ETag of every folder on the way change when a file below it is rewritten, created and deleted?
    /// The three changes have to follow one another within a second: an ETag made of a time in seconds would change
    /// for them too when they are spread over more, and a server that shows that proves nothing. Too slow a
    /// connection to tell is "not proven", which only costs the optimization.
    private static func foldersFollowChanges(
        _ tags: () async throws -> (top: String?, sub: String?),
        now: () -> Date,
        _ apply: (DeepChange) async throws -> Bool
    ) async throws -> Bool {
        let start = now()
        var before = try await tags()
        for change in DeepChange.allCases {
            guard try await apply(change) else { return false }
            let after = try await tags()
            guard let top = after.top, let sub = after.sub, top != before.top, sub != before.sub else { return false }
            before = after
        }
        return now().timeIntervalSince(start) < 1
    }
}
