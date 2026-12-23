import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Race-free access to folders and files below the vault root.
///
/// Checking a path for symbolic links and using it afterwards are two steps; somebody who can write inside
/// the vault could swap a folder for a link in between. Everything that reads or changes content therefore
/// walks the path **component by component from the root descriptor** with `openat(O_NOFOLLOW)` and then
/// works relative to the descriptor it got (`openat`, `renameat`, `unlinkat`, `fstatat`): a link met on the
/// way is refused by the kernel itself, at the moment of use.
extension Vault {
    /// Opens the folder `components` below the root (the root itself for no components) and returns a new
    /// descriptor the caller must close. With `create` missing folders are made (`mkdirat`).
    ///
    /// - Parameter path: the path shown in errors.
    /// - Throws: ``VaultError/symbolicLink(_:)`` for a link on the way, ``VaultError/notFound(_:)`` for a missing
    ///   folder (without `create`), ``VaultError/invalidPath(_:)`` when a file is in the way.
    func openDirectory(_ components: [String], create: Bool, path: String) throws -> Int32 {
        try verifyRoot()
        var current = dup(rootHandle.descriptor)
        guard current >= 0 else { throw VaultError.io(path: path, message: String(cString: strerror(errno))) }
        var walked: [String] = []
        for part in components {
            walked.append(part)
            if create && mkdirat(current, part, 0o777) != 0 && errno != EEXIST {
                let code = errno
                close(current)
                throw VaultError.io(path: path, message: String(cString: strerror(code)))
            }
            let next = openat(current, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            let code = errno
            close(current)
            guard next >= 0 else { throw directoryError(code, walked: walked, path: path) }
            current = next
        }
        return current
    }

    private func directoryError(_ code: Int32, walked: [String], path: String) -> VaultError {
        switch code {
        case ENOENT:
            return .notFound(path)
        case ELOOP, ENOTDIR:
            // Linux reports a link met with `O_NOFOLLOW | O_DIRECTORY` as ENOTDIR, macOS as ELOOP.
            let kind = FileKind.of(path: rootURL.path + "/" + walked.joined(separator: "/"))
            return kind == .symbolicLink || code == ELOOP ? .symbolicLink(path) : .invalidPath(path)
        default:
            return .io(path: path, message: String(cString: strerror(code)))
        }
    }

    /// Reads a regular file (never through a link, never a device or pipe) given by its components.
    func readFileData(components: [String], path: String, maxBytes: Int? = nil) throws -> Data {
        guard let name = components.last else { throw VaultError.invalidPath(path) }
        let directory = try openDirectory(Array(components.dropLast()), create: false, path: path)
        defer { close(directory) }
        let descriptor = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            switch errno {
            case ENOENT:
                if !isDownloaded(path) { throw VaultError.notDownloaded(path) }
                throw VaultError.notFound(path)
            case ELOOP: throw VaultError.symbolicLink(path)
            default: throw VaultError.io(path: path, message: String(cString: strerror(errno)))
            }
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
            throw VaultError.invalidPath(path)
        }
        // Reading a dataless file would wait for the provider, and every reader of the vault would download it.
        #if canImport(Darwin)
        let flags = UInt32(info.st_flags)
        #else
        let flags: UInt32 = 0
        #endif
        if cloud.isDataless(path: rootURL.appendingPathComponent(path).path, flags: flags) {
            throw VaultError.notDownloaded(path)
        }
        if let maxBytes, info.st_size > off_t(maxBytes) { throw VaultError.fileTooLarge(path) }
        do {
            guard let maxBytes else { return try handle.readToEnd() ?? Data() }
            // One byte more than allowed, so a file that grew after the check is still caught.
            let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
            if data.count > maxBytes { throw VaultError.fileTooLarge(path) }
            return data
        } catch let error as VaultError {
            throw error
        } catch {
            throw VaultError.io(path, error)
        }
    }
}
