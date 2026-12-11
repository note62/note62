import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// An errno value as a Swift error (internal; mapped to ``VaultError`` by the callers).
struct POSIXFailure: Error, Equatable {
    let code: Int32

    var message: String { String(cString: strerror(code)) }
}

/// Renames that never replace an existing destination, relative to the vault root descriptor.
///
/// Order of attempts, each only when the previous one is not supported by the file system:
/// 1. the kernel's atomic "no replace" rename (`renameatx_np(RENAME_EXCL)` on macOS and iOS,
///    `renameat2(RENAME_NOREPLACE)` on Linux),
/// 2. for files: `linkat` + `unlinkat` (`link` fails with `EEXIST` instead of replacing),
/// 3. a lock file in `.note62/` (`O_CREAT | O_EXCL`), under which the destination is checked and `renameat`
///    is called. The lock only serializes VaultKit users, which is all that can be done on file systems
///    (FAT, exFAT, some network volumes) without an atomic primitive.
///
/// A lost race is `EEXIST` and leaves the source where it was.
enum AtomicMove {
    /// Which primitives may be used; tests force the fallbacks.
    enum Mode: Sendable {
        case native
        /// Pretend the kernel has no no-replace rename.
        case withoutRenameFlags
        /// Pretend neither the rename flag nor hard links exist (forces the lock file).
        case withoutRenameFlagsAndLinks
    }

    final class ModeBox: @unchecked Sendable {
        private let lock = NSLock()
        private var mode = Mode.native

        func set(_ newMode: Mode) {
            lock.lock()
            mode = newMode
            lock.unlock()
        }

        var current: Mode {
            lock.lock()
            defer { lock.unlock() }
            return mode
        }
    }

    static let modeBox = ModeBox()

    private enum NativeResult {
        case done
        case unsupported
        case failed(Int32)
    }

    /// A name inside an open folder.
    struct Location {
        let directory: Int32
        let name: String
    }

    /// Moves `from` to `to` unless `to` exists. Both are given as a name inside an already opened folder
    /// (see ``Vault/openDirectory(_:create:path:)``), so no path is resolved again at the moment of the rename.
    static func renameWithoutReplacing(from: Location, to: Location, isDirectory: Bool, lockPath: String) throws {
        let mode = modeBox.current
        if mode == .native {
            switch nativeNoReplace(from: from, to: to) {
            case .done: return
            case .failed(let code): throw POSIXFailure(code: code)
            case .unsupported: break
            }
        }
        if !isDirectory && mode != .withoutRenameFlagsAndLinks {
            if linkat(from.directory, from.name, to.directory, to.name, 0) == 0 {
                guard unlinkat(from.directory, from.name, 0) == 0 else {
                    let code = errno
                    unlinkat(to.directory, to.name, 0)  // undo, the source stays the only name
                    throw POSIXFailure(code: code)
                }
                return
            }
            let code = errno
            if code == EEXIST || code == ENOENT || code == EACCES || code == EROFS { throw POSIXFailure(code: code) }
            // Any other code (EPERM, ENOTSUP, EMLINK...): no hard links here, fall through to the lock.
        }
        try AtomicFile.withLock(at: lockPath) {
            var info = stat()
            if fstatat(to.directory, to.name, &info, AT_SYMLINK_NOFOLLOW) == 0 { throw POSIXFailure(code: EEXIST) }
            guard renameat(from.directory, from.name, to.directory, to.name) == 0 else {
                throw POSIXFailure(code: errno)
            }
        }
    }

    /// Plain `renameat` for a change of letter case of the very same item (it cannot replace anything else).
    static func renameSameItem(from: Location, to: Location) throws {
        guard renameat(from.directory, from.name, to.directory, to.name) == 0 else {
            throw POSIXFailure(code: errno)
        }
    }

    enum ExchangeResult {
        case done
        case unsupported
        case failed(Int32)
    }

    /// Atomically swaps two existing names (`renameatx_np(RENAME_SWAP)` on macOS and iOS,
    /// `renameat2(RENAME_EXCHANGE)` on Linux). `.unsupported` when the kernel or file system lacks it.
    static func exchange(_ first: Location, _ second: Location) -> ExchangeResult {
        #if canImport(Darwin)
        // RENAME_SWAP (0x2) of <sys/stdio.h>
        if renameatx_np(first.directory, first.name, second.directory, second.name, 0x2) == 0 { return .done }
        #elseif os(Linux)
        guard let renameat2 = LinuxRenameAt2.shared else { return .unsupported }
        // RENAME_EXCHANGE (2) of <linux/fs.h>
        if renameat2.call(first.directory, first.name, second.directory, second.name, 2) == 0 { return .done }
        #else
        return .unsupported
        #endif
        let code = errno
        if code == EINVAL || code == ENOSYS || code == ENOTSUP || code == EOPNOTSUPP { return .unsupported }
        return .failed(code)
    }

    private static func nativeNoReplace(from: Location, to: Location) -> NativeResult {
        #if canImport(Darwin)
        // RENAME_EXCL (0x4) of <sys/stdio.h>
        if renameatx_np(from.directory, from.name, to.directory, to.name, 0x4) == 0 { return .done }
        #else
        guard let renameat2 = LinuxRenameAt2.shared else { return .unsupported }
        // RENAME_NOREPLACE (1) of <linux/fs.h>
        if renameat2.call(from.directory, from.name, to.directory, to.name, 1) == 0 { return .done }
        #endif
        let code = errno
        // EINVAL / ENOSYS / ENOTSUP: the kernel or file system does not know the flag.
        if code == EINVAL || code == ENOSYS || code == ENOTSUP || code == EOPNOTSUPP { return .unsupported }
        return .failed(code)
    }
}

#if !canImport(Darwin)
/// `renameat2` of glibc (2.28+). Swift's Glibc module may not export it, so it is looked up at run time.
struct LinuxRenameAt2: Sendable {
    typealias Function =
        @convention(c) (Int32, UnsafePointer<CChar>, Int32, UnsafePointer<CChar>, UInt32) -> Int32

    private let function: Function

    func call(_ oldDirectory: Int32, _ old: String, _ newDirectory: Int32, _ new: String, _ flags: UInt32) -> Int32 {
        function(oldDirectory, old, newDirectory, new, flags)
    }

    static let shared: LinuxRenameAt2? = {
        guard let symbol = dlsym(nil, "renameat2") else { return nil }
        return LinuxRenameAt2(function: unsafeBitCast(symbol, to: Function.self))
    }()
}
#endif
