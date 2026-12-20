import Foundation

/// A file the app wrote into a new vault on its own (the welcome note, `AGENTS.md` of the wizard), with the hash of
/// what it wrote. The synchronization uses the record to tell an untouched starter file from a note of the user when
/// the vault is joined to a server that already holds one (#976).
public struct StarterFile: Codable, Sendable, Equatable {
    /// Path below the vault root.
    public var path: String
    /// SHA-256 of the bytes that were written, lowercase hexadecimal.
    public var sha256: String

    public init(path: String, sha256: String) {
        self.path = path
        self.sha256 = sha256
    }
}

extension Vault {
    /// Local state of this device, never synchronized (`.note62/` is not): the starter files of a new vault.
    static let starterFilesName = "starter-files.json"
    private static let starterFilesVersion = 1

    private struct StarterFilesStored: Codable {
        var version = Vault.starterFilesVersion
        var files: [StarterFile] = []
    }

    private var starterFilesURL: URL {
        rootURL.appendingPathComponent(Self.metadataFolderName).appendingPathComponent(Self.starterFilesName)
    }

    /// The starter files that were recorded and not forgotten yet. An unreadable or newer record is empty: nothing is
    /// then taken for a starter file.
    public func starterFiles() -> [StarterFile] {
        let url = starterFilesURL
        guard FileKind.of(path: url.path) == .file, let data = try? Data(contentsOf: url),
            data.count <= 1_000_000,
            let stored = try? JSONDecoder().decode(StarterFilesStored.self, from: data),
            stored.version == Self.starterFilesVersion
        else { return [] }
        return stored.files
    }

    /// Records that the app has just written `path` with content of the hash `sha256` (a record of the same path is
    /// replaced). Failing to record is harmless: the file is then taken for a note.
    public func recordStarterFile(path: String, sha256: String) {
        var files = starterFiles().filter { $0.path != path }
        files.append(StarterFile(path: path, sha256: sha256))
        write(files)
    }

    /// Drops the record: the files are notes from now on.
    public func forgetStarterFiles() {
        let url = starterFilesURL
        guard FileKind.of(path: url.path) == .file else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private func write(_ files: [StarterFile]) {
        let url = starterFilesURL
        // A link in place of the folder or the file is not followed.
        guard FileKind.of(path: url.deletingLastPathComponent().path) == .directory,
            [.file, .missing].contains(FileKind.of(path: url.path)),
            let data = try? JSONEncoder().encode(StarterFilesStored(files: files))
        else { return }
        try? data.write(to: url, options: .atomic)
    }
}
