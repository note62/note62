import Foundation
import Testing

@testable import VaultKit

@Suite struct ShareClipFilesTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "n62-files-" + UUID().uuidString)

    private var box: ShareClipMailbox { ShareClipMailbox(directory: root.appending(path: "ShareClips")) }

    /// A synthetic file of `size` bytes; sparse, so a large one takes no room.
    private func file(_ name: String, size: Int = 3, in folder: String = "source") throws -> URL {
        let directory = root.appending(path: folder)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: name)
        #expect(FileManager.default.createFile(atPath: url.path, contents: nil))
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(size))
        return url
    }

    private func refusal(_ staging: inout ShareStaging, _ url: URL) -> ShareFileRefusal? {
        do {
            try staging.add(url)
            return nil
        } catch {
            return error as? ShareFileRefusal
        }
    }

    @Test func filesAreThereWhenTheRecordAppearsAndGoWithIt() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var staging = box.staging()
        try staging.add(try file("a.pdf", in: "one"), photo: false)
        try staging.add(try file("a.pdf", size: 5, in: "two"), photo: true)
        let entry = try box.submit(ShareClip(captured: .now), staging: staging)
        let files = try #require(try box.read(entry).files)
        #expect(files == [ShareClipFile(path: "0/a.pdf"), ShareClipFile(path: "1/a.pdf", photo: true)])
        #expect(files.allSatisfy { box.url(of: $0, in: entry) != nil })
        #expect(box.url(of: ShareClipFile(path: "../x"), in: entry) == nil)
        try box.remove(entry)
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.directory.path).isEmpty)
    }

    /// U+0301 at the start of a name makes one character with the slash before it.
    @Test func nameStartingWithACombiningMarkIsFound() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var staging = box.staging()
        try staging.add(try file("\u{301}report.pdf"))
        let entry = try box.submit(ShareClip(captured: .now), staging: staging)
        let stored = try #require(try box.read(entry).files?.first)
        #expect(box.url(of: stored, in: entry) != nil)
        #expect(box.url(of: ShareClipFile(path: "0/\u{301}x/y"), in: entry) == nil)
    }

    @Test func tooBigTooManyAndFoldersAreRefused() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var staging = box.staging()
        let large = try file("large.bin", size: ShareClip.maximumFileSize)
        #expect(refusal(&staging, try file("over.bin", size: ShareClip.maximumFileSize + 1)) == .tooLarge)
        #expect(refusal(&staging, root) == .unsupported)
        #expect(refusal(&staging, large) == nil)
        #expect(refusal(&staging, large) == nil)
        #expect(refusal(&staging, try file("one-more.bin")) == .tooLargeTogether)
        #expect(staging.files.count == 2)
        staging.discard()
        var many = box.staging()
        let small = try file("s.txt")
        for _ in 1..<ShareClip.maximumFileCount { try many.add(small) }
        #expect(!many.isFull)
        try many.add(small)
        #expect(many.isFull)
        #expect(refusal(&many, small) == .tooMany)
    }

    @Test func leftoversGoAfterADayAndRecordsStay() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var killed = box.staging()
        try killed.add(try file("a"))
        var saved = box.staging()
        try saved.add(try file("b"))
        let entry = try box.submit(ShareClip(captured: .now), staging: saved)
        let orphan = box.filesDirectory("gone")
        try FileManager.default.createDirectory(at: orphan, withIntermediateDirectories: true)
        box.removeLeftovers()
        #expect(FileManager.default.fileExists(atPath: killed.directory.path))
        box.removeLeftovers(now: Date().addingTimeInterval(ShareClipMailbox.leftoverAge + 60))
        #expect(!FileManager.default.fileExists(atPath: killed.directory.path))
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
        #expect(FileManager.default.fileExists(atPath: box.filesDirectory(entry.id).path))
    }

    @Test func rejectedRecordKeepsItsFiles() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var staging = box.staging()
        try staging.add(try file("a"))
        let entry = try box.submit(ShareClip(captured: .now), staging: staging)
        try box.reject(entry, reason: "r")
        let kept = box.directory.appending(path: "rejected/\(entry.id).files/0/a")
        #expect(FileManager.default.fileExists(atPath: kept.path))
    }
}
