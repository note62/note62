import Foundation
import VaultKit

/// The CSS snippets of a vault (`.note62/snippets/<name>.css`, docs/14): the one other part of `.note62/` that is
/// synchronized, and the only one that is handled like a note (conflicts, deletions, the history and the safeguards
/// are the normal ones). Which snippets are switched on is a setting of the device and never leaves it. Only a `.css`
/// file directly in the folder is carried.
enum SnippetPaths {
    static let folder = ".note62/snippets/"
    /// The most a snippet may have, the same as the app takes when it loads one (`CSSSnippets.maxBytes`).
    static let maxBytes: Int64 = 128 * 1024

    /// `.note62/snippets/<name>.css`: a plain file name (no folder, not hidden, no control characters).
    static func isSnippet(_ path: String) -> Bool {
        guard path.hasPrefix(folder) else { return false }
        let name = path.dropFirst(folder.count)
        return name.lowercased().hasSuffix(".css") && name.count > 4 && !name.hasPrefix(".")
            && !name.contains("/") && name.utf8.count <= 255
            && !name.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    /// The snippets of the vault at `root`. A link (or a folder above them that is one) is listed with a size over every
    /// limit, so that the engine leaves it alone and reports it as skipped instead of taking it for deleted; a folder
    /// that cannot be listed makes the scan incomplete (`unreadable`), like the journal's.
    ///
    /// `statError` says why an item cannot be looked at (`nil`: it can); a test injects failures that the file
    /// permissions of the user running it (root in CI) would not cause.
    static func scan(
        in root: URL, ignoring isIgnored: (String) -> Bool = { _ in false },
        statError: (String) -> Int32? = SnippetPaths.lookupError
    ) -> (files: [LocalFileInfo], unreadable: [String]) {
        let manager = FileManager.default
        var folder = root
        for component in componentNames {
            folder.appendPathComponent(component, isDirectory: true)
            // Only a path that is really not there is an empty scan; one that cannot be looked at (no permission
            // on a folder above it) must not look empty, or the engine would take its snippets for deleted.
            if let error = statError(folder.path) {
                return ([], error == ENOENT ? [] : [String(Self.folder.dropLast())])
            }
            switch type(of: folder) {
            case .typeDirectory: continue
            default: return ([], [String(Self.folder.dropLast())])
            }
        }
        guard let names = try? manager.contentsOfDirectory(atPath: folder.path) else {
            return ([], [String(Self.folder.dropLast())])
        }
        var files: [LocalFileInfo] = []
        var unreadable: [String] = []
        // A snippet that is only a placeholder (iCloud Drive) is not deleted: the scan is not complete.
        let present = Set(names)
        for name in names {
            guard let real = CloudPlaceholder.realName(of: name), !present.contains(real),
                isSnippet(Self.folder + real), !isIgnored(Self.folder + real)
            else { continue }
            unreadable.append(Self.folder + real)
        }
        for name in names.sorted() where isSnippet(Self.folder + name) && !isIgnored(Self.folder + name) {
            let file = folder.appendingPathComponent(name)
            let path = Self.folder + name
            // Gone since the listing: deleted. Still there but unreadable: the scan must not look complete.
            guard statError(file.path) == nil, let attributes = try? manager.attributesOfItem(atPath: file.path) else {
                if statError(file.path) != ENOENT { unreadable.append(path) }
                continue
            }
            switch attributes[.type] as? FileAttributeType {
            case .typeRegular:
                let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                files.append(
                    LocalFileInfo(
                        path: path, size: (attributes[.size] as? NSNumber)?.int64Value ?? 0, modified: modified))
            case .typeSymbolicLink:
                files.append(LocalFileInfo(path: path, size: Int64.max, modified: 0))
            default:
                continue
            }
        }
        return (files, unreadable)
    }

    /// A snippet renamed on the other device (also by case only, which is how a case-insensitive volume names the
    /// same file). A name that is taken by another file is refused.
    static func renameFile(from: URL, to: URL, _ source: String, _ destination: String) throws {
        let taken = FileManager.default.fileExists(atPath: to.path)
        if taken && VaultPath.folded(source) != VaultPath.folded(destination) {
            throw VaultError.alreadyExists(destination)
        }
        guard rename(from.path, to.path) == 0 else {
            throw VaultError.io(path: source, message: String(cString: strerror(errno)))
        }
    }

    /// The error of `lstat` for `path`, `nil` when it succeeds.
    static func lookupError(_ path: String) -> Int32? {
        var info = stat()
        return lstat(path, &info) == 0 ? nil : errno
    }

    private static let componentNames = [".note62", "snippets"]

    private static func type(of url: URL) -> FileAttributeType? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
    }

    /// What the app would apply: UTF-8 text. (Larger files are left out by ``SyncOptions/sizeLimit(for:)``.)
    static func isAcceptable(_ data: Data) -> Bool { String(data: data, encoding: .utf8) != nil }
}

extension SyncOptions {
    /// The most a file may have to be synchronized: ``maximumFileSize``, and for a snippet its own smaller limit.
    func sizeLimit(for path: String) -> Int64 {
        SnippetPaths.isSnippet(path) ? min(maximumFileSize, SnippetPaths.maxBytes) : maximumFileSize
    }
}
