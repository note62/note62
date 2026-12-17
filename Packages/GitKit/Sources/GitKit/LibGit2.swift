import Clibgit2
import Foundation

/// Thin wrappers over the C API: initialisation, errors and owned handles. Nothing here is public.
enum LibGit2 {
    /// `git_libgit2_init` counts its calls; one call per process is enough and the library is never shut down.
    private static let initialized: Bool = {
        git_libgit2_init() >= 0
    }()

    static func ensureInitialized() throws {
        guard initialized else { throw GitError.library(code: -1, message: "libgit2 could not be initialised") }
    }

    /// Throws the last libgit2 error for a negative return code.
    static func check(_ code: Int32) throws {
        guard code < 0 else { return }
        throw error(code)
    }

    static func error(_ code: Int32) -> GitError {
        var message = "unknown error"
        if let last = git_error_last(), let text = last.pointee.message {
            message = String(cString: text)
        }
        return .library(code: code, message: message)
    }

    static func hex(_ oid: git_oid) -> String {
        var oid = oid
        var buffer = [CChar](repeating: 0, count: Int(GIT_OID_MAX_HEXSIZE) + 1)
        git_oid_tostr(&buffer, buffer.count, &oid)
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }
}

/// An opened `git_repository`, freed when the owner goes away. One handle serves one call on one thread.
final class RepositoryHandle {
    let pointer: OpaquePointer

    /// Opens the repository at `path` exactly (no search of parents) unless `search` is set.
    init(path: String, search: Bool) throws {
        try LibGit2.ensureInitialized()
        var repo: OpaquePointer?
        let flags = search ? 0 : GIT_REPOSITORY_OPEN_NO_SEARCH.rawValue
        let code = git_repository_open_ext(&repo, path, flags, nil)
        guard code >= 0, let repo else { throw LibGit2.error(code) }
        pointer = repo
    }

    deinit { git_repository_free(pointer) }

    /// Work tree of the repository; `nil` for a bare one.
    var workDirectory: String? {
        git_repository_workdir(pointer).map { String(cString: $0) }
    }
}
