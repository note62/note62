import Foundation

/// What `note62d` announces in the answer to `OPTIONS` (see `docs/13-headless.md`): the header
/// `X-Note62-Server: note62d/<version>` and `X-Note62-Features: changes, notify` (comma separated). Only detected
/// here; the extensions are used by a later step.
public struct Note62dInfo: Codable, Sendable, Equatable {
    public var version: String
    public var features: [String]

    public init(version: String, features: [String]) {
        self.version = version
        self.features = features
    }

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
    /// Folders have an ETag that changes when something inside changes (informational: the adapter lists folder
    /// by folder and does not yet skip unchanged ones).
    public var folderETags = false
    /// `PROPFIND` with `Depth: infinity` works (informational, the adapter never uses it).
    public var depthInfinity = false
    /// Contents of the `DAV` header of `OPTIONS`.
    public var davHeader = ""
    public var note62d: Note62dInfo?

    public init() {}

    /// Full protection against concurrent writes: both conditions work and versions are ETags.
    public var protectsConcurrentWrites: Bool { usableETags && conditionalMatch && conditionalCreate }

    /// Limited mode (ADR 0003, recommendations 2 and 3): no ETags or no working `If-Match`. The engine checks the
    /// remote version with `stat` before every overwrite; the window between the check and the write remains.
    public var isLimited: Bool { !protectsConcurrentWrites }

    /// Text for settings ("ochrana proti souběžným zápisům"): `yes`, `partial` or `no`.
    public enum Protection: String, Sendable { case yes, partial, no }

    public var protection: Protection {
        if protectsConcurrentWrites { return .yes }
        return usableETags || conditionalMatch || conditionalCreate ? .partial : .no
    }

    var capabilities: SyncCapabilities {
        var result: SyncCapabilities = [.serverSideMove]
        if conditionalMatch && conditionalCreate && usableETags { result.insert(.conditionalWrite) }
        if folderETags { result.insert(.folderVersions) }
        return result
    }
}

extension WebDAVAdapter {
    /// Tries the server in a temporary folder inside the root folder (which has to exist) and removes it again.
    /// Needs about 12 requests and a pause of a little over a second (so that a server with ETags that only change
    /// per second, like Nextcloud, is measured right).
    public static func probe(
        baseURL: URL, credentials: any WebDAVCredentialProvider, transport: any WebDAVTransport = URLSessionTransport(),
        extraHeaders: [String: String] = [:],
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) async throws -> WebDAVServerProfile {
        let session = WebDAVSession(
            baseURL: baseURL, credentials: credentials, transport: transport, extraHeaders: extraHeaders)
        var profile = WebDAVServerProfile()

        let options = try await session.send("OPTIONS", "", collection: true)
        guard (200..<300).contains(options.status) else {
            throw WebDAVSession.failure(options, "OPTIONS", path: "")
        }
        profile.davHeader = options.headers["dav"] ?? ""
        profile.note62d = Note62dInfo.parse(headers: options.headers)

        let folder = ".note62-probe-" + UUID().uuidString.lowercased()
        let file = folder + "/probe.txt"
        try await session.ensureFolder(folder)
        do {
            try await measure(session: session, folder: folder, file: file, sleep: sleep, into: &profile)
        } catch {
            _ = try? await session.send("DELETE", folder, collection: true)
            throw error
        }
        _ = try? await session.send("DELETE", folder, collection: true)
        return profile
    }

    private static func measure(
        session: WebDAVSession, folder: String, file: String, sleep: @Sendable (TimeInterval) async -> Void,
        into profile: inout WebDAVServerProfile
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
        await sleep(1.1)
        guard succeeded(try await put("h")) else { throw SyncAdapterError.server("probe: later PUT failed") }
        let second = try await etag(file, collection: false)
        profile.usableETags = first != nil && second != nil && first != second
        let folderAfter = try await etag(folder, collection: true)
        profile.folderETags = folderBefore != nil && folderAfter != nil && folderBefore != folderAfter

        // `If-Match` with a version nobody has: a server that honors conditions answers 412 and keeps the file.
        let wrong = try await put("c", ["If-Match": "\"note62-probe-no-such-version\""])
        profile.conditionalMatch = wrong.status == 412
        let existing = try await put("d", ["If-None-Match": "*"])
        profile.conditionalCreate = existing.status == 412

        let infinity = try await session.send(
            "PROPFIND", folder, collection: true, headers: ["Depth": "infinity"], body: WebDAVSession.propfindBody)
        profile.depthInfinity = infinity.status == 207
    }
}
