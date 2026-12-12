import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The files of the vault as WebDAV sees them (docs/13): one folder tree, addressed by relative paths. Everything
/// the sync client of the app needs is here (listing, reading, conditional writes, folders, moves, deletion); the
/// HTTP side is ``DAVEndpoint``.
///
/// An actor, so that two requests never change the same file at once: a conditional write compares the version and
/// writes inside one step. Other programs writing into the folder are not excluded; they get the same protection
/// a plain file system gives (the file is replaced atomically, never half written).
///
/// A path is untrusted. It has no empty, `.` or `..` component, no NUL, and no component is a symbolic link: a link
/// in the vault is never followed, so a file outside the vault cannot be reached through one.
actor DAVStore {
    struct Entry: Sendable, Equatable {
        var path: String
        var isDirectory: Bool
        var size: Int64
        var modified: Date
        var etag: String
    }

    enum Failure: Error, Equatable {
        /// 404
        case notFound
        /// 409: a folder on the way is missing
        case conflict
        /// 405: the target is of the other kind, or exists (MKCOL)
        case notAllowed
        /// 412: a condition did not hold
        case preconditionFailed
        /// 403: a path that is not allowed (a link, `..`, a name of the server)
        case forbidden
        /// 507 or an I/O error
        case io(String)
    }

    /// The prefix of the temporary files of a write; they are not listed and not served.
    static let temporaryPrefix = ".n62tmp-"
    /// The name of the folder of the extensions (`.note62d/changes`); it is not a folder of the vault.
    static let reservedName = ".note62d"

    let root: URL
    private let fileManager = FileManager.default
    /// Excluded folders in a spelling-free form (see ``key(_:)``): they do not exist for the clients.
    private let excluded: [[String]]

    /// - Parameter excludedFolders: vault-relative folders that are not served (the exclusions of the configuration).
    init(root: URL, excludedFolders: [String] = []) {
        self.root = root.standardizedFileURL
        excluded = excludedFolders.map { Self.key($0).split(separator: "/").map(String.init) }.filter { !$0.isEmpty }
    }

    /// A path without case and Unicode normalization differences, only for comparing against the exclusions (macOS
    /// volumes are usually case-insensitive, so `private/x.md` would open a file in an excluded `Private`).
    static func key(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.lowercased().precomposedStringWithCanonicalMapping
    }

    /// Is the path (or a folder above it) excluded or of the vault's own metadata?
    private func isHidden(_ parts: [String]) -> Bool {
        guard let first = parts.first else { return false }
        if Self.key(first) == ".note62" { return true }
        let keys = parts.map(Self.key)
        return excluded.contains { keys.starts(with: $0) }
    }

    // MARK: Paths

    /// The components of a relative path, or nil when it is not allowed.
    static func components(of path: String) -> [String]? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        for part in parts {
            if part == "." || part == ".." || part.unicodeScalars.contains("\0") { return nil }
            if part.hasPrefix(temporaryPrefix) { return nil }
        }
        if parts.first == reservedName { return nil }
        return parts
    }

    /// The real URL of a path, and whether anything of it is a symbolic link (then it is refused).
    private func resolve(_ parts: [String]) throws -> URL {
        var url = root
        for part in parts {
            url.appendPathComponent(part)
            let type = try? fileManager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
            if type == .typeSymbolicLink { throw Failure.forbidden }
        }
        return url
    }

    private func attributes(_ url: URL, path: String) -> Entry? {
        guard let values = try? fileManager.attributesOfItem(atPath: url.path),
            let type = values[.type] as? FileAttributeType
        else { return nil }
        guard type == .typeRegular || type == .typeDirectory else { return nil }
        let isDirectory = type == .typeDirectory
        let size = (values[.size] as? NSNumber)?.int64Value ?? 0
        let modified = (values[.modificationDate] as? Date) ?? Date(timeIntervalSince1970: 0)
        let node = (values[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        // Size, time and the inode: a rewrite replaces the file (new inode), so even two writes of the same size
        // within one clock tick get different versions.
        let sizePart = String(UInt64(bitPattern: size), radix: 16)
        let timePart = String(modified.timeIntervalSince1970.bitPattern, radix: 16)
        let nodePart = String(node, radix: 16)
        let tag =
            "\"\(sizePart)-\(timePart)-\(nodePart)\""
        return Entry(path: path, isDirectory: isDirectory, size: size, modified: modified, etag: tag)
    }

    // MARK: Reading

    /// The entry of a path (the root is `""`), nil when it does not exist.
    func stat(_ path: String) throws -> Entry? {
        guard let parts = Self.components(of: path) else { throw Failure.forbidden }
        if isHidden(parts) { return nil }
        let url = try resolve(parts)
        return attributes(url, path: parts.joined(separator: "/"))
    }

    /// The entries inside a folder (not the folder itself), sorted by name. Links and special files are left out.
    func children(of path: String) throws -> [Entry] {
        guard let parts = Self.components(of: path) else { throw Failure.forbidden }
        if isHidden(parts) { throw Failure.notFound }
        let url = try resolve(parts)
        guard let entry = attributes(url, path: parts.joined(separator: "/")), entry.isDirectory else {
            throw Failure.notFound
        }
        let names = (try? fileManager.contentsOfDirectory(atPath: url.path)) ?? []
        return names.sorted().compactMap { name -> Entry? in
            if name.hasPrefix(Self.temporaryPrefix) { return nil }
            if parts.isEmpty && name == Self.reservedName { return nil }
            if isHidden(parts + [name]) { return nil }
            return attributes(url.appendingPathComponent(name), path: (parts + [name]).joined(separator: "/"))
        }
    }

    /// The content of a file with its entry.
    func read(_ path: String) throws -> (entry: Entry, data: Data) {
        guard let parts = Self.components(of: path) else { throw Failure.forbidden }
        if isHidden(parts) { throw Failure.notFound }
        let url = try resolve(parts)
        guard let entry = attributes(url, path: parts.joined(separator: "/")) else { throw Failure.notFound }
        guard !entry.isDirectory else { throw Failure.notAllowed }
        guard let data = try? Data(contentsOf: url) else { throw Failure.io("read") }
        // The entry was taken before the read: take it again, so the version belongs to the bytes (a rewrite in
        // between shows as a different version, and the caller asks again).
        guard let again = attributes(url, path: entry.path), again.etag == entry.etag else {
            throw Failure.io("changed while reading")
        }
        return (entry, data)
    }

    // MARK: Writing

    enum Condition: Sendable, Equatable {
        case none
        /// `If-None-Match: *`
        case createOnly
        /// `If-Match: <etags>` (any of them)
        case matches([String])
    }

    /// Writes a file atomically. Returns the new entry and whether it was created.
    func write(_ path: String, data: Data, condition: Condition) throws -> (entry: Entry, created: Bool) {
        guard let parts = Self.components(of: path), !parts.isEmpty, !isHidden(parts) else { throw Failure.forbidden }
        let url = try resolve(parts)
        let parent = try resolve(Array(parts.dropLast()))
        guard let folder = attributes(parent, path: ""), folder.isDirectory else { throw Failure.conflict }
        let existing = attributes(url, path: parts.joined(separator: "/"))
        if let existing, existing.isDirectory { throw Failure.notAllowed }
        try check(condition, existing: existing)
        let temporary = parent.appendingPathComponent(Self.temporaryPrefix + UUID().uuidString)
        guard fileManager.createFile(atPath: temporary.path, contents: data) else { throw Failure.io("write") }
        if let permissions = try? fileManager.attributesOfItem(atPath: url.path)[.posixPermissions] {
            try? fileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: temporary.path)
        }
        guard rename(temporary.path, url.path) == 0 else {
            let reason = String(cString: strerror(errno))
            try? fileManager.removeItem(at: temporary)
            throw Failure.io(reason)
        }
        guard let entry = attributes(url, path: parts.joined(separator: "/")) else { throw Failure.io("write") }
        return (entry, existing == nil)
    }

    /// Creates a folder (not its parents).
    func makeFolder(_ path: String) throws {
        guard let parts = Self.components(of: path), !parts.isEmpty else { throw Failure.notAllowed }
        if isHidden(parts) { throw Failure.forbidden }
        let url = try resolve(parts)
        guard let folder = attributes(try resolve(Array(parts.dropLast())), path: ""), folder.isDirectory else {
            throw Failure.conflict
        }
        guard attributes(url, path: "") == nil else { throw Failure.notAllowed }
        do {
            try fileManager.createDirectory(at: url, withIntermediateDirectories: false)
        } catch {
            throw Failure.io("mkdir")
        }
    }

    /// Deletes a file or a folder with everything in it. The root cannot be deleted.
    func delete(_ path: String, condition: Condition) throws {
        guard let parts = Self.components(of: path), !parts.isEmpty else { throw Failure.forbidden }
        if isHidden(parts) { throw Failure.notFound }
        let url = try resolve(parts)
        guard let existing = attributes(url, path: parts.joined(separator: "/")) else { throw Failure.notFound }
        try check(condition, existing: existing)
        do {
            try fileManager.removeItem(at: url)
        } catch {
            throw Failure.io("delete")
        }
    }

    /// Moves a file or a folder. Returns whether the destination was created (not replaced).
    func move(from source: String, to destination: String, overwrite: Bool) throws -> Bool {
        guard let from = Self.components(of: source), !from.isEmpty,
            let to = Self.components(of: destination), !to.isEmpty
        else { throw Failure.forbidden }
        if isHidden(to) { throw Failure.forbidden }
        if isHidden(from) { throw Failure.notFound }
        // A folder cannot be moved into itself.
        if to.count > from.count, Array(to.prefix(from.count)) == from { throw Failure.forbidden }
        let sourceURL = try resolve(from)
        let destinationURL = try resolve(to)
        guard attributes(sourceURL, path: from.joined(separator: "/")) != nil else { throw Failure.notFound }
        guard let folder = attributes(try resolve(Array(to.dropLast())), path: ""), folder.isDirectory else {
            throw Failure.conflict
        }
        let existing = attributes(destinationURL, path: to.joined(separator: "/"))
        if existing != nil {
            guard overwrite else { throw Failure.preconditionFailed }
            if from == to { return false }
            do {
                try fileManager.removeItem(at: destinationURL)
            } catch {
                throw Failure.io("replace")
            }
        }
        guard rename(sourceURL.path, destinationURL.path) == 0 else {
            throw Failure.io(String(cString: strerror(errno)))
        }
        return existing == nil
    }

    private func check(_ condition: Condition, existing: Entry?) throws {
        switch condition {
        case .none: break
        case .createOnly:
            if existing != nil { throw Failure.preconditionFailed }
        case .matches(let tags):
            guard let existing, tags.contains("*") || tags.contains(where: { Self.sameTag($0, existing.etag) }) else {
                throw Failure.preconditionFailed
            }
        }
    }

    /// ETags compared strongly: a weak tag (`W/"x"`) never matches in `If-Match`.
    static func sameTag(_ candidate: String, _ etag: String) -> Bool {
        !candidate.hasPrefix("W/") && candidate == etag
    }
}
