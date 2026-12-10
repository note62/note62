import Foundation

/// Content of `.note62/vault.json`.
public struct VaultManifest: Codable, Sendable, Equatable {
    /// Format version written by this build.
    public static let currentFormatVersion = 1

    /// Stable identity of the vault, survives moving or renaming the folder.
    public var vaultID: UUID
    /// Version of the vault format (`docs/02-format.md`). A newer version than this build knows is refused.
    public var formatVersion: Int
    /// Display name (the folder name when the vault was created).
    public var name: String
}

/// A folder opened as a Note62 vault.
///
/// A vault is an ordinary folder plus a hidden `.note62/` folder (see `docs/01-architektura.md`). All paths
/// in the API are relative to the root (`/`-separated, see ``VaultPath``). Operations are synchronous and
/// blocking; call them off the main thread for large vaults.
///
/// Symbolic links are never followed: a link to a folder or a file is not part of the vault (the tree
/// reports it as an issue), and read/write/move operations refuse to go through one.
public struct Vault: Sendable {
    /// Name of the hidden metadata folder.
    public static let metadataFolderName = ".note62"
    /// Name of the vault's trash folder (at the vault root, ignored by tree and watchers).
    public static let trashFolderName = ".trash"

    public let rootURL: URL
    public let manifest: VaultManifest
    public let ignoreRules: IgnoreRules

    public var id: UUID { manifest.vaultID }
    public var name: String { manifest.name }

    init(rootURL: URL, manifest: VaultManifest, ignoreRules: IgnoreRules) {
        self.rootURL = rootURL
        self.manifest = manifest
        self.ignoreRules = ignoreRules
    }

    /// Opens `folder` as a vault and creates `.note62/vault.json` (new `vaultID`, current format version) when
    /// it is missing.
    ///
    /// - Parameter ignore: extra ignore rules. When `nil`, the `ignore` array (strings) from
    ///   `.note62/settings.json` is used if present; a missing or malformed settings file means "no extra
    ///   patterns".
    /// - Throws: ``VaultError/invalidManifest(_:)`` when `vault.json` exists but is unreadable,
    ///   ``VaultError/unsupportedFormatVersion(_:)`` when it comes from a newer format.
    public static func open(at folder: URL, ignore: IgnoreRules? = nil) throws -> Vault {
        let root = URL(fileURLWithPath: folder.standardizedFileURL.path, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory) else {
            throw VaultError.notFound(root.path)
        }
        guard isDirectory.boolValue else { throw VaultError.invalidPath(root.path) }

        let metadata = root.appendingPathComponent(metadataFolderName, isDirectory: true)
        let manifestURL = metadata.appendingPathComponent("vault.json")
        // The metadata folder and the manifest must be real items: a symbolic link would make the vault
        // identity (or a freshly created manifest) live outside the selected folder.
        for item in [metadata, manifestURL] where FileKind.of(path: item.path) == .symbolicLink {
            throw VaultError.symbolicLink(item.path)
        }
        let manifest: VaultManifest
        if FileKind.of(path: manifestURL.path) != .missing {
            manifest = try readManifest(at: manifestURL)
        } else {
            do {
                try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
            } catch {
                throw VaultError.io(metadata.path, error)
            }
            let created = VaultManifest(
                vaultID: UUID(), formatVersion: VaultManifest.currentFormatVersion, name: root.lastPathComponent)
            // Exclusive creation: when another opener (thread or process) wins the race, adopt its manifest.
            if try AtomicFile.createExclusively(encodeManifest(created), at: manifestURL) {
                manifest = created
            } else {
                manifest = try readManifest(at: manifestURL)
            }
        }
        let rules = ignore ?? IgnoreRules(patterns: readIgnorePatterns(in: metadata))
        return Vault(rootURL: root, manifest: manifest, ignoreRules: rules)
    }

    /// Reads the manifest of an existing vault. An empty or half-written file (another opener is just
    /// creating it on a file system without atomic publishing) is retried briefly before it is an error.
    private static func readManifest(at url: URL) throws -> VaultManifest {
        var attempt = 0
        while true {
            do {
                return try readManifestOnce(at: url)
            } catch VaultError.invalidManifest where attempt < 40 {
                attempt += 1
                Thread.sleep(forTimeInterval: 0.025)
            }
        }
    }

    private static func readManifestOnce(at url: URL) throws -> VaultManifest {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw VaultError.invalidManifest("\(url.path): \((error as NSError).localizedDescription)")
        }
        let manifest: VaultManifest
        do {
            manifest = try JSONDecoder().decode(VaultManifest.self, from: data)
        } catch {
            throw VaultError.invalidManifest("\(url.path): \(error)")
        }
        guard manifest.formatVersion <= VaultManifest.currentFormatVersion else {
            throw VaultError.unsupportedFormatVersion(manifest.formatVersion)
        }
        return manifest
    }

    private static func encodeManifest(_ manifest: VaultManifest) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            return try encoder.encode(manifest) + Data("\n".utf8)
        } catch {
            throw VaultError.invalidManifest("\(error)")
        }
    }

    private static func readIgnorePatterns(in metadata: URL) -> [String] {
        let url = metadata.appendingPathComponent("settings.json")
        guard let data = try? Data(contentsOf: url),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let patterns = object["ignore"] as? [String]
        else { return [] }
        return patterns
    }

    // MARK: Paths

    /// True when the item is not part of the vault's content: the `.note62/` folder at the root or something
    /// matched by the ignore rules.
    public func isExcluded(_ path: String, isDirectory: Bool) -> Bool {
        let parts = VaultPath.components(path)
        if let first = parts.first, VaultPath.folded(first) == Self.metadataFolderName { return true }
        return ignoreRules.isIgnoredWithAncestors(path, isDirectory: isDirectory)
    }

    /// Absolute URL of a vault-relative path. Never follows symbolic links.
    ///
    /// - Throws: ``VaultError/invalidPath(_:)`` for empty, absolute or `..` paths and for anything inside
    ///   `.note62/` or `.trash/` (those have their own API), ``VaultError/symbolicLink(_:)`` when the path
    ///   or one of its existing parents is a symbolic link.
    public func url(for path: String) throws -> URL {
        try resolve(path, allowTrash: false)
    }

    func resolve(_ path: String, allowTrash: Bool) throws -> URL {
        let parts = try VaultPath.validatedComponents(path)
        let first = VaultPath.folded(parts[0])
        if first == Self.metadataFolderName || (!allowTrash && first == Self.trashFolderName) {
            throw VaultError.invalidPath(path)
        }
        var current = rootURL.path
        for part in parts {
            current += "/" + part
            if FileKind.of(path: current) == .symbolicLink { throw VaultError.symbolicLink(path) }
        }
        // Defense in depth: whatever the validation above let through, the final path must lie strictly below
        // the vault root, compared by whole components of the standardized path.
        let result = URL(fileURLWithPath: current)
        let rootComponents = VaultPath.components(rootURL.standardizedFileURL.path)
        let resultComponents = VaultPath.components(result.standardizedFileURL.path)
        guard resultComponents.count > rootComponents.count,
            zip(rootComponents, resultComponents).allSatisfy({ $0.unicodeScalars.elementsEqual($1.unicodeScalars) })
        else { throw VaultError.invalidPath(path) }
        return result
    }

    /// Relative path of a file URL inside the vault, or `nil` when it lies outside.
    public func relativePath(of url: URL) -> String? {
        let rootParts = VaultPath.components(rootURL.path)
        let urlParts = VaultPath.components(url.standardizedFileURL.path)
        guard VaultPath.isDescendant(urlParts.joined(separator: "/"), of: rootParts.joined(separator: "/")),
            urlParts.count >= rootParts.count
        else { return nil }
        return urlParts.dropFirst(rootParts.count).joined(separator: "/")
    }
}

/// Kind of a file system item as seen by `lstat` (links are not followed).
enum FileKind: Equatable {
    case file, directory, symbolicLink, other, missing

    /// Like ``of(path:)``, but an item that cannot be inspected (anything but "does not exist") is an error
    /// instead of being treated as present.
    static func inspect(path: String) throws -> FileKind {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: path)
        } catch {
            let code = (error as NSError).code
            if code == NSFileNoSuchFileError || code == NSFileReadNoSuchFileError || code == Int(ENOENT) {
                return .missing
            }
            throw VaultError.io(path, error)
        }
        return of(path: path)
    }

    static func of(path: String) -> FileKind {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: path)
        } catch {
            // Only "does not exist" is `missing`; an item we cannot stat (permissions, I/O) is treated as
            // present, so callers never write over or through something they could not inspect.
            let code = (error as NSError).code
            let noSuchFile = code == NSFileNoSuchFileError || code == NSFileReadNoSuchFileError || code == Int(ENOENT)
            return noSuchFile ? .missing : .other
        }
        switch attributes[.type] as? FileAttributeType {
        case .typeRegular: return .file
        case .typeDirectory: return .directory
        case .typeSymbolicLink: return .symbolicLink
        default: return .other
        }
    }
}
