import Foundation

/// What the marks of the folders protected with the password say (docs/16): one file
/// `.note62/locked-folders/<id>.json` per folder, where the id is derived from its path. The one place that reads them
/// for the app, the agents and the journals.
///
/// A mark that is not downloaded, cannot be read or cannot be understood does not say which folder it protects. That is
/// not the same as no mark: ``Marks/unread`` and ``Marks/isListed`` tell it, and nothing readable may be written into a
/// folder such a mark could belong to.
public struct FolderProtection: Sendable {
    public struct Marks: Sendable, Equatable {
        /// The protected folders whose marks were read.
        public var folders: [String]
        /// The names (without the extension) of the marks that could not be read.
        public var unread: Set<String>
        /// False when the folder of the marks is there and cannot be listed.
        public var isListed: Bool

        public init(folders: [String] = [], unread: Set<String> = [], isListed: Bool = true) {
            self.folders = folders
            self.unread = unread
            self.isListed = isListed
        }

        /// Every mark is known.
        public var isComplete: Bool { isListed && unread.isEmpty }

        /// The protected folders as far as they can be told, when `known` are the folders of the vault (or those that
        /// matter; the ones above them count too): a mark that could not be read is recognized by its name.
        /// `isUnclear` when a mark is left that belongs to none of them (the folder is gone, or is spelled in another
        /// way now): it could belong to any folder.
        public func resolved(among known: some Sequence<String>) -> (folders: Set<String>, isUnclear: Bool) {
            guard !isComplete else { return (Set(folders), false) }
            var found = Set(folders)
            // Only a name made from a path can be the mark of a folder.
            var left = unread.filter(Self.isIdentifier)
            for path in known where !left.isEmpty {
                var folder = path
                while !folder.isEmpty {
                    for name in Self.identifiers(of: folder) where left.remove(name) != nil { found.insert(folder) }
                    folder = VaultPath.parent(of: folder)
                }
            }
            return (found, !isListed || !left.isEmpty)
        }

        /// The names the mark of the folder can have: systems keep a path in either Unicode normalization.
        fileprivate static func identifiers(of folder: String) -> [String] {
            [folder, folder.precomposedStringWithCanonicalMapping, folder.decomposedStringWithCanonicalMapping]
                .map(JournalStore.identifier)
        }

        private static func isIdentifier(_ name: String) -> Bool {
            name.utf8.count == 32
                && name.utf8.allSatisfy {
                    (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0)
                        || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains($0)
                }
        }
    }

    static let folder = Vault.metadataFolderName + "/locked-folders"

    let vault: Vault

    public init(vault: Vault) {
        self.vault = vault
    }

    public func marks() -> Marks {
        struct Mark: Decodable { var path: String }
        var marks = Marks()
        guard let names = JournalStore(vault: vault, components: VaultPath.components(Self.folder)).fileNames() else {
            marks.isListed = false
            return marks
        }
        for name in names.sorted() {
            // A file of iCloud that is not downloaded stands as a hidden placeholder.
            let real = CloudPlaceholder.realName(of: name)
            let file = real ?? name
            guard file.lowercased().hasSuffix(".json"), !file.hasPrefix(".") else { continue }
            // One without its content is not opened: that would wait for the download.
            let data =
                real == nil && vault.isDownloaded(Self.folder + "/" + name)
                ? try? Data(contentsOf: url(of: name)) : nil
            let path = data.flatMap { try? JSONDecoder().decode(Mark.self, from: $0) }
                .map { VaultPath.components($0.path).joined(separator: "/") }
            if let path, !path.isEmpty {
                marks.folders.append(path)
            } else {
                marks.unread.insert(String(file.dropLast(".json".count)))
            }
        }
        return marks
    }

    /// Asks the provider for the marks that are not here. Returns at once.
    public func requestDownload(of marks: Marks) {
        for name in marks.unread { vault.cloud.requestDownload(of: url(of: name + ".json")) }
    }

    /// Removes the mark of exactly this folder, also one that cannot be read.
    public func removeUnread(_ path: String) throws {
        let names = Set(Marks.identifiers(of: path)).map { $0 + ".json" }
        for file in names + names.map(CloudPlaceholder.name) {
            do { try FileManager.default.removeItem(at: url(of: file)) } catch {
                guard FileKind.of(path: url(of: file).path) == .missing else { throw error }
            }
        }
    }

    private func url(of name: String) -> URL {
        vault.rootURL.appendingPathComponent(Self.folder).appendingPathComponent(name)
    }
}
