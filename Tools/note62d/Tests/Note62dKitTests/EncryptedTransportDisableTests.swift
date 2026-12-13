import Foundation
import SyncKit
import Testing
import VaultKit

@testable import Note62dKit

/// `disable`, `init` and `password` from partial states, and under the lock of the header (ADR 0008).
struct EncryptedTransportDisableTests {
    private enum Piece: CaseIterable {
        case header, original, history, seen, key, mark
    }

    /// A vault set up by `init`, with the history and the remembered parts there too, then without `missing`.
    private func setUp(without missing: Set<Piece>) async throws -> (env: Env, files: TransportFiles) {
        let env = try await Env()
        let configuration = env.server.configuration
        _ = try EncryptionCommands.initialize(
            configuration: configuration, password: transportPassword, encryption: cheapEncryption)
        let opened = try NoteServer.openedVault(configuration, named: nil)
        let files = TransportFiles(state: opened.state, keyFile: opened.configuration.encryptionKeyFile)
        _ = try EncryptionCommands.changePassword(
            configuration: configuration, newPassword: "a second long password", encryption: cheapEncryption)
        let manager = FileManager.default
        for piece in missing {
            switch piece {
            case .header: try manager.removeItem(at: files.header)
            case .original: try manager.removeItem(at: files.original)
            case .history: try manager.removeItem(at: files.history)
            case .seen: try manager.removeItem(at: files.seen)
            case .key: try manager.removeItem(at: files.keyFile)
            case .mark: try EncryptionMarker.remove(in: env.root)
            }
        }
        return (env, files)
    }

    @Test func disableFromAnyPartialStateLeavesAStateWhereInitPasses() async throws {
        let pieces = Piece.allCases
        // Every subset of the six pieces (64 states, the small ones, each a little vault in a folder).
        for mask in 0..<(1 << pieces.count) {
            let missing = Set(pieces.enumerated().filter { mask & (1 << $0.offset) != 0 }.map(\.element))
            let (env, files) = try await setUp(without: missing)
            let configuration = env.server.configuration
            _ = try EncryptionCommands.disable(configuration: configuration)
            for path in [files.header, files.original, files.history, files.seen, files.keyFile] {
                #expect(!FileManager.default.fileExists(atPath: path.path), "\(missing): \(path.lastPathComponent)")
            }
            #expect(!EncryptionMarker.isSet(in: env.root), "\(missing)")
            // Again: nothing is left to do and it is no error.
            _ = try EncryptionCommands.disable(configuration: configuration)
            let created = try EncryptionCommands.initialize(
                configuration: configuration, password: transportPassword, encryption: cheapEncryption)
            #expect(created.recoveryPhrase.split(separator: " ").count == 24, "\(missing)")
            #expect(EncryptionMarker.isSet(in: env.root))
        }
    }

    @Test func passwordInAPartialStateSaysWhatToDo() async throws {
        let (env, files) = try await setUp(without: [.header])
        let configuration = env.server.configuration
        do {
            _ = try EncryptionCommands.changePassword(
                configuration: configuration, newPassword: "a third long password", encryption: cheapEncryption)
            Issue.record("a vault without its header has no password to change")
        } catch let error as ConfigurationError {
            #expect(error.message.contains(files.original.path))
            #expect(error.message.contains("disable"))
        }
        try FileManager.default.removeItem(at: files.keyFile)
        do {
            _ = try EncryptionCommands.changePassword(
                configuration: configuration, newPassword: "a third long password", encryption: cheapEncryption)
            Issue.record("a vault without its key has no password to change")
        } catch let error as ConfigurationError {
            #expect(error.message.contains("key"))
            #expect(error.message.contains("init"))
        }
    }

    @Test func aReplacementThatIsRunningCannotMakeTheHeaderAgainAfterDisable() async throws {
        let env = try await Env()
        let configuration = env.server.configuration
        _ = try EncryptionCommands.initialize(
            configuration: configuration, password: transportPassword, encryption: cheapEncryption)
        let opened = try NoteServer.openedVault(configuration, named: nil)
        let files = TransportFiles(state: opened.state, keyFile: nil)
        let key = try TransportKeyFile.read(from: files.keyFile)
        let current = try VaultHeader.parse(try Data(contentsOf: files.header))
        let fresh = try VaultEncryption.rewrapped(
            current, key: key, newPassword: "a second long password", configuration: cheapEncryption)
        let etag = TransportHeader.etag(of: try Data(contentsOf: files.header))

        let finished = DispatchGroup()
        let started = LockedFlag()
        var header = TransportHeader(files: files)
        // After the replacement has read the header (and holds the lock), `disable` is started on another thread. It
        // has to wait: when it does not, it removes the header while the replacement is still to write it.
        header.beforeWrite = {
            finished.enter()
            DispatchQueue.global().async {
                started.set()
                _ = try? EncryptionCommands.disable(configuration: configuration)
                finished.leave()
            }
            // Give it every chance to get ahead (a bounded spin, no clock): it must not remove the header yet.
            var turns = 0
            while turns < 200_000 && FileManager.default.fileExists(atPath: files.header.path) {
                sched_yield()
                turns += 1
            }
        }
        _ = try header.replace(with: fresh.header, matching: [etag])
        await withCheckedContinuation { continuation in finished.notify(queue: .global()) { continuation.resume() } }
        #expect(started.isSet)
        // The replacement was whole, `disable` came after it and took everything away: no header is left.
        #expect(!FileManager.default.fileExists(atPath: files.header.path))
        #expect(!FileManager.default.fileExists(atPath: files.keyFile.path))
        #expect(!EncryptionMarker.isSet(in: env.root))
        // A replacement that comes later finds no header and writes none.
        let late = TransportHeader(files: files)
        #expect(throws: TransportHeader.ReplaceFailure.self) {
            _ = try late.replace(with: fresh.header, matching: [etag])
        }
        #expect(!FileManager.default.fileExists(atPath: files.header.path))
    }
}

final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}
