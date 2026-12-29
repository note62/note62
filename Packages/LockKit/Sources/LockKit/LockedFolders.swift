import Foundation

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// The folders of a vault that are marked as locked (docs/16): a note created in (or moved into) such a folder is
/// stored as `.md.n62lock` right away. Every folder is one small file `.note62/locked-folders/<id>.json`, where the
/// id is derived from the path, so two devices that mark folders offline never write the same file and a
/// synchronization just merges them.
public struct LockedFolderStorage: Sendable {
    public let vaultRoot: URL

    public init(vaultRoot: URL) {
        self.vaultRoot = vaultRoot
    }

    private struct Marker: Codable {
        var version = 1
        var path: String
    }

    var directory: URL { vaultRoot.appendingPathComponent(".note62/locked-folders", isDirectory: true) }

    private func url(for path: String) -> URL {
        directory.appendingPathComponent(Self.identifier(for: path) + ".json")
    }

    /// The file name stem of a folder: the first 16 bytes of SHA-256 over the normalized path, as hex.
    static func identifier(for path: String) -> String {
        let digest = SHA256.hash(data: Data(Self.normalized(path).utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    static func normalized(_ path: String) -> String {
        path.split(separator: "/").joined(separator: "/")
    }

    /// The marked folders. A damaged or foreign file is skipped (it must not make all folders look plain).
    public func paths() -> [String] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        var result: [String] = []
        for name in names.sorted() where name.hasSuffix(".json") && !name.hasPrefix(".") {
            guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)),
                let marker = try? JSONDecoder().decode(Marker.self, from: data), marker.version == 1,
                !Self.normalized(marker.path).isEmpty,
                name == Self.identifier(for: marker.path) + ".json"
            else { continue }
            result.append(Self.normalized(marker.path))
        }
        return result
    }

    /// Marks the folder (again: nothing changes).
    public func mark(_ path: String) throws {
        let path = Self.normalized(path)
        guard !path.isEmpty else { throw LockError.io("the vault root cannot be a locked folder") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try LockAtomicFile.write(try encoder.encode(Marker(path: path)), to: url(for: path))
    }

    /// Removes the mark of the folder and of every folder below it.
    public func unmark(_ path: String) throws {
        let path = Self.normalized(path)
        let prefix = (path + "/").unicodeScalars
        // By Unicode scalars (see ``isLocked``): a name that starts with a combining character is below its parent.
        // By what the file says, whatever its name is: a copy a synchronization left would protect the folder again.
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] {
            let file = directory.appendingPathComponent(name)
            guard name.lowercased().hasSuffix(".json"), !name.hasPrefix("."), let data = try? Data(contentsOf: file),
                let marked = (try? JSONDecoder().decode(Marker.self, from: data)).map({ Self.normalized($0.path) }),
                marked == path || marked.unicodeScalars.starts(with: prefix)
            else { continue }
            do { try FileManager.default.removeItem(at: file) } catch {
                throw LockError.io("cannot remove the mark of a locked folder")
            }
        }
    }

    /// The spelling that is compared: macOS volumes are usually case-insensitive and keep Unicode in either
    /// normalization, so `private` and `Private` are the same folder (an over-match only locks more).
    static func comparable(_ path: String) -> String {
        normalized(path).precomposedStringWithCanonicalMapping.lowercased()
    }

    /// Whether notes created in `folder` are locked: the folder or one of its parents is marked.
    public static func isLocked(folder: String, among marked: some Collection<String>) -> Bool {
        let folder = comparable(folder)
        guard !folder.isEmpty else { return false }
        // By Unicode scalars, like VaultKit splits paths: `hasPrefix` compares grapheme clusters, so a name that starts
        // with a combining character would not be seen below its parent.
        let scalars = folder.unicodeScalars
        return marked.contains {
            let mark = comparable($0)
            guard !mark.isEmpty else { return false }
            return scalars.elementsEqual(mark.unicodeScalars) || scalars.starts(with: (mark + "/").unicodeScalars)
        }
    }
}
