import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

extension AtomicFile {
    /// Where a conditional replacement happens: the note `name` in the open folder `directory`.
    struct ReplaceTarget {
        let directory: Int32
        let name: String
        /// The path shown in errors.
        let path: String
        /// The absolute path the test hooks are matched against.
        let hookKey: String
    }

    /// Reads the regular file `name` of `directory` (never through a link).
    fileprivate static func readRegular(inDirectory directory: Int32, name: String, path: String) throws -> Data {
        let descriptor = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            switch errno {
            case ENOENT: throw VaultError.notFound(path)
            case ELOOP: throw VaultError.symbolicLink(path)
            default: throw VaultError.io(path: path, message: String(cString: strerror(errno)))
            }
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
            throw VaultError.invalidPath(path)
        }
        do {
            return try handle.readToEnd() ?? Data()
        } catch {
            throw VaultError.io(path, error)
        }
    }

    /// Replaces the existing file `name` only while its content is still what `matches` accepts; otherwise
    /// nothing is replaced and ``VaultError/conflict(_:)`` is thrown.
    ///
    /// The kernel has no "replace only if unchanged" rename, so the check and the publication cannot be one
    /// step by themselves. The window between them is closed like this:
    ///
    /// 1. The file is read and checked, the new content is written to a temporary file.
    /// 2. The temporary file is **exchanged** with `name` in one atomic step (`renameatx_np(RENAME_SWAP)` on
    ///    macOS and iOS, `renameat2(RENAME_EXCHANGE)` on Linux). The temporary name now holds exactly the file
    ///    that was replaced.
    /// 3. That file is read and checked again. If it is not what was expected (a writer got in between 1 and
    ///    2), the exchange is repeated, which puts the other writer's file back, and a conflict is thrown.
    ///    Otherwise the old file is removed.
    ///
    /// What remains: during the few microseconds between 2 and 3 a reader sees the new content, and a writer
    /// that replaced the file in that moment is put back by the second exchange (its file is restored whole,
    /// it never gets lost). A writer that holds the old file open and writes into it in place after step 3
    /// read it is not noticed (as with every rename).
    ///
    /// Where the exchange is not supported (file systems without it, a Linux kernel before 3.15), the content is
    /// checked once more right before an ordinary `renameat`. The window is then only the distance between that
    /// last check and the `renameat` (microseconds), but it is not closed (docs/01).
    static func replaceIfUnchanged(
        _ data: Data, in target: ReplaceTarget, matches: (Data) -> Bool
    ) throws {
        try replaceIfUnchanged(in: target, matches: matches, replacement: { _ in data }, exactSource: false)
    }

    /// Like ``replaceIfUnchanged(_:in:matches:)``, with the new content made from the bytes of the file that passed
    /// the first check (what has to stay of it, like a BOM or the line endings, is taken from the very file that is
    /// replaced). The publication is checked against those very bytes (a writer that changed only the BOM or the line
    /// endings in between is a conflict: the replacement would silently take its form back), while the first check
    /// is the one of `matches`.
    static func replaceIfUnchanged(
        in target: ReplaceTarget, matches: (Data) -> Bool, replacement: (Data) -> Data
    ) throws {
        try replaceIfUnchanged(in: target, matches: matches, replacement: replacement, exactSource: true)
    }

    private static func replaceIfUnchanged(
        in target: ReplaceTarget, matches: (Data) -> Bool, replacement: (Data) -> Data, exactSource: Bool
    ) throws {
        let (directory, name, path) = (target.directory, target.name, target.path)
        let first = try readRegular(inDirectory: directory, name: name, path: path)
        guard matches(first) else { throw VaultError.conflict(path) }
        let data = replacement(first)
        // Nothing to change: the file already is what it should become. It is not rewritten, so its modification
        // time and inode stay and a checkout of a Git repository does not see a touched file (docs/02).
        if data == first { return }
        let temporaryName = try stageReplacement(data, inDirectory: directory, name: name, path: path)
        do {
            try publishIfUnchanged(
                temporaryName, replacement: data, in: target, matches: exactSource ? { $0 == first } : matches)
        } catch let kept as KeptTemporary {
            throw kept.error  // the temporary file holds somebody's data and stays
        } catch {
            unlinkat(directory, temporaryName, 0)
            throw error
        }
        _ = fsync(directory)
    }

    /// The temporary file holds a file that could not be put back; it must not be removed.
    private struct KeptTemporary: Error {
        let error: VaultError
    }

    private static func publishIfUnchanged(
        _ temporaryName: String, replacement: Data, in target: ReplaceTarget, matches: (Data) -> Bool
    ) throws {
        let (directory, name, path, hookKey) = (target.directory, target.name, target.path, target.hookKey)
        replaceHook.afterCheck(path: hookKey)
        let temporary = AtomicMove.Location(directory: directory, name: temporaryName)
        let current = AtomicMove.Location(directory: directory, name: name)
        if !replaceHook.exchangeUnsupported(path: hookKey) {
            switch AtomicMove.exchange(temporary, current) {
            case .done:
                replaceHook.afterExchange(path: hookKey)
                let previous = try? readRegular(inDirectory: directory, name: temporaryName, path: path)
                if let previous, matches(previous) {
                    unlinkat(directory, temporaryName, 0)  // the replaced file
                    return
                }
                // Somebody else changed the note meanwhile: put its file back.
                guard case .done = AtomicMove.exchange(temporary, current) else {
                    throw KeptTemporary(
                        error: VaultError.io(
                            path: path,
                            message: "the note was changed concurrently and could not be restored; its previous "
                                + "version is kept as \(temporaryName)"))
                }
                // What is now under the temporary name must be our own file. When another writer replaced the
                // note between the two exchanges, it is that writer's file, which must not be removed.
                let ours = try? readRegular(inDirectory: directory, name: temporaryName, path: path)
                guard ours == replacement else {
                    throw KeptTemporary(
                        error: VaultError.io(
                            path: path,
                            message: "the note was changed concurrently twice; the latest version is kept as "
                                + temporaryName))
                }
                throw VaultError.conflict(path)
            case .failed(let code):
                if code == ENOENT { throw VaultError.conflict(path) }  // the note was removed meanwhile
                throw VaultError.io(path: path, message: String(cString: strerror(code)))
            case .unsupported:
                break
            }
        }
        // Without an exchange: the last check, then the ordinary rename.
        guard matches(try readRegular(inDirectory: directory, name: name, path: path)) else {
            throw VaultError.conflict(path)
        }
        guard renameat(directory, temporaryName, directory, name) == 0 else {
            throw VaultError.io(path: path, message: String(cString: strerror(errno)))
        }
    }

    /// Test hooks of ``replaceIfUnchanged(_:in:matches:)``, per path prefix: code that runs
    /// between the first check and the publication (a concurrent writer), and a switch that pretends the
    /// exchange is not supported.
    final class ReplaceHook: @unchecked Sendable {
        struct Entry {
            let afterCheck: (@Sendable () -> Void)?
            let withoutExchange: Bool
            let afterExchange: (@Sendable () -> Void)?
        }

        private let lock = NSLock()
        private var entries: [String: Entry] = [:]

        func set(
            prefix: String, afterCheck: (@Sendable () -> Void)?, withoutExchange: Bool = false,
            afterExchange: (@Sendable () -> Void)? = nil
        ) {
            lock.lock()
            entries[prefix] = Entry(
                afterCheck: afterCheck, withoutExchange: withoutExchange, afterExchange: afterExchange)
            lock.unlock()
        }

        func clear(prefix: String) {
            lock.lock()
            entries[prefix] = nil
            lock.unlock()
        }

        private func entry(for path: String) -> Entry? {
            lock.lock()
            defer { lock.unlock() }
            return entries.first { path.hasPrefix($0.key) }?.value
        }

        func afterCheck(path: String) { entry(for: path)?.afterCheck?() }

        func afterExchange(path: String) { entry(for: path)?.afterExchange?() }

        func exchangeUnsupported(path: String) -> Bool { entry(for: path)?.withoutExchange ?? false }
    }

    static let replaceHook = ReplaceHook()
}
