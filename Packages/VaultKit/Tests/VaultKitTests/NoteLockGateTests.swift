import Foundation
import Testing

@testable import VaultKit

/// Docs/16: a note that is being locked is never written, by any write of the vault and from any window.
@Suite struct NoteLockGateTests {
    private func text(_ folder: TempFolder, _ path: String) throws -> String {
        try String(bytes: folder.read(path), encoding: .utf8) ?? ""
    }

    @Test func everyWriteIsRefusedWhileTheNoteIsBeingLocked() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "one\n")
            vault.lockGate.begin(["a.md"])
            let refused = VaultError.noteBeingLocked("a.md")
            #expect(throws: refused) { try vault.writeNote("two\n", to: "a.md") }
            #expect(throws: refused) { try vault.writeNote("two\n", to: "a.md", ifUnchangedFrom: "one\n") }
            #expect(throws: refused) { try vault.replaceNote("two\n", at: "a.md") }
            #expect(throws: refused) { try vault.replaceNote("two\n", at: "a.md", ifUnchangedFrom: "one\n") }
            #expect(throws: refused) { try vault.replaceNoteKeepingForm("two\n", at: "a.md", ifUnchangedFrom: "one\n") }
            #expect(try text(folder, "a.md") == "one\n")
            // Other notes are not affected, and the note can be written again when the locking is over.
            try folder.write("b.md", "b\n")
            try vault.replaceNote("c\n", at: "b.md")
            vault.lockGate.end(["a.md"])
            try vault.replaceNote("two\n", at: "a.md")
            #expect(try text(folder, "a.md") == "two\n")
        }
    }

    @Test func theLockingItselfRewritesTheNoteItHoldsButOnlyWhenTheNoteIsUnchanged() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "one\n")
            vault.lockGate.begin(["a.md"])
            try vault.replaceNoteWhileLocking("two\n", at: "a.md", ifUnchangedFrom: "one\n")
            #expect(try text(folder, "a.md") == "two\n")
            #expect(throws: VaultError.conflict("a.md")) {
                try vault.replaceNoteWhileLocking("three\n", at: "a.md", ifUnchangedFrom: "one\n")
            }
            #expect(throws: VaultError.noteBeingLocked("a.md")) { try vault.replaceNote("x\n", at: "a.md") }
            vault.lockGate.end(["a.md"])
        }
    }

    @Test func twoLockingsOfTheSameNoteEachReleaseOnlyTheirOwnHold() throws {
        try withVault { first, folder in
            try folder.write("a.md", "one\n")
            let second = try Vault.open(at: folder.url)
            // Two windows lock the note (one of them a folder around it); the first to finish does not free it.
            first.lockGate.begin(["a.md"])
            second.lockGate.begin(["a.md", "b.md"])
            first.lockGate.end(["a.md"])
            #expect(first.lockGate.isLocking("a.md"))
            #expect(throws: VaultError.noteBeingLocked("a.md")) { try first.replaceNote("two\n", at: "a.md") }
            second.lockGate.end(["a.md", "b.md"])
            #expect(!first.lockGate.isLocking("a.md"))
            try first.replaceNote("two\n", at: "a.md")
            #expect(try text(folder, "a.md") == "two\n")
        }
    }

    @Test func aSecondWindowOnTheSameFolderSeesTheLocking() throws {
        try withVault { first, folder in
            try folder.write("a.md", "one\n")
            // Another window opens the vault again: a different value, the same folder.
            let second = try Vault.open(at: folder.url)
            first.lockGate.begin(["a.md"])
            #expect(second.lockGate.isLocking("a.md"))
            #expect(throws: VaultError.noteBeingLocked("a.md")) { try second.replaceNote("two\n", at: "a.md") }
            #expect(try text(folder, "a.md") == "one\n")
            first.lockGate.end(["a.md"])
            #expect(!second.lockGate.isLocking("a.md"))
        }
    }

    @Test func aConditionalWriteAlreadyRegisteredInTheGateIsNotGatedAgain() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "one\n")
            // The write passed the gate before the locking began; the locking begins before its inner replacement.
            vault.lockGate.begin(["a.md"])
            defer { vault.lockGate.end(["a.md"]) }
            let written = try vault.writeNoteUngated("two\n", to: "a.md", ifUnchangedFrom: "one\n")
            #expect(written == "two\n")
            #expect(try text(folder, "a.md") == "two\n")
        }
    }

    /// A writer that waits while it runs and writes the same note again is refused there, so it ends, and the locking
    /// that waits for it goes on.
    @Test(.timeLimit(.minutes(1))) func aWriterThatWritesTheNoteAgainDoesNotBlockTheLocking() async throws {
        let folder = try TempFolder()
        let vault = try Vault.open(at: folder.url)
        try folder.write("a.md", "one\n")
        let (gate, ended) = (vault.lockGate, Locked<Bool>(false))
        let (begun, signal) = AsyncStream.makeStream(of: Void.self)
        let writer = Task {
            try await gate.writing(to: "a.md") {
                gate.begin(["a.md"])
                signal.finish()
                try await Task.sleep(for: .milliseconds(200))
                defer { ended.set(true) }
                try vault.replaceNote("two\n", at: "a.md")
            }
        }
        for await _ in begun {}
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                gate.waitForWriters(of: ["a.md"])
                done.resume()
            }
        }
        #expect(ended.get())
        await #expect(throws: VaultError.noteBeingLocked("a.md")) { try await writer.value }
        await #expect(throws: VaultError.noteBeingLocked("a.md")) { try await gate.writing(to: "a.md") {} }
        gate.end(["a.md"])
        try await gate.writing(to: "a.md") {}
        #expect(try text(folder, "a.md") == "one\n")
    }

    @Test func aWriteThatIsAlreadyRunningFinishesBeforeTheLockingReadsTheFile() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "one\n")
            let prefix = vault.rootURL.path
            let started = DispatchSemaphore(value: 0)
            let drained = DispatchSemaphore(value: 0)
            let refusedMeanwhile = Locked<Bool>(false)
            let seenWhenDrained = Locked<String>("")
            // The locking begins while the write is between its check and its publication.
            AtomicFile.replaceHook.set(
                prefix: prefix,
                afterCheck: {
                    vault.lockGate.begin(["a.md"])
                    started.signal()
                    DispatchQueue.global().async {
                        vault.lockGate.waitForWriters(of: ["a.md"])
                        let file = vault.rootURL.appendingPathComponent("a.md")
                        seenWhenDrained.set((try? String(contentsOf: file, encoding: .utf8)) ?? "")
                        drained.signal()
                    }
                    // A new write is refused at once (atomically), not after the one that runs.
                    refusedMeanwhile.set((try? vault.replaceNote("late\n", at: "a.md")) == nil)
                    Thread.sleep(forTimeInterval: 0.2)
                },
                withoutExchange: false, afterExchange: nil)
            defer { AtomicFile.replaceHook.clear(prefix: prefix) }
            try vault.replaceNote("two\n", at: "a.md", ifUnchangedFrom: "one\n")
            started.wait()
            drained.wait()
            #expect(refusedMeanwhile.get())
            // The locking read the file only after the running write was done.
            #expect(seenWhenDrained.get() == "two\n")
            #expect(try text(folder, "a.md") == "two\n")
            vault.lockGate.end(["a.md"])
        }
    }
}

/// A value shared with a closure on another thread.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func get() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ new: Value) {
        lock.lock()
        value = new
        lock.unlock()
    }
}
