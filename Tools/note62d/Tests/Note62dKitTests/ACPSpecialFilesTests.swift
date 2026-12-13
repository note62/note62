import Foundation
import Testing

@testable import Note62dKit

/// A named pipe in the vault or in the working copy must never hold a thread: opening one for reading waits for a
/// writer for ever. The code under test runs on a thread of its own and the test waits for it on a semaphore, so a
/// blocking open fails the test instead of stopping the whole run (a blocked thread cannot be cancelled, and a time
/// limit of the test is of no use when the blocked thread is one the runtime needs).
struct ACPSpecialFilesTests {
    /// Runs `work` on its own thread and returns its result, nil when it did not finish in time.
    private func finished<T: Sendable>(_ work: @escaping @Sendable () -> T) -> T? {
        let done = DispatchSemaphore(value: 0)
        let box = ResultBox<T>()
        Thread.detachNewThread {
            box.value = work()
            done.signal()
        }
        return done.wait(timeout: .now() + 30) == .success ? box.value : nil
    }

    private struct Outcome: Sendable {
        var copied: [String]
        var read: Bool
        var scanned: [String]
        var removed: Bool
    }

    private final class ResultBox<T: Sendable>: @unchecked Sendable {
        var value: T?
    }

    @Test(.timeLimit(.minutes(1))) func aPipeInTheVaultOrInTheCopyIsNeitherOpenedNorCopied() async throws {
        let env = try await Env()
        try Env.write(env.root, "Plain.md", "# Plain\n")
        guard mkfifo(env.root.appendingPathComponent("VaultPipe.md").path, 0o600) == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        let service = env.server.services[0]
        let policy = try ACPViewPolicy(vault: service.vault, serverExclusions: [], clientExclusions: [])
        let limits = env.server.configuration.acp
        let work = env.workFolder

        let outcome = finished { () -> Outcome? in
            guard let copy = try? ACPWorkingCopy(policy: policy, limits: limits, workDirectory: work) else {
                return nil
            }
            guard mkfifo(copy.url(of: "CopyPipe.md").path, 0o600) == 0 else { return nil }
            let read = copy.readFile("CopyPipe.md", limit: 1_000_000) != nil
            let contents = ACPWorkingCopy.contents(of: copy.url(of: "CopyPipe.md"), limit: 1_000_000) != nil
            let scanned = copy.scan().files.keys.sorted()
            let copied = scanned.filter { $0.hasPrefix("VaultPipe") }
            return Outcome(copied: copied, read: read || contents, scanned: scanned, removed: copy.remove())
        }
        let result = try #require(outcome ?? nil, "a pipe held a thread, or the copy could not be made")
        #expect(result.copied.isEmpty)
        #expect(!result.read)
        #expect(result.scanned.contains("Plain.md"))
        #expect(!result.scanned.contains { $0.hasSuffix("Pipe.md") })
        #expect(result.removed)
    }
}
