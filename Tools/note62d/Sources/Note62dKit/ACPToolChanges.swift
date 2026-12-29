import Foundation
import MCPKit
import SyncKit
import VaultKit

#if canImport(Glibc)
import Glibc
#endif

// What keeps the write tools of a session and the working copy of its agent together (docs/13, "Note62 tools"): a
// tool does not touch what the agent has changed in its copy, and what a tool changed in the vault is put into the copy
// at once, so the end of a turn never writes an older file over it.

/// The changes the tools of one session make.
final class ACPToolChanges: @unchecked Sendable {
    private let copy: ACPWorkingCopy
    private let maxFileBytes: Int
    /// False once the token of the client is revoked or changed.
    private let authorized: @Sendable () -> Bool
    private let lock = NSLock()
    /// One call with the refresh after it at a time: a call that runs at the same time would otherwise bring the file
    /// of another one up to date before that one has written it.
    private let gate = WriteGate()
    /// The paths the running call asked to change.
    private var touched: Set<String> = []

    init(copy: ACPWorkingCopy, maxFileBytes: Int, authorized: @escaping @Sendable () -> Bool) {
        self.copy = copy
        self.maxFileBytes = maxFileBytes
        self.authorized = authorized
    }

    /// Called by a tool with every path it is about to change (a folder stands for what is below it).
    func willChange(_ path: String) throws {
        guard authorized() else { throw ToolError("The token is no longer valid. Nothing was changed.") }
        if let pending = copy.pendingChange(at: path) {
            throw ToolError(
                "You have changed '\(pending)' in your copy of the vault and that change is not in the vault yet, so "
                    + "the tool does not touch it. Finish your own changes first: they are saved when your turn ends. "
                    + "Nothing was changed.")
        }
        lock.withLock { _ = touched.insert(path) }
    }

    /// The tool, followed by bringing the copy up to date with what it changed (also when it failed halfway).
    func wrap(_ tool: MCPTool) -> MCPTool {
        var wrapped = tool
        let handler = tool.handler
        wrapped.handler = { [self] arguments in
            try await gate.exclusively {
                // Also for the tools that change nothing a path stands for (`empty_trash`).
                guard authorized() else { throw ToolError("The token is no longer valid. Nothing was changed.") }
                do {
                    let output = try await handler(arguments)
                    await refresh()
                    return output
                } catch {
                    await refresh()
                    throw error
                }
            }
        }
        return wrapped
    }

    private func refresh() async {
        let paths = lock.withLock {
            defer { touched = [] }
            return touched
        }
        guard !paths.isEmpty else { return }
        let copy = copy
        let limit = maxFileBytes
        await blockingWork { copy.refresh(paths, maxFileBytes: limit) }
    }
}

extension ACPWorkingCopy {
    /// Whether the file of the copy is what the vault gave it.
    private func isAsGiven(_ path: String, _ file: ACPCopyFile, _ base: ACPBaseEntry) -> Bool {
        if base.size == file.size, base.changed == file.changed { return true }
        return Self.contents(of: url(of: path), limit: base.size).map(ContentHash.sha256Hex) == base.hash
    }

    /// A path at or below `path` that the agent has written, made or removed in its copy and that is not in the vault;
    /// nil when there is none. Of the new files only notes count: nothing else is ever applied.
    func pendingChange(at path: String) -> String? {
        let scan = scan(at: path)
        if let folder = scan.unreadable.first { return folder }
        for given in basePaths(atOrBelow: path).sorted() {
            guard let file = scan.files[given], let base = base(of: given), isAsGiven(given, file, base) else {
                return given
            }
        }
        return scan.files.keys.sorted().first { base(of: $0) == nil && $0.lowercased().hasSuffix(".md") }
    }

    /// Brings what is at and below `paths` in the copy up to what the vault has now. A file the agent changed meanwhile
    /// stays: the end of the turn finds the conflict.
    func refresh(
        _ named: Set<String>, maxFileBytes: Int, beforeReplacing: (String) -> Void = { _ in },
        afterPlacing: (String) -> Void = { _ in }
    ) {
        // The names the tools were given stay too: that is what a removed or renamed file had.
        let paths = named.union(named.map(spelledInVault))
        var files: Set<String> = []
        var folders: Set<String> = []
        for path in paths {
            files.formUnion(basePaths(atOrBelow: path))
            files.insert(path)
            walkVault(path, files: &files, folders: &folders)
        }
        var found: [String: ACPCopyFile] = [:]
        for path in paths { found.merge(scan(at: path).files) { first, _ in first } }
        let untouched = files.filter { path in
            guard let base = base(of: path) else { return found[path] == nil }
            guard let file = found[path] else { return false }
            return isAsGiven(path, file, base)
        }.sorted()
        // Removals first: a move that only changes the case of a name is one file on some volumes.
        for path in untouched where !isShown(path, maxFileBytes: maxFileBytes) && base(of: path) != nil {
            beforeReplacing(path)
            guard takeAway(path) else { continue }
            dropBase(path)
            clearConflict(path)
        }
        removeEmptyFolders(under: paths)
        for folder in folders.sorted() { _ = makeFolders(VaultPath.components(folder)) }
        for path in untouched where isShown(path, maxFileBytes: maxFileBytes) {
            guard makeFolders(VaultPath.components(path).dropLast()) else { continue }
            beforeReplacing(path)
            install(path, maxFileBytes: maxFileBytes, afterPlacing: afterPlacing)
        }
    }

    // The agent goes on working while the copy is brought up to date, so nothing is decided by an earlier look: a file
    // is moved away first and then looked at, and a new one is put only where there is none. Everything is done in
    // folders opened without following a link, so one put in the place of a folder leads nowhere.

    /// Takes the file of `path` out of the copy when it is still what the vault gave; false when the agent has changed
    /// or removed it (its change stays).
    private func takeAway(_ path: String) -> Bool {
        guard let base = base(of: path) else { return false }
        guard let name = VaultPath.components(path).last, let folder = openFolder(of: path) else { return false }
        defer { close(folder) }
        let aside = directory.appendingPathComponent("aside-" + UUID().uuidString)
        guard renameat(folder, name, AT_FDCWD, aside.path) == 0 else { return false }
        defer { unlink(aside.path) }
        if Self.contents(of: aside, limit: base.size).map(ContentHash.sha256Hex) == base.hash { return true }
        // The agent's: back where it was, unless it has made a newer file there meanwhile.
        if linkat(AT_FDCWD, aside.path, folder, name, 0) != 0, errno != EEXIST {
            _ = renameat(AT_FDCWD, aside.path, folder, name)  // a folder the agent made there has no second name
        }
        return false
    }

    /// Puts the file of the vault at `path` into the copy, in place of what the vault gave before. A file the agent
    /// has written there stays, with what it was given as its base, so the end of the turn finds the conflict.
    private func install(_ path: String, maxFileBytes: Int, afterPlacing: (String) -> Void) {
        let source = policy.vault.rootURL.appendingPathComponent(path)
        guard let data = Self.contents(of: source, limit: maxFileBytes), !Self.looksLocked(data) else { return }
        let new = directory.appendingPathComponent("new-" + UUID().uuidString)
        guard
            FileManager.default.createFile(atPath: new.path, contents: data, attributes: [.posixPermissions: 0o600])
        else { return }
        defer { unlink(new.path) }
        if base(of: path) != nil, !takeAway(path) { return }
        guard let name = VaultPath.components(path).last, let folder = openFolder(of: path) else {
            // The agent took the folder away in between: not a deletion of the note.
            dropBase(path)
            return
        }
        defer { close(folder) }
        guard linkat(AT_FDCWD, new.path, folder, name, 0) == 0 else {
            // The agent made a file there in between: it is a change to the text of the vault it has not seen.
            dropBase(path)
            return
        }
        unlink(new.path)
        afterPlacing(path)
        // The agent can write there from the first moment. The size and the time (taken before the read) are the ones of
        // `data` only when what is read still is `data`; otherwise a time no file has makes the next look compare the text.
        let read = readFile(path, limit: data.count)
        let unknown = ACPCopyFile(size: data.count, changed: -1)
        setBase(
            path, hash: ContentHash.sha256Hex(data),
            of: read.flatMap { $0.data == data ? $0.file : nil } ?? unknown)
    }

    /// The visible files and folders of the vault at and below `path`.
    private func walkVault(_ path: String, files: inout Set<String>, folders: inout Set<String>) {
        var info = stat()
        let url = policy.vault.rootURL.appendingPathComponent(path)
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
            vaultSpells(path), !policy.isHidden(path, isDirectory: true)
        else { return }
        folders.insert(path)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? [] {
            let child = VaultPath.join(path, name)
            var childInfo = stat()
            guard lstat(url.appendingPathComponent(name).path, &childInfo) == 0 else { continue }
            if childInfo.st_mode & S_IFMT == S_IFDIR {
                walkVault(child, files: &files, folders: &folders)
            } else {
                files.insert(child)
            }
        }
    }

    /// `path` as the vault spells it on the disk, folder by folder. A volume that does not tell the cases apart lets a
    /// tool name a folder in other cases than it has. What is not there (any more) keeps the spelling it was given.
    private func spelledInVault(_ path: String) -> String {
        var folder = policy.vault.rootURL
        var spelled = ""
        for part in VaultPath.components(path) {
            var name = part
            var info = stat()
            if lstat(folder.appendingPathComponent(part).path, &info) == 0 {
                let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
                if !names.contains(part) { name = names.first { NoteAccess.key($0) == NoteAccess.key(part) } ?? part }
            }
            folder.appendPathComponent(name)
            spelled = VaultPath.join(spelled, name)
        }
        return spelled
    }

    /// Whether the vault has something at `path` under exactly this spelling. A volume that does not tell the cases
    /// apart also answers to the old name of what was renamed only in them.
    private func vaultSpells(_ path: String) -> Bool {
        var folder = policy.vault.rootURL
        for part in VaultPath.components(path) {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            guard names.contains(part) else { return false }
            folder.appendPathComponent(part)
        }
        return true
    }

    /// Whether the vault has a file of exactly this spelling that the copy shows.
    private func isShown(_ path: String, maxFileBytes: Int) -> Bool {
        var folder = policy.vault.rootURL
        var info = stat()
        for part in VaultPath.components(path).dropLast() {
            folder.appendPathComponent(part)
            guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return false }
        }
        let name = (path as NSString).lastPathComponent
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        guard vaultSpells(path), lstat(folder.appendingPathComponent(name).path, &info) == 0,
            info.st_mode & S_IFMT == S_IFREG, Int(info.st_size) <= maxFileBytes
        else { return false }
        let lockedName = NoteAccess.key(name + Vault.lockedSuffix)
        if name.lowercased().hasSuffix(".md"), names.contains(where: { NoteAccess.key($0) == lockedName }) {
            return false
        }
        return !Self.isLocked(name) && !policy.isHidden(path, isDirectory: false)
    }

    /// Makes the folders of the copy, one by one, with the spelling of `parts`; false when one of them is something
    /// else (a link of the agent).
    private func makeFolders(_ parts: some Sequence<String>) -> Bool {
        var path = ""
        for part in parts {
            guard let parent = openFolder(of: VaultPath.join(path, part)) else { return false }
            defer { close(parent) }
            var info = stat()
            if fstatat(parent, part, &info, AT_SYMLINK_NOFOLLOW) == 0 {
                guard info.st_mode & S_IFMT == S_IFDIR else { return false }
                // Found under another spelling: the folder was renamed only in the cases of its name.
                let names = (try? FileManager.default.contentsOfDirectory(atPath: url(of: path).path)) ?? []
                let old = names.contains(part) ? nil : names.first { NoteAccess.key($0) == NoteAccess.key(part) }
                if let old, renameat(parent, old, parent, part) != 0 { return false }
            } else if mkdirat(parent, part, 0o700) != 0 {
                return false
            }
            path = VaultPath.join(path, part)
        }
        return true
    }

    /// Removes the folders at and below `paths` that the vault does not have any more and that are empty in the copy.
    private func removeEmptyFolders(under paths: Set<String>) {
        func remove(_ path: String) {
            var info = stat()
            let folder = url(of: path)
            guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return }
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
                remove(VaultPath.join(path, name))
            }
            if !vaultSpells(path), let name = VaultPath.components(path).last, let parent = openFolder(of: path) {
                unlinkat(parent, name, AT_REMOVEDIR)
                close(parent)
            }
        }
        paths.forEach(remove)
    }
}
