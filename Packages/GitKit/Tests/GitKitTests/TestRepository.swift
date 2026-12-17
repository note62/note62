import Clibgit2
import Foundation

/// A repository in a temporary folder, created and committed through libgit2 itself (no system `git`). Only for tests:
/// GitKit proper never writes.
final class TestRepository {
    let root: URL
    private var repo: OpaquePointer?

    /// - Parameter branch: name of the initial branch.
    init(branch: String = "main", at location: URL? = nil) throws {
        git_libgit2_init()
        root =
            (location
            ?? FileManager.default.temporaryDirectory.appendingPathComponent(
                "gitkit-\(UUID().uuidString)", isDirectory: true))
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var options = git_repository_init_options()
        try Self.check(git_repository_init_options_init(&options, UInt32(GIT_REPOSITORY_INIT_OPTIONS_VERSION)))
        options.flags = GIT_REPOSITORY_INIT_MKPATH.rawValue
        try branch.withCString { name in
            options.initial_head = name
            try Self.check(git_repository_init_ext(&repo, root.path, &options))
        }
    }

    deinit {
        git_repository_free(repo)
        try? FileManager.default.removeItem(at: root)
    }

    static func check(_ code: Int32) throws {
        guard code >= 0 else {
            throw NSError(
                domain: "TestRepository", code: Int(code),
                userInfo: [
                    NSLocalizedDescriptionKey: git_error_last().map { String(cString: $0.pointee.message) } ?? ""
                ])
        }
    }

    func write(_ path: String, _ text: String) throws {
        try writeData(path, Data(text.utf8))
    }

    func writeData(_ path: String, _ data: Data) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    func delete(_ path: String) throws {
        try FileManager.default.removeItem(at: root.appendingPathComponent(path))
    }

    /// Adds the paths to the index (`git add`).
    func stage(_ paths: [String]) throws {
        var index: OpaquePointer?
        try Self.check(git_repository_index(&index, repo))
        defer { git_index_free(index) }
        for path in paths { try Self.check(git_index_add_bypath(index, path)) }
        try Self.check(git_index_write(index))
    }

    /// Removes the paths from the index and the disk (`git rm`).
    func remove(_ paths: [String]) throws {
        var index: OpaquePointer?
        try Self.check(git_repository_index(&index, repo))
        defer { git_index_free(index) }
        for path in paths {
            try Self.check(git_index_remove_bypath(index, path))
            try? delete(path)
        }
        try Self.check(git_index_write(index))
    }

    /// Writes the files, stages everything given and commits. Returns the commit hash.
    @discardableResult
    func commit(
        _ files: [String: String] = [:], removing: [String] = [], message: String, author: String = "Ada Lovelace",
        at date: Date = Date(timeIntervalSince1970: 1_700_000_000), parents parentHashes: [String]? = nil,
        movingHead: Bool = true
    ) throws -> String {
        for (path, text) in files { try write(path, text) }
        try stage(Array(files.keys))
        if !removing.isEmpty { try remove(removing) }
        var index: OpaquePointer?
        try Self.check(git_repository_index(&index, repo))
        defer { git_index_free(index) }
        var treeId = git_oid()
        try Self.check(git_index_write_tree(&treeId, index))
        var tree: OpaquePointer?
        try Self.check(git_tree_lookup(&tree, repo, &treeId))
        defer { git_tree_free(tree) }
        var signature: UnsafeMutablePointer<git_signature>?
        try Self.check(
            git_signature_new(&signature, author, "ada@example.com", git_time_t(date.timeIntervalSince1970), 0))
        defer { git_signature_free(signature) }

        // Parents: the given ones (a merge, or a side branch), else the current HEAD.
        var hashes: [String] = parentHashes ?? []
        if parentHashes == nil, let head = try? headCommit() { hashes = [head] }
        var parentCommits: [OpaquePointer?] = []
        defer { parentCommits.forEach { git_commit_free($0) } }
        for hash in hashes {
            var oid = git_oid()
            try Self.check(git_oid_fromstr(&oid, hash))
            var parent: OpaquePointer?
            try Self.check(git_commit_lookup(&parent, repo, &oid))
            parentCommits.append(parent)
        }
        var commitId = git_oid()
        try parentCommits.withUnsafeMutableBufferPointer { buffer in
            try Self.check(
                git_commit_create(
                    &commitId, repo, movingHead ? "HEAD" : nil, signature, signature, nil, message, tree,
                    buffer.count, buffer.baseAddress)
            )
        }
        return hex(commitId)
    }

    func headCommit() throws -> String {
        var oid = git_oid()
        try Self.check(git_reference_name_to_id(&oid, repo, "HEAD"))
        return hex(oid)
    }

    func detachHead(at hash: String) throws {
        var oid = git_oid()
        try Self.check(git_oid_fromstr(&oid, hash))
        try Self.check(git_repository_set_head_detached(repo, &oid))
    }

    /// Records the path as unmerged (ancestor, ours and theirs differ), as a failed merge leaves it.
    func makeConflict(_ path: String) throws {
        var index: OpaquePointer?
        try Self.check(git_repository_index(&index, repo))
        defer { git_index_free(index) }
        func entry(_ text: String, stage: UInt16) throws -> git_index_entry {
            var oid = git_oid()
            try Self.check(git_blob_create_from_buffer(&oid, repo, text, text.utf8.count))
            var entry = git_index_entry()
            entry.mode = 0o100644
            entry.id = oid
            entry.flags = stage << 12
            return entry
        }
        try path.withCString { cPath in
            var ancestor = try entry("base\n", stage: 1)
            var ours = try entry("ours\n", stage: 2)
            var theirs = try entry("theirs\n", stage: 3)
            ancestor.path = cPath
            ours.path = cPath
            theirs.path = cPath
            try Self.check(git_index_conflict_add(index, &ancestor, &ours, &theirs))
        }
        try Self.check(git_index_write(index))
    }

    private func hex(_ oid: git_oid) -> String {
        var oid = oid
        var buffer = [CChar](repeating: 0, count: 41)
        git_oid_tostr(&buffer, buffer.count, &oid)
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }
}
