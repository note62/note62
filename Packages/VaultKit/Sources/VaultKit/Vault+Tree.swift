import Foundation

/// A file or folder in the vault tree.
public struct VaultNode: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable {
        case file, directory
    }

    /// Last path component.
    public let name: String
    /// Path relative to the vault root (`""` for the root itself).
    public let path: String
    public let kind: Kind
    /// Size in bytes (0 for folders).
    public let size: Int64
    public let modified: Date?
    /// Children, folders first, then by name. Empty for files.
    public let children: [VaultNode]

    /// True for files with the `.md` extension (case-insensitive).
    public var isNote: Bool { kind == .file && (name as NSString).pathExtension.lowercased() == "md" }
}

/// Something the scan could not include or could not read. A scan never aborts because of one bad item.
public struct VaultIssue: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable {
        /// A symbolic link was skipped (never followed, not part of the tree).
        case symbolicLink
        /// A folder could not be listed or a file could not be read.
        case unreadable
        /// A note is not valid UTF-8 (only checked with `verifyNotes`).
        case notUTF8
        /// A folder that was already visited under another path (bind mount, hard-linked folder).
        case duplicateDirectory
    }

    public let path: String
    public let kind: Kind
    public let message: String
}

/// Result of ``Vault/scan(subtree:verifyNotes:)``.
public struct VaultTree: Sendable {
    /// The scanned folder. `nil` only for a subtree scan of a path that does not exist, is ignored or is a
    /// symbolic link.
    public let root: VaultNode?
    public let issues: [VaultIssue]

    /// All files below the root (flattened, depth-first).
    public var files: [VaultNode] { Self.flatten(root).filter { $0.kind == .file } }
    /// All notes (`.md`) below the root.
    public var notes: [VaultNode] { files.filter(\.isNote) }

    private static func flatten(_ node: VaultNode?) -> [VaultNode] {
        guard let node else { return [] }
        return [node] + node.children.flatMap { flatten($0) }
    }
}

extension Vault {
    /// Walks the vault (or one folder of it) and returns the tree.
    ///
    /// Ignored items (see ``IgnoreRules``), `.note62/` and symbolic links are left out; symbolic links and
    /// unreadable items are listed in ``VaultTree/issues`` instead of failing the walk. Folders are
    /// visited once (identified by device and inode), so loops cannot occur.
    ///
    /// - Parameters:
    ///   - subtree: folder to scan, relative to the root; `""` scans the whole vault. Used to react to
    ///     ``VaultChange/subtreeChanged(_:)``.
    ///   - verifyNotes: also read every `.md` file and report invalid UTF-8 and unreadable files.
    public func scan(subtree: String = "", verifyNotes: Bool = false) throws -> VaultTree {
        try verifyRoot()
        // Spellings such as `sub/`, `sub//` or `/sub` all mean `sub`; every path in the result is canonical
        // (no empty components), so it can be passed to `readNote` and the other operations.
        let parts = VaultPath.components(subtree)
        guard !parts.contains(".") && !parts.contains("..") else { throw VaultError.invalidPath(subtree) }
        let subtree = parts.joined(separator: "/")
        var walker = TreeWalker(vault: self, verifyNotes: verifyNotes)
        if subtree.isEmpty {
            guard let root = walker.walkDirectory(path: "", name: rootURL.lastPathComponent) else {
                throw VaultError.io(path: rootURL.path, message: walker.issues.first?.message ?? "unreadable")
            }
            return VaultTree(root: root, issues: walker.issues)
        }
        let url: URL
        do {
            url = try self.url(for: subtree)
        } catch VaultError.symbolicLink {
            return VaultTree(root: nil, issues: [VaultIssue(path: subtree, kind: .symbolicLink, message: "skipped")])
        }
        guard !isExcluded(subtree, isDirectory: true), FileKind.of(path: url.path) == .directory else {
            return VaultTree(root: nil, issues: [])
        }
        let root = walker.walkDirectory(path: subtree, name: VaultPath.name(of: subtree))
        return VaultTree(root: root, issues: walker.issues)
    }
}

private struct TreeWalker {
    let vault: Vault
    let verifyNotes: Bool
    var issues: [VaultIssue] = []
    private var visited = Set<String>()

    init(vault: Vault, verifyNotes: Bool) {
        self.vault = vault
        self.verifyNotes = verifyNotes
    }

    private func absolute(_ path: String) -> String {
        path.isEmpty ? vault.rootURL.path : vault.rootURL.path + "/" + path
    }

    mutating func walkDirectory(path: String, name: String) -> VaultNode? {
        let directory = absolute(path)
        let attributes = try? FileManager.default.attributesOfItem(atPath: directory)
        if let identity = Self.identity(attributes), !visited.insert(identity).inserted {
            issues.append(VaultIssue(path: path, kind: .duplicateDirectory, message: "already visited"))
            return nil
        }
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: directory)
        } catch {
            issues.append(VaultIssue(path: path, kind: .unreadable, message: (error as NSError).localizedDescription))
            return nil
        }
        var children: [VaultNode] = []
        for childName in names {
            if let node = walkItem(parent: path, name: childName) { children.append(node) }
        }
        children.sort(by: Self.order)
        return VaultNode(
            name: name, path: path, kind: .directory, size: 0,
            modified: attributes?[.modificationDate] as? Date, children: children)
    }

    private mutating func walkItem(parent: String, name: String) -> VaultNode? {
        let path = VaultPath.join(parent, name)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: absolute(path)) else {
            issues.append(VaultIssue(path: path, kind: .unreadable, message: "cannot stat"))
            return nil
        }
        let type = attributes[.type] as? FileAttributeType
        let isDirectory = type == .typeDirectory
        if vault.isExcluded(path, isDirectory: isDirectory) { return nil }
        switch type {
        case .typeSymbolicLink:
            issues.append(VaultIssue(path: path, kind: .symbolicLink, message: "symbolic links are not followed"))
            return nil
        case .typeDirectory:
            return walkDirectory(path: path, name: name)
        case .typeRegular:
            let node = VaultNode(
                name: name, path: path, kind: .file,
                size: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
                modified: attributes[.modificationDate] as? Date, children: [])
            if verifyNotes && node.isNote { verify(node) }
            return node
        default:
            return nil
        }
    }

    private mutating func verify(_ node: VaultNode) {
        do {
            let data = try vault.readFileData(components: VaultPath.components(node.path), path: node.path)
            if NoteText.decode(data) == nil {
                issues.append(VaultIssue(path: node.path, kind: .notUTF8, message: "invalid UTF-8"))
            }
        } catch {
            issues.append(
                VaultIssue(path: node.path, kind: .unreadable, message: (error as NSError).localizedDescription))
        }
    }

    private static func identity(_ attributes: [FileAttributeKey: Any]?) -> String? {
        guard let device = attributes?[.systemNumber] as? NSNumber,
            let inode = attributes?[.systemFileNumber] as? NSNumber
        else { return nil }
        return "\(device):\(inode)"
    }

    private static func order(_ a: VaultNode, _ b: VaultNode) -> Bool {
        if a.kind != b.kind { return a.kind == .directory }
        // Platform-independent order (Foundation's `compare` differs between Darwin and Linux):
        // Unicode scalar order of the lowercased names.
        let left = a.name.lowercased()
        let right = b.name.lowercased()
        return left == right ? a.name < b.name : left < right
    }
}
