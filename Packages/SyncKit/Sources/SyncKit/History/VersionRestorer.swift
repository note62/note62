import Foundation

/// Restores a version from the history (the "Obnovit" and "Kopírovat" actions of the history window).
///
/// The file is replaced atomically through the local store (temporary file and rename). The version that is
/// replaced is first saved to the history, so a restore never loses anything and can be undone by restoring that
/// version again. The restored file is an ordinary local change: the next synchronization uploads it.
public struct VersionRestorer: Sendable {
    private let history: any VersionHistory
    private let local: any SyncLocalStore

    public init(history: any VersionHistory, local: any SyncLocalStore) {
        self.history = history
        self.local = local
    }

    /// Puts the content of `version` at `path` (the path of the version when omitted), replacing the file there.
    /// Returns the path. Throws ``HistoryError/changedMeanwhile(_:)`` when the file changed during the restore.
    @discardableResult
    public func restore(_ version: HistoryVersion, to path: String? = nil) async throws -> String {
        let target = path ?? version.path
        let data = try await history.data(for: version)
        guard let info = try await local.stat(target) else {
            guard try await local.write(data, to: target, expectedHash: nil) else {
                throw HistoryError.changedMeanwhile(target)
            }
            return target
        }
        _ = info
        let current = try await local.read(target)
        let currentHash = ContentHash.sha256Hex(current)
        if currentHash == version.hash { return target }  // already this version
        try await history.preserve(path: target, data: current, reason: .beforeRestore)
        guard try await local.write(data, to: target, expectedHash: currentHash) else {
            throw HistoryError.changedMeanwhile(target)
        }
        return target
    }

    /// Writes the version next to the file as `name (verze 2026-12-10 1530).ext` and leaves the file alone.
    /// Returns the path of the copy.
    public func restoreAsCopy(_ version: HistoryVersion, timeZone: TimeZone = .current) async throws -> String {
        let data = try await history.data(for: version)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        let stamp = formatter.string(from: version.time)
        let parts = Self.split(version.path)
        for counter in 1...1000 {
            let suffix = counter > 1 ? " \(counter)" : ""
            let candidate = parts.directory + parts.stem + " (verze \(stamp)\(suffix))" + parts.ext
            if try await local.write(data, to: candidate, expectedHash: nil) { return candidate }
        }
        throw HistoryError.changedMeanwhile(version.path)
    }

    private struct PathParts {
        var directory: String
        var stem: String
        var ext: String
    }

    private static func split(_ path: String) -> PathParts {
        let directory = path.lastIndex(of: "/").map { String(path[...$0]) } ?? ""
        let name = String(path.dropFirst(directory.count))
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else {
            return PathParts(directory: directory, stem: name, ext: "")
        }
        return PathParts(directory: directory, stem: String(name[..<dot]), ext: String(name[dot...]))
    }
}
