import Clibgit2
import Foundation

/// Finds the repository of a vault with libgit2 (the folder itself or any parent).
public struct LibGit2Locator: GitRepositoryLocating {
    public init() {}

    public func repository(forVault vault: URL) async -> (any GitStateReading)? {
        await Task.detached(priority: .utility) { () -> LibGit2Repository? in
            try? LibGit2Repository(vault: vault)
        }.value
    }
}

/// Read-only access to one repository through libgit2. Each call opens its own handle (cheap) on a background task,
/// so calls never share a `git_repository` between threads and never run on the caller's thread.
public struct LibGit2Repository: GitStateReading {
    public let repositoryRoot: URL
    /// Path of the vault inside the repository, `/`-separated without a trailing slash; empty when the vault is the
    /// repository root.
    let vaultPrefix: String

    /// Opens the repository that holds `vault`, searching parents. Throws when there is none or it is bare.
    init(vault: URL) throws {
        let vaultPath = vault.resolvingSymlinksInPath().standardizedFileURL.path
        let handle = try RepositoryHandle(path: vaultPath, search: true)
        guard let work = handle.workDirectory else { throw GitError.invalidArgument("bare repository") }
        let root = URL(fileURLWithPath: work).resolvingSymlinksInPath().standardizedFileURL
        let rootPath = root.path
        if vaultPath == rootPath {
            vaultPrefix = ""
        } else if vaultPath.hasPrefix(rootPath == "/" ? "/" : rootPath + "/") {
            vaultPrefix = String(vaultPath.dropFirst(rootPath == "/" ? 1 : rootPath.count + 1))
        } else {
            throw GitError.invalidArgument("vault is outside of the work tree")
        }
        repositoryRoot = root
    }

    // MARK: - GitStateReading

    public func head() async throws -> GitHead {
        try await run { repo in
            if git_repository_head_unborn(repo.pointer) == 1 {
                // The branch the first commit will create is what HEAD names.
                var ref: OpaquePointer?
                guard git_reference_lookup(&ref, repo.pointer, "HEAD") >= 0, let ref else {
                    return .unborn(branch: "")
                }
                defer { git_reference_free(ref) }
                let target = git_reference_symbolic_target(ref).map { String(cString: $0) } ?? ""
                let prefix = "refs/heads/"
                return .unborn(branch: target.hasPrefix(prefix) ? String(target.dropFirst(prefix.count)) : target)
            }
            var ref: OpaquePointer?
            try LibGit2.check(git_repository_head(&ref, repo.pointer))
            defer { git_reference_free(ref) }
            if git_repository_head_detached(repo.pointer) == 1 {
                guard let oid = git_reference_target(ref) else { throw GitError.library(code: -1, message: "HEAD") }
                return .detached(commit: LibGit2.hex(oid.pointee))
            }
            let name = git_reference_shorthand(ref).map { String(cString: $0) } ?? ""
            return .branch(name)
        }
    }

    public func status() async throws -> [GitFileStatus] {
        let prefix = vaultPrefix
        return try await run { repo in
            var options = git_status_options()
            try LibGit2.check(git_status_options_init(&options, UInt32(GIT_STATUS_OPTIONS_VERSION)))
            options.show = GIT_STATUS_SHOW_INDEX_AND_WORKDIR
            // No UPDATE_INDEX: that would write the index. Literal pathspec: a vault folder named `a[1]` is no pattern.
            options.flags =
                GIT_STATUS_OPT_INCLUDE_UNTRACKED.rawValue | GIT_STATUS_OPT_RECURSE_UNTRACKED_DIRS.rawValue
                | GIT_STATUS_OPT_EXCLUDE_SUBMODULES.rawValue | GIT_STATUS_OPT_DISABLE_PATHSPEC_MATCH.rawValue

            func collect(_ options: inout git_status_options) throws -> [GitFileStatus] {
                var list: OpaquePointer?
                try LibGit2.check(git_status_list_new(&list, repo.pointer, &options))
                defer { git_status_list_free(list) }
                let count = git_status_list_entrycount(list)
                var result: [GitFileStatus] = []
                result.reserveCapacity(count)
                for index in 0..<count {
                    guard let entry = git_status_byindex(list, index)?.pointee else { continue }
                    guard let state = Self.state(of: entry.status) else { continue }
                    let delta = entry.index_to_workdir ?? entry.head_to_index
                    guard let path = delta?.pointee.new_file.path.map({ String(cString: $0) }),
                        let relative = Self.relative(path, toPrefix: prefix)
                    else { continue }
                    result.append(GitFileStatus(path: relative, state: state))
                }
                return result
            }

            if prefix.isEmpty { return try collect(&options) }
            // libgit2 compares bytes and on macOS stores names precomposed (core.precomposeunicode), while the file
            // system may hand the folder name back decomposed: the pathspec is the precomposed form. A repository
            // that holds decomposed names (precomposeunicode off) shows no changes for such a vault folder.
            guard let pattern = strdup(prefix.precomposedStringWithCanonicalMapping) else {
                throw GitError.library(code: -1, message: "out of memory")
            }
            defer { free(pattern) }  // `strdup`ed so the C string outlives the call
            var patterns: UnsafeMutablePointer<CChar>? = pattern
            return try withUnsafeMutablePointer(to: &patterns) { strings in
                options.pathspec = git_strarray(strings: strings, count: 1)
                return try collect(&options)
            }
        }
    }

    public func history(of path: String, limit: Int) async throws -> [GitCommit] {
        let repoPaths = try repositoryPaths(of: path)
        return try await run { repo in
            guard limit > 0, git_repository_head_unborn(repo.pointer) != 1 else { return [] }
            var walk: OpaquePointer?
            try LibGit2.check(git_revwalk_new(&walk, repo.pointer))
            defer { git_revwalk_free(walk) }
            git_revwalk_sorting(walk, GIT_SORT_TIME.rawValue)
            try LibGit2.check(git_revwalk_push_head(walk))

            var known: [String: String?] = [:]
            // Blob id of the file in a commit, `nil` when the commit has no such file. Memoised: a commit is
            // visited as itself and again as the parent of its children.
            func blobId(_ commit: OpaquePointer?) throws -> String? {
                let key = LibGit2.hex(git_commit_id(commit).pointee)
                if let cached = known[key] { return cached }
                var tree: OpaquePointer?
                try LibGit2.check(git_commit_tree(&tree, commit))
                defer { git_tree_free(tree) }
                var id: String?
                if let entry = try Self.lookupEntry(in: tree, paths: repoPaths) {
                    defer { git_tree_entry_free(entry) }
                    if git_tree_entry_type(entry) == GIT_OBJECT_BLOB {
                        id = LibGit2.hex(git_tree_entry_id(entry).pointee)
                    }
                }
                known[key] = id
                return id
            }

            var result: [GitCommit] = []
            var oid = git_oid()
            var scanned = 0
            while result.count < limit, scanned < Self.scanLimit, git_revwalk_next(&oid, walk) == 0 {
                scanned += 1
                var commit: OpaquePointer?
                try LibGit2.check(git_commit_lookup(&commit, repo.pointer, &oid))
                defer { git_commit_free(commit) }
                guard let current = try blobId(commit) else { continue }  // the file is not in this version
                var changed = true
                for parentIndex in 0..<git_commit_parentcount(commit) {
                    var parent: OpaquePointer?
                    try LibGit2.check(git_commit_parent(&parent, commit, parentIndex))
                    defer { git_commit_free(parent) }
                    // The same blob as in any parent: this commit did not bring the file in its present form.
                    if try blobId(parent) == current {
                        changed = false
                        break
                    }
                }
                if changed { result.append(Self.commitInfo(commit)) }
            }
            return result
        }
    }

    public func contents(of path: String, at revision: GitRevision, maxBytes: Int) async throws -> Data? {
        let repoPaths = try repositoryPaths(of: path)
        let revision = try Self.validated(revision)
        return try await run { repo in
            var commit: OpaquePointer?
            switch revision {
            case .head:
                if git_repository_head_unborn(repo.pointer) == 1 { return nil }
                var oid = git_oid()
                try LibGit2.check(git_reference_name_to_id(&oid, repo.pointer, "HEAD"))
                try LibGit2.check(git_commit_lookup(&commit, repo.pointer, &oid))
            case .commit(let hash):
                var oid = git_oid()
                try LibGit2.check(git_oid_fromstrn(&oid, hash, hash.utf8.count))
                var object: OpaquePointer?
                try LibGit2.check(
                    git_object_lookup_prefix(&object, repo.pointer, &oid, hash.utf8.count, GIT_OBJECT_COMMIT))
                commit = object
            }
            defer { git_commit_free(commit) }

            var tree: OpaquePointer?
            try LibGit2.check(git_commit_tree(&tree, commit))
            defer { git_tree_free(tree) }
            guard let entry = try Self.lookupEntry(in: tree, paths: repoPaths) else { return nil }
            defer { git_tree_entry_free(entry) }
            guard git_tree_entry_type(entry) == GIT_OBJECT_BLOB else { return nil }

            var blob: OpaquePointer?
            try LibGit2.check(git_blob_lookup(&blob, repo.pointer, git_tree_entry_id(entry)))
            defer { git_blob_free(blob) }
            let size = Int(git_blob_rawsize(blob))
            guard size <= maxBytes else { throw GitError.tooLarge(bytes: size) }
            guard size > 0, let raw = git_blob_rawcontent(blob) else { return Data() }
            return Data(bytes: raw, count: size)
        }
    }

    // MARK: - Helpers

    /// Commits scanned for one file history at most; a file that never changed must not walk a huge history.
    static let scanLimit = 50_000

    private func run<T: Sendable>(_ body: @escaping @Sendable (RepositoryHandle) throws -> T) async throws -> T {
        let root = repositoryRoot.path
        return try await Task.detached(priority: .utility) {
            try body(RepositoryHandle(path: root, search: false))
        }.value
    }

    /// Repository-relative path of a vault-relative one; rejects anything that leaves the vault.
    /// Candidate spellings (as given, precomposed, decomposed): Git compares bytes and a tree holds the form its
    /// author's tool wrote.
    func repositoryPaths(of path: String) throws -> [String] {
        let parts = Self.components(path)
        guard !parts.isEmpty, !parts.contains("."), !parts.contains("..") else {
            throw GitError.invalidArgument("path: \(path)")
        }
        let joined = parts.joined(separator: "/")
        let full = vaultPrefix.isEmpty ? joined : vaultPrefix + "/" + joined
        // Compared by bytes: `==` on String is canonical equivalence and would drop the other spelling.
        var spellings = [full]
        for form in [full.precomposedStringWithCanonicalMapping, full.decomposedStringWithCanonicalMapping]
        where !spellings.contains(where: { $0.utf8.elementsEqual(form.utf8) }) { spellings.append(form) }
        return spellings
    }

    /// First of the paths that exists in the tree (a new entry the caller frees), `nil` when none does.
    static func lookupEntry(in tree: OpaquePointer?, paths: [String]) throws -> OpaquePointer? {
        for path in paths {
            var entry: OpaquePointer?
            let code = git_tree_entry_bypath(&entry, tree, path)
            if code >= 0 { return entry }
            if code != Int32(GIT_ENOTFOUND.rawValue) { throw LibGit2.error(code) }
        }
        return nil
    }

    /// Splits at `/` by byte, not by `Character`: a `/` followed by a combining mark is one `Character`.
    static func components(_ path: String) -> [String] {
        path.utf8.split(separator: 0x2F).compactMap { String(Substring($0)) }
    }

    static func validated(_ revision: GitRevision) throws -> GitRevision {
        guard case .commit(let hash) = revision else { return revision }
        guard (4...40).contains(hash.utf8.count),
            hash.unicodeScalars.allSatisfy({ $0.isASCII && Character($0).isHexDigit })
        else {
            throw GitError.invalidArgument("revision: \(hash)")
        }
        return revision
    }

    /// Path of an entry relative to the vault, `nil` when it is outside of it.
    static func relative(_ path: String, toPrefix prefix: String) -> String? {
        if prefix.isEmpty { return path }
        // The folder is compared in NFC (Git may hold it decomposed); the rest keeps Git's spelling.
        let folder = components(prefix)
        let parts = components(path)
        guard parts.count > folder.count,
            zip(parts, folder).allSatisfy({
                $0.precomposedStringWithCanonicalMapping == $1.precomposedStringWithCanonicalMapping
            })
        else { return nil }
        return parts.dropFirst(folder.count).joined(separator: "/")
    }

    static func state(of flags: git_status_t) -> GitFileState? {
        func has(_ flag: git_status_t) -> Bool { flags.rawValue & flag.rawValue != 0 }
        if has(GIT_STATUS_CONFLICTED) { return .conflicted }
        if has(GIT_STATUS_WT_DELETED) || (has(GIT_STATUS_INDEX_DELETED) && !has(GIT_STATUS_WT_NEW)) {
            return .deleted
        }
        if has(GIT_STATUS_INDEX_NEW) || has(GIT_STATUS_WT_NEW) { return .added }
        let modified: [git_status_t] = [
            GIT_STATUS_INDEX_MODIFIED, GIT_STATUS_INDEX_TYPECHANGE, GIT_STATUS_INDEX_RENAMED,
            GIT_STATUS_WT_MODIFIED, GIT_STATUS_WT_TYPECHANGE, GIT_STATUS_WT_RENAMED, GIT_STATUS_WT_UNREADABLE,
        ]
        return modified.contains(where: has) ? .modified : nil
    }

    static func commitInfo(_ commit: OpaquePointer?) -> GitCommit {
        let author = git_commit_author(commit)?.pointee
        return GitCommit(
            id: LibGit2.hex(git_commit_id(commit).pointee),
            authorName: author?.name.map { String(cString: $0) } ?? "",
            authorEmail: author?.email.map { String(cString: $0) } ?? "",
            date: Date(timeIntervalSince1970: TimeInterval(git_commit_time(commit))),
            summary: git_commit_summary(commit).map { String(cString: $0) } ?? "",
            message: git_commit_message(commit).map { String(cString: $0) } ?? "")
    }
}

extension GitStateReading {
    /// `contents(of:at:maxBytes:)` with a 10 MB limit, enough for any note.
    public func contents(of path: String, at revision: GitRevision) async throws -> Data? {
        try await contents(of: path, at: revision, maxBytes: 10_000_000)
    }
}
