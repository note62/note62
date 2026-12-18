import Foundation
import Testing

@testable import VaultKit

@Suite struct ShareClipMailboxTests {
    private func mailbox() throws -> ShareClipMailbox {
        let root = FileManager.default.temporaryDirectory.appending(path: "n62-mailbox-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return ShareClipMailbox(directory: root.appending(path: "ShareClips"))
    }

    private let clip = ShareClip(
        url: "https://example.com", title: "Title ěšč", tags: ["a"], selection: "quote",
        captured: Date(timeIntervalSince1970: 1_797_586_200))

    @Test func submittedRecordIsReadBackWholeAndLeavesNoTemporaryFile() throws {
        let box = try mailbox()
        let entry = try box.submit(clip)
        #expect(try box.read(entry) == clip)
        #expect(box.pending() == [entry])
        let files = try FileManager.default.contentsOfDirectory(atPath: box.directory.path)
        #expect(files == [entry.name])
    }

    @Test func pendingIsOldestFirstAndIgnoresOtherFiles() throws {
        let box = try mailbox()
        let first = try box.submit(clip)
        let second = try box.submit(clip)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: second.url.path)
        try Data().write(to: box.directory.appending(path: "note.txt"))
        #expect(box.pending() == [second, first])
    }

    @Test func missingFolderHasNothingPending() throws {
        #expect(try mailbox().pending().isEmpty)
    }

    @Test func removedRecordIsGone() throws {
        let box = try mailbox()
        let entry = try box.submit(clip)
        try box.remove(entry)
        #expect(box.pending().isEmpty)
    }

    @Test func rejectedRecordIsKeptWithTheReason() throws {
        let box = try mailbox()
        let entry = try box.submit(clip)
        try box.reject(entry, reason: "broken")
        #expect(box.pending().isEmpty)
        let rejected = box.directory.appending(path: "rejected")
        #expect(FileManager.default.fileExists(atPath: rejected.appending(path: entry.name).path))
        #expect(
            try String(contentsOf: rejected.appending(path: entry.name + ".error.txt"), encoding: .utf8) == "broken")
    }

    @Test func invalidFileCannotBeRead() throws {
        let box = try mailbox()
        try FileManager.default.createDirectory(at: box.directory, withIntermediateDirectories: true)
        let url = box.directory.appending(path: "x.json")
        try Data("{\"url\": 5}".utf8).write(to: url)
        #expect(throws: (any Error).self) { try box.read(ShareClipMailbox.Entry(url: url)) }
    }

    @Test func withoutAnAppGroupThereIsNoMailbox() {
        #expect(ShareClipMailbox.shared(group: nil) == nil)
        #expect(ShareClipMailbox.shared(group: "") == nil)
    }

    @Test func doneMarkSurvivesUntilTheRecordIsRemoved() throws {
        let box = try mailbox()
        let entry = try box.submit(clip)
        #expect(box.doneNote(for: entry) == nil)
        try box.markDone(entry, note: "WebClips/A.md")
        #expect(box.doneNote(for: entry) == "WebClips/A.md")
        #expect(box.pending() == [entry])
        try box.remove(entry)
        #expect(box.doneNote(for: entry) == nil)
    }

    #if canImport(Darwin)
    @Test func watchReportsANewRecord() async throws {
        let box = try mailbox()
        let seen = Flag()
        let watch = try #require(box.watch { seen.set() })
        defer { watch.cancel() }
        _ = try box.submit(clip)
        for _ in 0..<100 where !seen.value { try await Task.sleep(for: .milliseconds(50)) }
        #expect(seen.value)
    }
    #endif
}

#if canImport(Darwin)
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false
    var value: Bool { lock.withLock { raised } }
    func set() { lock.withLock { raised = true } }
}
#endif
