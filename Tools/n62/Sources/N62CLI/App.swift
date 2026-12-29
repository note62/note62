import ArgumentParser
import Foundation
import IndexKit
import LockKit
import VaultKit

/// Exit codes of `n62`.
public enum ExitStatus {
    public static let success: Int32 = 0
    /// The command ran but failed (missing vault, wrong password, damaged file, ...).
    public static let failure: Int32 = 1
    /// Wrong use of the command line.
    public static let usage: Int32 = 2
}

/// A failure that ends the command with a message on standard error.
struct CLIError: Error {
    var message: String
    var status: Int32

    static func failure(_ message: String) -> CLIError { CLIError(message: message, status: ExitStatus.failure) }
    static func usage(_ message: String) -> CLIError { CLIError(message: message, status: ExitStatus.usage) }
}

/// Implemented by every subcommand: the work, separated from `ParsableCommand.run()` so that tests can run
/// commands in process with their own ``CLIEnvironment``.
protocol CLIExecutable {
    func execute(_ environment: CLIEnvironment) async throws
}

public struct N62: ParsableCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "n62",
        abstract: "Command line tool for Note62 vaults: index, search, tasks, links, lock and unlock.",
        discussion: """
            Exit codes: 0 success, 1 the command failed, 2 wrong use of the command line.
            Errors go to standard error. With --json the result on standard output is one JSON document.
            """,
        version: "0.1.0",
        subcommands: [
            IndexCommand.self, SearchCommand.self, TasksCommand.self, LinksCommand.self, LockCommand.self,
            UnlockCommand.self,
        ]
    )
}

/// Runs `n62` with the given arguments (without the program name) and returns the exit code.
public enum N62Runner {
    public static func run(_ arguments: [String], environment: CLIEnvironment = .live) async -> Int32 {
        let parsed: ParsableCommand
        do {
            parsed = try N62.parseAsRoot(arguments)
        } catch {
            return finish(parsingError: error, environment)
        }
        guard let command = parsed as? any CLIExecutable else {
            // The root command or `help`: no work of its own. `run()` throws the request for help.
            if arguments.isEmpty {
                environment.warn(N62.helpMessage())
                return ExitStatus.usage
            }
            do {
                var root = parsed
                try root.run()
                return ExitStatus.success
            } catch {
                return finish(parsingError: error, environment)
            }
        }
        do {
            try await command.execute(environment)
            return ExitStatus.success
        } catch let error as CLIError {
            environment.warn("n62: error: \(error.message)")
            return error.status
        } catch {
            environment.warn("n62: error: \(describe(error))")
            return ExitStatus.failure
        }
    }

    /// Help and version go to standard output with status 0, everything else is wrong use of the command line.
    private static func finish(parsingError error: Error, _ environment: CLIEnvironment) -> Int32 {
        if N62.exitCode(for: error) == .success {
            environment.print(N62.message(for: error))
            return ExitStatus.success
        }
        environment.warn(N62.fullMessage(for: error))
        return ExitStatus.usage
    }

    /// Human readable text of the errors of the libraries.
    static func describe(_ error: Error) -> String {
        switch error {
        case let error as VaultError: return describe(error)
        case let error as IndexError: return describe(error)
        case let error as LockError: return describe(error)
        default: return (error as NSError).localizedDescription
        }
    }

    // swiftlint:disable:next cyclomatic_complexity
    private static func describe(_ error: VaultError) -> String {
        switch error {
        case .notFound(let path): "not found: \(path)"
        case .invalidPath(let path): "not a vault folder: \(path)"
        case .alreadyExists(let path): "already exists: \(path)"
        case .symbolicLink(let path): "symbolic links are not followed: \(path)"
        case .notUTF8(let path): "not valid UTF-8: \(path)"
        case .invalidManifest(let message): "damaged .note62/vault.json: \(message)"
        case .unsupportedFormatVersion(let version): "the vault has a newer format (version \(version))"
        case .conflict(let path): "the note changed in the meantime: \(path)"
        case .vaultRootChanged(let path): "the vault folder changed while it was in use: \(path)"
        case .trashUnavailable(let path): "the trash is unavailable: \(path)"
        case .noFreeName(let path): "no free name for \(path)"
        case .notDownloaded(let path): "not downloaded from the cloud yet: \(path)"
        case .noteBeingLocked(let path): "the note is being locked: \(path)"
        case .journalMarksUnavailable(let path): "the settings of a journal cannot be read or saved: \(path)"
        case .unreadableSettings, .damagedSettings: error.settingsRefusal ?? "\(error)"
        case .fileTooLarge(let path): "the file is too large: \(path)"
        case .io(let path, let message): "\(path): \(message)"
        }
    }

    private static func describe(_ error: IndexError) -> String {
        switch error {
        case .unavailable(let message): "the index is not available (\(message)); run `n62 index` first"
        case .corrupted(let message): "the index is damaged: \(message)"
        case .missingCapability(let message): "this SQLite cannot be used: \(message)"
        case .database(let message): "index database error: \(message)"
        }
    }

    private static func describe(_ error: LockError) -> String {
        switch error {
        case .wrongPassword: "wrong password"
        case .emptyPassword: "the password must not be empty"
        case .notALockedFile: "not a locked note (missing N62LOCK header)"
        case .unsupportedVersion(let version): "unsupported locked file version: \(version)"
        case .malformedFile(let message): "damaged locked file: \(message)"
        case .truncated: "damaged locked file: it is truncated"
        case .authenticationFailed: "the locked file is damaged or was modified (authentication failed)"
        case .keyMismatch(let expected, _): "the file is locked with another key pair (\(expected))"
        case .keyUnavailable(let kid): "no key for the pair \(kid) in this vault"
        case .hybridUnsupported:
            "this build cannot use the hybrid post-quantum suite (X-Wing) of this vault; use macOS or iOS 26 or newer. Nothing was changed"
        case .downgradeRefused: "refused: it would move a hybrid post-quantum key to a classical key pair"
        case .notALockedFileName: "the file name must end with .n62lock"
        case .io(let message): "I/O error: \(message)"
        default: "\(error)"
        }
    }
}

// MARK: Shared options

/// The vault argument and the options every command that reads a vault has.
struct VaultOptions: ParsableArguments {
    @Argument(help: "The vault folder.")
    var vault: String

    @Option(
        name: .customLong("index-dir"),
        help: "Folder of the index database (default: Application Support/Note62/<vaultID>/index).")
    var indexDirectory: String?

    @Flag(name: .long, help: "Print one JSON document instead of text.")
    var json = false

    func openVault() throws -> Vault {
        try Vault.open(at: URL(fileURLWithPath: vault, isDirectory: true))
    }

    var indexDirectoryURL: URL? {
        indexDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }
}

/// `--no-sync` for the commands that bring the index up to date before they read it.
struct SyncOptions: ParsableArguments {
    @Flag(
        name: .customLong("no-sync"),
        help: "Do not scan the vault first: read the index as it is (it must exist).")
    var noSync = false
}

/// Opens the vault and its index and, unless `sync` is false, brings the index up to date.
func openIndex(_ options: VaultOptions, sync: Bool) async throws -> VaultIndex {
    let vault = try options.openVault()
    let index = try VaultIndex.open(
        vault: vault, directory: options.indexDirectoryURL, mode: sync ? .readWrite : .readOnly)
    if sync { _ = try await VaultIndexer(vault: vault, index: index).sync() }
    return index
}
