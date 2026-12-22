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
    /// `false` for a file whose content is not on this device: dataless, or only a placeholder (its size is then 0).
    public var isDownloaded = true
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
    private var visited = Set<FileIdentity>()

    init(vault: Vault, verifyNotes: Bool) {
        self.vault = vault
        self.verifyNotes = verifyNotes
    }

    private func absolute(_ path: String) -> String {
        path.isEmpty ? vault.rootURL.path : vault.rootURL.path + "/" + path
    }

    mutating func walkDirectory(path: String, name: String, status knownStatus: FileStatus? = nil) -> VaultNode? {
        let directory = absolute(path)
        let status = knownStatus ?? FileStatus(path: directory)
        if let status, !visited.insert(status.identity).inserted {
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
        children.reserveCapacity(names.count)
        // A set: a folder of thousands of placeholders would be searched once for each of them.
        let present = Set(names)
        for childName in names {
            if let real = CloudPlaceholder.realName(of: childName) {
                // The placeholder is the file it stands for; beside the file itself it is nothing.
                if !present.contains(real), let node = walkPlaceholder(parent: path, name: childName, real: real) {
                    children.append(node)
                }
            } else if let node = walkItem(parent: path, name: childName) {
                children.append(node)
            }
        }
        children = Self.sorted(children)
        return VaultNode(
            name: name, path: path, kind: .directory, size: 0, modified: status?.modified, children: children)
    }

    private func walkPlaceholder(parent: String, name: String, real: String) -> VaultNode? {
        let path = VaultPath.join(parent, real)
        if parent.isEmpty && VaultPath.folded(real) == Vault.metadataFolderName { return nil }
        if vault.ignoreRules.isIgnored(path, isDirectory: false) { return nil }
        guard let status = FileStatus(path: absolute(VaultPath.join(parent, name))), status.kind == .regular
        else { return nil }
        var node = VaultNode(name: real, path: path, kind: .file, size: 0, modified: status.modified, children: [])
        node.isDownloaded = false
        return node
    }

    private mutating func walkItem(parent: String, name: String) -> VaultNode? {
        let path = VaultPath.join(parent, name)
        // `lstat` directly: building Foundation's attribute dictionary per item was the main cost of a scan.
        guard let status = FileStatus(path: absolute(path)) else {
            issues.append(VaultIssue(path: path, kind: .unreadable, message: "cannot stat"))
            return nil
        }
        // The parent of an item is never ignored (ignored folders are not entered) and the walk starts below a
        // checked folder, so only the item itself is tested; `.note62/` exists only at the root.
        if parent.isEmpty && VaultPath.folded(name) == Vault.metadataFolderName { return nil }
        if vault.ignoreRules.isIgnored(path, isDirectory: status.kind == .directory) { return nil }
        switch status.kind {
        case .symbolicLink:
            issues.append(VaultIssue(path: path, kind: .symbolicLink, message: "symbolic links are not followed"))
            return nil
        case .directory:
            return walkDirectory(path: path, name: name, status: status)
        case .regular:
            var node = VaultNode(
                name: name, path: path, kind: .file, size: status.size, modified: status.modified, children: [])
            node.isDownloaded = !vault.cloud.isDataless(path: absolute(path), flags: status.flags)
            if verifyNotes && node.isNote && node.isDownloaded { verify(node) }
            return node
        case .other:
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

    /// Folders first, then by name. Platform-independent order (Foundation's `compare` differs between Darwin and
    /// Linux): Unicode scalar order of the lowercased names. The keys are built once, not on every comparison.
    private static func sorted(_ nodes: [VaultNode]) -> [VaultNode] {
        nodes.map { (node: $0, key: $0.name.lowercased()) }
            .sorted { a, b in
                if a.node.kind != b.node.kind { return a.node.kind == .directory }
                return a.key == b.key ? a.node.name < b.node.name : a.key < b.key
            }
            .map(\.node)
    }
}

/// Device and inode of a file; two paths with the same value are the same folder.
struct FileIdentity: Hashable {
    let device: UInt64
    let inode: UInt64

    /// `st_dev` is signed on Darwin and can be negative; the bit pattern is what identifies the device.
    init<D: BinaryInteger, I: BinaryInteger>(device: D, inode: I) {
        self.device = UInt64(truncatingIfNeeded: device)
        self.inode = UInt64(truncatingIfNeeded: inode)
    }
}

/// The few `lstat` fields a scan needs.
struct FileStatus {
    enum Kind { case regular, directory, symbolicLink, other }

    let kind: Kind
    let size: Int64
    let modified: Date
    let identity: FileIdentity
    /// `st_flags` (0 where there is none).
    let flags: UInt32

    init?(path: String) {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        switch info.st_mode & S_IFMT {
        case S_IFREG: kind = .regular
        case S_IFDIR: kind = .directory
        case S_IFLNK: kind = .symbolicLink
        default: kind = .other
        }
        size = Int64(info.st_size)
        #if canImport(Darwin)
        let time = info.st_mtimespec
        #else
        let time = info.st_mtim
        #endif
        // Same arithmetic as Foundation's `modificationDate` (relative to the reference date), so the values are equal.
        modified = Date(
            timeIntervalSinceReferenceDate: TimeInterval(Int64(time.tv_sec) - 978_307_200) + TimeInterval(time.tv_nsec)
                / 1e9)
        identity = FileIdentity(device: info.st_dev, inode: info.st_ino)
        #if canImport(Darwin)
        flags = UInt32(info.st_flags)
        #else
        flags = 0
        #endif
    }
}
