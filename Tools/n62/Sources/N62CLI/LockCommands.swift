import ArgumentParser
import Foundation
import IndexKit
import LockKit
import VaultKit

// `n62 lock` and `n62 unlock` work on one file and the key files of the vault it lives in
// (`.note62/locked.json`, `.note62/lock-keys/`, docs/16). The password is never a command line argument
// (it would show up in the process list and the shell history): it comes from the environment variable
// `N62_PASSWORD` (for scripts and tests) or is read from the terminal without echo, or one line from a pipe.

enum PasswordSource {
    static let variable = "N62_PASSWORD"

    /// The password for unlocking.
    static func read(_ environment: CLIEnvironment, prompt: String = "Password: ") throws -> String {
        if let value = environment.variables[variable], !value.isEmpty { return value }
        guard let line = try environment.readSecret(prompt), !line.isEmpty else {
            throw CLIError.failure(
                "no password: set \(variable) or pipe it to standard input (it is never taken from the arguments)")
        }
        return line
    }

    /// A new password. On a terminal it is asked twice.
    static func readNew(_ environment: CLIEnvironment) throws -> String {
        let password = try read(environment, prompt: "New password for the locked notes of this vault: ")
        if environment.isInteractive, environment.variables[variable].map(\.isEmpty) ?? true {
            guard try environment.readSecret("Repeat the password: ") == password else {
                throw CLIError.failure("the passwords do not match")
            }
        }
        return password
    }
}

/// The vault that holds the keys: `--vault`, otherwise the nearest parent folder with a `.note62` folder.
private func vaultRoot(for file: URL, explicit: String?) throws -> URL {
    if let explicit {
        let root = URL(fileURLWithPath: explicit, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CLIError.failure("not found: \(explicit)")
        }
        return root
    }
    var folder = file.standardizedFileURL.deletingLastPathComponent()
    while true {
        var isDirectory: ObjCBool = false
        let metadata = folder.appendingPathComponent(Vault.metadataFolderName).path
        if FileManager.default.fileExists(atPath: metadata, isDirectory: &isDirectory), isDirectory.boolValue {
            return folder
        }
        let parent = folder.deletingLastPathComponent()
        if parent.path == folder.path { break }
        folder = parent
    }
    throw CLIError.failure("\(file.lastPathComponent) is not in a vault (no .note62 folder above it); use --vault")
}

private func requireFile(_ path: String) throws -> URL {
    let url = URL(fileURLWithPath: path)
    // lstat, not stat: a symbolic link would be read through, and removing the "source" would remove only the
    // link, leaving the real note in plain text.
    var info = stat()
    guard lstat(url.path, &info) == 0 else {
        throw CLIError.failure("not found: \(path)")
    }
    guard (info.st_mode & S_IFMT) != S_IFLNK else {
        throw CLIError.failure("\(path) is a symbolic link; give the file itself")
    }
    let isDirectory = ObjCBool((info.st_mode & S_IFMT) == S_IFDIR)
    guard !isDirectory.boolValue else { throw CLIError.failure("\(path) is a folder; give one file") }
    return url
}

struct LockOptions: ParsableArguments {
    @Argument(help: "The file.")
    var file: String

    @Option(name: .long, help: "The vault with the keys (default: the vault the file is in).")
    var vault: String?

    @Flag(name: .long, help: "Keep the input file (by default it is removed after the output was written).")
    var keep = false

    @Flag(name: .long, help: "Print one JSON document instead of text.")
    var json = false
}

struct LockCommand: ParsableCommand, CLIExecutable {
    static let configuration = CommandConfiguration(
        commandName: "lock",
        abstract: "Encrypt a note: Note.md becomes Note.md.n62lock.",
        discussion: """
            Locking needs only the public key of the vault, so no password is asked when the vault already has \
            keys. The first time, `lock` creates the key pair and asks for a new password (from \
            \(PasswordSource.variable), a terminal without echo, or one line of standard input). Without the \
            password and without a recovery key, locked notes are lost. The plain file is removed without \
            overwriting its blocks, and copies in the history, in synchronization or in backups stay: see docs/16.
            """)

    @OptionGroup var options: LockOptions

    @Option(
        name: .customLong("index-dir"),
        help: "Folder of the index database whose record of the note is removed (default: as for `n62 index`).")
    var indexDirectory: String?

    func execute(_ environment: CLIEnvironment) async throws {
        let source = try requireFile(options.file)
        guard source.pathExtension != LockedFile.pathExtension else {
            throw CLIError.failure("\(options.file) is already locked")
        }
        let destination = LockedFileIO.lockedURL(for: source)
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw CLIError.failure("already exists: \(destination.path)")
        }
        let plain: Data
        do { plain = try Data(contentsOf: source) } catch { throw CLIError.failure("cannot read \(options.file)") }
        let root = try vaultRoot(for: source, explicit: options.vault)
        let storage = LockKeyStorage(vaultRoot: root)

        let (publicKey, created) = try resolvePublicKey(storage: storage, environment: environment)
        // The first step: the suite of the keys must work on this build (no password prompt or index work before).
        guard publicKey.suite.isSupportedHere else { throw LockError.hybridUnsupported }
        // Decided before anything is written: whether the note is in the index of this vault and under which path.
        let cleanup = try indexCleanup(root: root, source: source)

        let encrypted = try LockedFile.encrypt(plain, to: publicKey)
        try ExclusiveFile.publish(encrypted, to: destination)
        // Verify what is on disk before the plain file goes away.
        guard let written = try? Data(contentsOf: destination), written == encrypted else {
            throw CLIError.failure("the locked file could not be verified; the original was kept")
        }
        if !options.keep {
            try requireUnchanged(source, since: plain, output: destination)
            try removePlain(source)
            try await dropFromIndex(cleanup)
        }

        if options.json {
            environment.print(
                try JSONOutput.render(
                    LockResultJSON(
                        command: "lock", source: options.file, output: options.file + ".\(LockedFile.pathExtension)",
                        kid: publicKey.kid, fingerprint: publicKey.fingerprint, keysCreated: created,
                        keptSource: options.keep)))
            return
        }
        if created {
            environment.print("Created the key pair \(publicKey.kid) in \(root.lastPathComponent)/.note62")
            if publicKey.suite == .classical {
                environment.print(
                    "Note: classical X25519 key wrapping (this build has no hybrid post-quantum support, see docs/16)")
            }
        }
        environment.print("Locked \(options.file) -> \(destination.lastPathComponent)")
        environment.print("Key pair \(publicKey.kid), fingerprint \(publicKey.fingerprint)")
    }

    /// The primary public key of the vault. The first time (no keys yet) a pair is created under an exclusive
    /// lock, and the keys are read again after the lock was taken: two first `lock`s at once (or while one waits
    /// for the password) must end with one pair, or notes locked with the losing pair could not be unlocked.
    private func resolvePublicKey(
        storage: LockKeyStorage, environment: CLIEnvironment
    ) throws -> (LockPublicKey, Bool) {
        // The early check (before asking for a password) runs under the lock too: a key file saved by a concurrent
        // first `lock` before it published `locked.json` is a legitimate state, not an orphan.
        let early = try KeySetupLock.withLock(vaultRoot: storage.vaultRoot) { () throws -> LockPublicKey? in
            if let existing = try existingPublicKey(storage) { return existing }
            try requireNoOrphanKeys(storage)
            return nil
        }
        if let early { return (early, false) }
        let password = try PasswordSource.readNew(environment)  // may wait for the user: outside of the lock
        return try KeySetupLock.withLock(vaultRoot: storage.vaultRoot) {
            if let existing = try existingPublicKey(storage) { return (existing, false) }
            try requireNoOrphanKeys(storage)
            // Hybrid post-quantum wrapping wherever this build has it. A build without it (Apple systems before macOS / iOS 26)
            // creates a classical pair, which `lock` announces, instead of refusing to lock at all.
            let pair = try LockKeyFile.create(
                password: password, suite: .preferredForNewPairs)
            // The key file first: with a crash in between the vault has a pair that nothing refers to, not the reverse.
            try storage.save(pair.file)
            try storage.save(try LockedIndex(primaryKid: pair.file.kid))
            return (try pair.file.lockPublicKey, true)
        }
    }

    private func requireNoOrphanKeys(_ storage: LockKeyStorage) throws {
        guard try storage.loadKeyFiles().isEmpty else {
            throw CLIError.failure("the vault has key files but no .note62/locked.json; refusing to create a new pair")
        }
    }

    private func existingPublicKey(_ storage: LockKeyStorage) throws -> LockPublicKey? {
        guard let index = try storage.loadIndex() else { return nil }
        guard let file = try storage.loadKeyFiles().first(where: { $0.kid == index.primaryKid }) else {
            throw CLIError.failure("the key file of the pair \(index.primaryKid) is missing in .note62/lock-keys")
        }
        guard !file.isRetired else { throw CLIError.failure("the primary key pair \(file.kid) is retired") }
        return try file.lockPublicKey
    }

    /// Where the index of the vault holds the note that is locked.
    private struct IndexCleanup {
        var vault: Vault
        var directory: URL
        var relative: String
    }

    /// The index holds the text of the note (full text, headings, links, tasks); without this it would stay
    /// searchable without the password. Nothing to do (nil) without an index, and for a file outside the vault
    /// (`--vault` points at another folder): the index of the vault cannot hold it. A path that cannot be
    /// resolved for a file that is inside is an error, and it is reported before the file is encrypted.
    private func indexCleanup(root: URL, source: URL) throws -> IndexCleanup? {
        let vault: Vault
        do { vault = try Vault.open(at: root) } catch {
            throw CLIError.failure("cannot open the vault \(root.path): \(N62Runner.describe(error))")
        }
        let directory =
            try indexDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? VaultIndex.defaultDirectory(for: vault.id)
        guard FileManager.default.fileExists(atPath: directory.appendingPathComponent("index.sqlite").path),
            let relative = vault.relativePath(of: source)
        else { return nil }
        return IndexCleanup(vault: vault, directory: directory, relative: relative)
    }

    private func dropFromIndex(_ cleanup: IndexCleanup?) async throws {
        guard let cleanup else { return }
        do {
            let index = try VaultIndex.open(vault: cleanup.vault, directory: cleanup.directory)
            let indexer = VaultIndexer(vault: cleanup.vault, index: index)
            _ = try await indexer.apply([
                .changed(cleanup.relative), .changed(cleanup.relative + ".\(LockedFile.pathExtension)"),
            ])
        } catch {
            throw CLIError.failure(
                "locked, but the index could not be updated (run `n62 index <vault>`): \(N62Runner.describe(error))")
        }
    }

    private func removePlain(_ source: URL) throws {
        do { try FileManager.default.removeItem(at: source) } catch {
            throw CLIError.failure("locked, but the plain file could not be removed: \(source.path)")
        }
    }
}

struct UnlockCommand: ParsableCommand, CLIExecutable {
    static let configuration = CommandConfiguration(
        commandName: "unlock",
        abstract: "Decrypt a locked note: Note.md.n62lock becomes Note.md.",
        discussion: """
            The password comes from \(PasswordSource.variable), from a terminal without echo, or from one line \
            of standard input; never from an argument.
            """)

    @OptionGroup var options: LockOptions

    func execute(_ environment: CLIEnvironment) async throws {
        let locked = try requireFile(options.file)
        let destination = try LockedFileIO.originalURL(for: locked)
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw CLIError.failure("already exists: \(destination.path)")
        }
        // The structure first, so that a damaged file is reported before the password is asked for.
        let data: Data
        do { data = try Data(contentsOf: locked) } catch { throw CLIError.failure("cannot read \(options.file)") }
        let kid = try LockedFile.keyID(of: data)
        // Before the password is asked for.
        guard try LockedFile.suite(of: data).isSupportedHere else { throw LockError.hybridUnsupported }

        let root = try vaultRoot(for: locked, explicit: options.vault)
        let storage = LockKeyStorage(vaultRoot: root)
        guard let index = try storage.loadIndex() else {
            throw CLIError.failure("the vault has no lock keys (.note62/locked.json is missing)")
        }
        let keyFiles = try storage.loadKeyFiles()
        guard let primary = keyFiles.first(where: { $0.kid == index.primaryKid }) else {
            throw CLIError.failure("the key file of the pair \(index.primaryKid) is missing in .note62/lock-keys")
        }

        let password = try PasswordSource.read(environment)
        let session = LockSession(primary: try primary.unlock(password: password), keyFiles: keyFiles)
        let plain = try session.decrypt(data)
        try ExclusiveFile.publish(plain, to: destination)
        // Verify what is on disk before the locked file goes away.
        guard let written = try? Data(contentsOf: destination), written == plain else {
            throw CLIError.failure("the unlocked file could not be verified; the locked file was kept")
        }
        if !options.keep {
            try requireUnchanged(locked, since: data, output: destination)
            do { try FileManager.default.removeItem(at: locked) } catch {
                throw CLIError.failure("unlocked, but the locked file could not be removed: \(locked.path)")
            }
        }

        if options.json {
            environment.print(
                try JSONOutput.render(
                    LockResultJSON(
                        command: "unlock", source: options.file,
                        output: String(options.file.dropLast(LockedFile.pathExtension.count + 1)),
                        kid: kid, keptSource: options.keep)))
            return
        }
        environment.print("Unlocked \(options.file) -> \(destination.lastPathComponent)")
    }
}

/// Before a source file is deleted: it must still be what was read (a synchronization may have changed it while
/// the password was being typed). If not, the source stays, the output stays, and the command fails.
private func requireUnchanged(_ source: URL, since original: Data, output: URL) throws {
    guard let current = try? Data(contentsOf: source), current == original else {
        throw CLIError.failure(
            "\(source.lastPathComponent) changed while it was being processed; it was not removed. "
                + "\(output.lastPathComponent) holds the earlier content; compare both and delete what you do not need")
    }
}
