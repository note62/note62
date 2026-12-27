import Foundation

extension Vault {
    /// Moves the file at `source`, which lies outside of the vault, to `path` and never replaces anything: a reader
    /// sees either nothing or the whole file. Missing folders are created, a link on the way is refused. When the
    /// source is on another volume it is first copied, piece by piece, to a temporary file next to the target.
    /// On a failure the source stays where it was.
    ///
    /// The caller has to have written the source completely (`fsync` included).
    /// - Parameter temporaryPrefix: the start of the name of that temporary copy, for a host that cleans them up.
    /// - Throws: ``VaultError/alreadyExists(_:)`` when `path` exists, ``VaultError/invalidPath(_:)``,
    ///   ``VaultError/symbolicLink(_:)``.
    public func createFile(movingFrom source: URL, at path: String, temporaryPrefix: String? = nil) throws {
        try createFile(movingFrom: source, at: path, byCopy: false, temporaryPrefix: temporaryPrefix)
    }

    /// `byCopy` takes the way of a source on another volume (the tests have only one).
    func createFile(movingFrom source: URL, at path: String, byCopy: Bool, temporaryPrefix: String? = nil) throws {
        _ = try url(for: path)
        let parts = try VaultPath.validatedComponents(path)
        if CloudPlaceholder.standsIn(for: rootURL.appendingPathComponent(path).path) {
            throw VaultError.alreadyExists(path)
        }
        let input = systemOpen(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard input >= 0 else { throw VaultError.io(path, AtomicFile.posixError()) }
        defer { close(input) }
        let origin = systemOpen(source.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard origin >= 0 else { throw VaultError.io(path, AtomicFile.posixError()) }
        defer { close(origin) }
        let directory = try openDirectory(Array(parts.dropLast()), create: true, path: path)
        defer { close(directory) }
        let target = AtomicMove.Location(directory: directory, name: parts[parts.count - 1])
        let from = AtomicMove.Location(directory: origin, name: source.lastPathComponent)
        do {
            if !byCopy {
                do {
                    try AtomicMove.renameWithoutReplacing(
                        from: from, to: target, isDirectory: false, lockPath: moveLockPath)
                    _ = fsync(directory)
                    return
                } catch let failure as POSIXFailure where failure.code == EXDEV {
                    // Another volume: copy below.
                }
            }
            try publishCopy(of: input, to: target, prefix: temporaryPrefix ?? TemporaryFile.prefix)
            _ = fsync(directory)
            unlinkat(origin, from.name, 0)
        } catch let failure as POSIXFailure {
            if failure.code == EEXIST { throw VaultError.alreadyExists(path) }
            throw VaultError.io(path: path, message: failure.message)
        }
    }

    private func publishCopy(of input: Int32, to target: AtomicMove.Location, prefix: String) throws {
        let temporary = AtomicMove.Location(directory: target.directory, name: prefix + UUID().uuidString)
        let output = openat(
            temporary.directory, temporary.name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o666)
        guard output >= 0 else { throw POSIXFailure(code: errno) }
        defer { close(output) }
        do {
            try copyBytes(from: input, to: output)
            guard fsync(output) == 0 else { throw POSIXFailure(code: errno) }
            try AtomicMove.renameWithoutReplacing(
                from: temporary, to: target, isDirectory: false, lockPath: moveLockPath)
        } catch {
            unlinkat(temporary.directory, temporary.name, 0)
            throw error
        }
    }

    private func copyBytes(from input: Int32, to output: Int32) throws {
        var buffer = [UInt8](repeating: 0, count: 256 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(input, $0.baseAddress, $0.count) }
            if count == 0 { return }
            if count < 0 {
                if errno == EINTR { continue }
                throw POSIXFailure(code: errno)
            }
            var offset = 0
            while offset < count {
                let written = buffer.withUnsafeBytes { write(output, $0.baseAddress! + offset, count - offset) }
                if written < 0 {
                    if errno == EINTR { continue }
                    throw POSIXFailure(code: errno)
                }
                offset += written
            }
        }
    }
}

/// `open(2)`: inside `Vault` the name means `Vault.open(at:)`.
private func systemOpen(_ path: String, _ flags: Int32) -> Int32 { open(path, flags) }
