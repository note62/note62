import Foundation
import Testing

@testable import VaultKit

/// Adopting the shared ID of a vault (#1008): `vault.json`, the support folder and the steps of the app move to the
/// new ID in one step that finishes after a crash at any point.
struct VaultIDAdoptionTests {
    /// Steps run, by (from, to); a step that fails while `fails` is set.
    final class Steps: @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [String] = []
        var fails = false

        var step: VaultIDAdoption.Step {
            { [self] from, to in
                try lock.withLock {
                    if fails { throw CocoaError(.fileWriteUnknown) }
                    calls.append("\(from)>\(to)")
                }
            }
        }

        var count: Int { lock.withLock { calls.count } }
    }

    private struct Setup {
        let folder: TempFolder
        let vault: URL
        let support: URL
        let from: UUID
        let to = UUID()

        init() throws {
            folder = try TempFolder("adoption")
            vault = folder.url.appendingPathComponent("vault", isDirectory: true)
            support = folder.url.appendingPathComponent("support", isDirectory: true)
            try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
            from = try Vault.open(at: vault).id
            // Other keys of `vault.json`, known and unknown, stay as they are.
            let manifest = vault.appendingPathComponent(".note62/vault.json")
            var object = try JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any] ?? [:]
            object["name"] = "Second Brain"
            object["futureKey"] = ["kept": true]
            try JSONSerialization.data(withJSONObject: object).write(to: manifest)
            try folder.write("support/Note62/\(VaultSupportFolder.name(for: from))/history/index.json", "history\n")
            try folder.write("support/Note62/\(VaultSupportFolder.name(for: from))/sync/account.json", "account\n")
        }

        func supportFile(_ id: UUID, _ relative: String) -> String? {
            try? String(
                contentsOf: support.appendingPathComponent("Note62/\(VaultSupportFolder.name(for: id))/\(relative)"),
                encoding: .utf8)
        }

        func manifest() throws -> [String: Any] {
            let data = try Data(contentsOf: vault.appendingPathComponent(".note62/vault.json"))
            return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        }

        var journal: URL { VaultIDAdoption.journalURL(applicationSupport: support, from: from) }

        func writeJournal() throws {
            try FileManager.default.createDirectory(
                at: journal.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(VaultIDAdoption.Record(from: from, to: to, vaultPath: vault.path))
                .write(to: journal)
        }

        func expectAdopted(sourceLocation: SourceLocation = #_sourceLocation) throws {
            #expect(try Vault.open(at: vault).id == to, sourceLocation: sourceLocation)
            #expect(supportFile(to, "history/index.json") == "history\n", sourceLocation: sourceLocation)
            #expect(supportFile(to, "sync/account.json") == "account\n", sourceLocation: sourceLocation)
            #expect(supportFile(from, "history/index.json") == nil, sourceLocation: sourceLocation)
            let manifest = try manifest()
            #expect(manifest["name"] as? String == "Second Brain", sourceLocation: sourceLocation)
            #expect((manifest["futureKey"] as? [String: Bool])?["kept"] == true, sourceLocation: sourceLocation)
            #expect(!FileManager.default.fileExists(atPath: journal.path), sourceLocation: sourceLocation)
        }
    }

    @Test func everythingMovesToTheNewID() throws {
        let setup = try Setup()
        defer { setup.folder.cleanup() }
        let steps = Steps()
        try VaultIDAdoption.adopt(
            vaultAt: setup.vault, from: setup.from, to: setup.to, applicationSupport: setup.support,
            steps: [steps.step])
        try setup.expectAdopted()
        #expect(steps.count == 1)
        #expect(VaultIDAdoption.pending(applicationSupport: setup.support).isEmpty)
    }

    @Test func aCrashRightAfterTheJournalIsFinishedAtTheStart() throws {
        let setup = try Setup()
        defer { setup.folder.cleanup() }
        try setup.writeJournal()
        let steps = Steps()
        #expect(VaultIDAdoption.finishPending(applicationSupport: setup.support, steps: [steps.step]).isEmpty)
        try setup.expectAdopted()
        #expect(steps.count == 1)
    }

    @Test func aCrashAfterVaultJsonMovesTheFolderBeforeTheVaultUsesIt() throws {
        let setup = try Setup()
        defer { setup.folder.cleanup() }
        try setup.writeJournal()
        #expect(try Vault.replaceVaultID(at: setup.vault, from: setup.from, to: setup.to) == .replaced)
        // Whoever opens the vault now asks for the folder of the new ID and gets the old data, not an empty folder.
        let root = VaultSupportFolder.root(applicationSupport: setup.support, vaultID: setup.to)
        #expect(
            try String(contentsOf: root.appendingPathComponent("history/index.json"), encoding: .utf8) == "history\n")
        let steps = Steps()
        #expect(VaultIDAdoption.finishPending(applicationSupport: setup.support, steps: [steps.step]).isEmpty)
        try setup.expectAdopted()
        #expect(steps.count == 1)
    }

    @Test func theFolderOfTheNewIDTakesNothingBeforeVaultJsonHasIt() throws {
        let setup = try Setup()
        defer { setup.folder.cleanup() }
        // A crash right after the journal: `vault.json` still has the old ID, the old folder is still its own.
        try setup.writeJournal()
        _ = VaultSupportFolder.root(applicationSupport: setup.support, vaultID: setup.to)
        #expect(setup.supportFile(setup.from, "history/index.json") == "history\n")
        #expect(setup.supportFile(setup.to, "history/index.json") == nil)
        #expect(VaultIDAdoption.finishPending(applicationSupport: setup.support).isEmpty)
        try setup.expectAdopted()
    }

    @Test func aSupportFolderThatCannotMoveKeepsTheJournal() throws {
        let setup = try Setup()
        defer { setup.folder.cleanup() }
        // A file where the folder of the new ID is to go.
        try setup.folder.write("support/Note62/\(VaultSupportFolder.name(for: setup.to))", "in the way\n")
        #expect(throws: (any Error).self) {
            try VaultIDAdoption.adopt(
                vaultAt: setup.vault, from: setup.from, to: setup.to, applicationSupport: setup.support)
        }
        #expect(setup.supportFile(setup.from, "history/index.json") == "history\n")
        #expect(VaultIDAdoption.pending(applicationSupport: setup.support).count == 1)
        #expect(VaultIDAdoption.finishPending(applicationSupport: setup.support).count == 1)
        try FileManager.default.removeItem(
            at: setup.support.appendingPathComponent("Note62/\(VaultSupportFolder.name(for: setup.to))"))
        #expect(VaultIDAdoption.finishPending(applicationSupport: setup.support).isEmpty)
        try setup.expectAdopted()
    }

    @Test func aFailingStepKeepsTheJournalAndRunsAgain() throws {
        let setup = try Setup()
        defer { setup.folder.cleanup() }
        let steps = Steps()
        steps.fails = true
        #expect(throws: (any Error).self) {
            try VaultIDAdoption.adopt(
                vaultAt: setup.vault, from: setup.from, to: setup.to, applicationSupport: setup.support,
                steps: [steps.step])
        }
        #expect(VaultIDAdoption.pending(applicationSupport: setup.support).count == 1)
        #expect(VaultIDAdoption.finishPending(applicationSupport: setup.support, steps: [steps.step]).count == 1)
        steps.fails = false
        #expect(VaultIDAdoption.finishPending(applicationSupport: setup.support, steps: [steps.step]).isEmpty)
        try setup.expectAdopted()
        #expect(steps.count == 1)
    }

    @Test func anUnreachableVaultMovesNothingAndWaits() throws {
        let setup = try Setup()
        defer { setup.folder.cleanup() }
        try setup.writeJournal()
        let aside = setup.folder.url.appendingPathComponent("unmounted")
        try FileManager.default.moveItem(at: setup.vault, to: aside)
        #expect(VaultIDAdoption.finishPending(applicationSupport: setup.support).count == 1)
        #expect(setup.supportFile(setup.from, "history/index.json") == "history\n")
        #expect(setup.supportFile(setup.to, "history/index.json") == nil)
        // The disk is back.
        try FileManager.default.moveItem(at: aside, to: setup.vault)
        #expect(VaultIDAdoption.finishPending(applicationSupport: setup.support).isEmpty)
        try setup.expectAdopted()
    }

    @Test func anotherVaultInThePlaceEndsTheAdoption() throws {
        let setup = try Setup()
        defer { setup.folder.cleanup() }
        try setup.writeJournal()
        let third = UUID()
        #expect(try Vault.replaceVaultID(at: setup.vault, from: setup.from, to: third) == .replaced)
        #expect(VaultIDAdoption.finishPending(applicationSupport: setup.support).isEmpty)
        #expect(try Vault.open(at: setup.vault).id == third)
        #expect(setup.supportFile(setup.from, "history/index.json") == "history\n")
        #expect(setup.supportFile(setup.to, "history/index.json") == nil)
        #expect(!FileManager.default.fileExists(atPath: setup.journal.path))
    }

    @Test func aFolderOfTheNewIDIsMergedWithoutOverwriting() throws {
        let setup = try Setup()
        defer { setup.folder.cleanup() }
        try setup.folder.write("support/Note62/\(VaultSupportFolder.name(for: setup.to))/history/index.json", "new\n")
        try VaultIDAdoption.adopt(
            vaultAt: setup.vault, from: setup.from, to: setup.to, applicationSupport: setup.support)
        #expect(setup.supportFile(setup.to, "history/index.json") == "new\n")
        #expect(setup.supportFile(setup.to, "sync/account.json") == "account\n")
        #expect(try Vault.open(at: setup.vault).id == setup.to)
    }

    /// The sync state says what the files of one folder were: the vault keeps the state of its own folder, and what
    /// the new ID had for another folder is not joined with it.
    @Test func theSyncStateOfAnotherFolderIsNotTakenOver() throws {
        let setup = try Setup()
        defer { setup.folder.cleanup() }
        let own = "support/Note62/\(VaultSupportFolder.name(for: setup.from))/sync"
        let other = "support/Note62/\(VaultSupportFolder.name(for: setup.to))/sync"
        try setup.folder.write("\(own)/state-a/state.json", "own\n")
        try setup.folder.write("\(other)/state-a/state.json", "other\n")
        try setup.folder.write("\(other)/state-b/state.json", "other\n")
        try setup.folder.write("\(other)/account.json", "kept\n")
        try VaultIDAdoption.adopt(
            vaultAt: setup.vault, from: setup.from, to: setup.to, applicationSupport: setup.support)
        #expect(setup.supportFile(setup.to, "sync/state-a/state.json") == "own\n")
        #expect(setup.supportFile(setup.to, "sync/state-b/state.json") == nil)
        #expect(setup.supportFile(setup.to, "sync/account.json") == "kept\n")
        // Again, as after a crash at the end: the state that moved stays.
        try setup.writeJournal()
        #expect(VaultIDAdoption.finishPending(applicationSupport: setup.support).isEmpty)
        #expect(setup.supportFile(setup.to, "sync/state-a/state.json") == "own\n")
    }

    /// An adoption that stops while the states move goes on without losing the ones that moved already.
    @Test(arguments: ["state-a", "state-b"])
    func aStateThatCannotMoveCostsNoOther(locked: String) throws {
        let setup = try Setup()
        defer { setup.folder.cleanup() }
        let own = "support/Note62/\(VaultSupportFolder.name(for: setup.from))/sync"
        for state in ["state-a", "state-b"] { try setup.folder.write("\(own)/\(state)/state.json", "own\n") }
        try setup.folder.write(
            "support/Note62/\(VaultSupportFolder.name(for: setup.to))/sync/state-a/state.json", "other\n")
        let fileManager = FileManager.default
        let path = setup.folder.url.appendingPathComponent("\(own)/\(locked)").path
        try fileManager.setAttributes([.immutable: true], ofItemAtPath: path)
        try? VaultIDAdoption.adopt(
            vaultAt: setup.vault, from: setup.from, to: setup.to, applicationSupport: setup.support)
        for id in [setup.from, setup.to] {
            let sync = "Note62/\(VaultSupportFolder.name(for: id))/sync/\(locked)"
            try? fileManager.setAttributes(
                [.immutable: false], ofItemAtPath: setup.support.appendingPathComponent(sync).path)
        }
        #expect(VaultIDAdoption.finishPending(applicationSupport: setup.support).isEmpty)
        for state in ["state-a", "state-b"] {
            #expect(setup.supportFile(setup.to, "sync/\(state)/state.json") == "own\n")
        }
    }

    /// The states move in one rename: when it fails, all of them are still in the old place.
    @Test func theSyncStatesMoveTogether() throws {
        let setup = try Setup()
        defer { setup.folder.cleanup() }
        let own = "support/Note62/\(VaultSupportFolder.name(for: setup.from))"
        let other = "support/Note62/\(VaultSupportFolder.name(for: setup.to))"
        for state in ["state-a", "state-b"] { try setup.folder.write("\(own)/sync/\(state)/state.json", "own\n") }
        try setup.folder.write("\(other)/sync/account.json", "kept\n")
        // The source folder allows no removal, so the last rename fails.
        let source = setup.folder.url.appendingPathComponent(own)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: source.path)
        #expect(throws: (any Error).self) {
            try VaultIDAdoption.adopt(
                vaultAt: setup.vault, from: setup.from, to: setup.to, applicationSupport: setup.support)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: source.path)
        for state in ["state-a", "state-b"] {
            #expect(setup.supportFile(setup.from, "sync/\(state)/state.json") == "own\n")
        }
        #expect(VaultIDAdoption.finishPending(applicationSupport: setup.support).isEmpty)
        for state in ["state-a", "state-b"] {
            #expect(setup.supportFile(setup.to, "sync/\(state)/state.json") == "own\n")
        }
        #expect(setup.supportFile(setup.to, "sync/account.json") == "kept\n")
    }

    @Test func aFolderOfTheOldUppercaseNameMovesToo() throws {
        let setup = try Setup()
        defer { setup.folder.cleanup() }
        let lower = setup.support.appendingPathComponent("Note62/\(VaultSupportFolder.name(for: setup.from))")
        let upper = setup.support.appendingPathComponent("Note62/\(setup.from.uuidString)-tmp")
        // Rename through a third name so that it works on a file system that ignores case.
        try FileManager.default.moveItem(at: lower, to: upper)
        try FileManager.default.moveItem(
            at: upper, to: setup.support.appendingPathComponent("Note62/\(setup.from.uuidString)"))
        try VaultIDAdoption.adopt(
            vaultAt: setup.vault, from: setup.from, to: setup.to, applicationSupport: setup.support)
        try setup.expectAdopted()
    }

    @Test func theSameIDChangesNothing() throws {
        let setup = try Setup()
        defer { setup.folder.cleanup() }
        try VaultIDAdoption.adopt(
            vaultAt: setup.vault, from: setup.from, to: setup.from, applicationSupport: setup.support)
        #expect(try Vault.open(at: setup.vault).id == setup.from)
        #expect(setup.supportFile(setup.from, "history/index.json") == "history\n")
        #expect(!FileManager.default.fileExists(atPath: setup.journal.deletingLastPathComponent().path))
    }

    @Test func aVaultWithoutVaultJsonGetsNoNewOne() throws {
        let setup = try Setup()
        defer { setup.folder.cleanup() }
        try FileManager.default.removeItem(at: setup.vault.appendingPathComponent(".note62/vault.json"))
        #expect(throws: VaultError.self) {
            _ = try Vault.replaceVaultID(at: setup.vault, from: setup.from, to: setup.to)
        }
        #expect(!FileManager.default.fileExists(atPath: setup.vault.appendingPathComponent(".note62/vault.json").path))
    }
}
