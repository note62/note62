import Foundation
import Testing

@testable import Note62dKit

/// `StagedUpload` (docs/13): a file received piece by piece outside of the vault, checked before it may be used.
struct StagedUploadTests {
    private let directory = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("note62d-staged-\(UUID().uuidString)", isDirectory: true)

    private func names() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    }

    private func cleanup() { try? FileManager.default.removeItem(at: directory) }

    @Test func aCompleteFileIsKeptInAFolderOnlyTheServerReads() throws {
        defer { cleanup() }
        let bytes = Data((0..<2_097_152).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let staged = try StagedUpload(directory: directory, limit: bytes.count, expectedSize: bytes.count)
        for start in stride(from: 0, to: bytes.count, by: 65_536) {
            try staged.append(bytes.subdata(in: start..<min(start + 65_536, bytes.count)))
        }
        try staged.finish()
        #expect(staged.size == bytes.count)
        #expect(try Data(contentsOf: staged.url) == bytes)
        let mode = try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
    }

    @Test func theChecksumIsVerified() throws {
        defer { cleanup() }
        // SHA-256 of the three bytes "abc".
        let right = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        let staged = try StagedUpload(directory: directory, limit: 10, sha256: right.uppercased())
        try staged.append(Data("ab".utf8))
        try staged.append(Data("c".utf8))
        try staged.finish()
        let wrong = try StagedUpload(directory: directory, limit: 10, sha256: right)
        try wrong.append(Data("abd".utf8))
        #expect(throws: StagedUpload.Failure.wrongChecksum) { try wrong.finish() }
        #expect(names() == [staged.url.lastPathComponent])
    }

    @Test func moreThanTheLimitIsRefusedWithAndWithoutAKnownSize() throws {
        defer { cleanup() }
        #expect(throws: StagedUpload.Failure.tooLarge) {
            _ = try StagedUpload(directory: directory, limit: 4, expectedSize: 5)
        }
        let unknown = try StagedUpload(directory: directory, limit: 4)
        try unknown.append(Data("1234".utf8))
        #expect(throws: StagedUpload.Failure.tooLarge) { try unknown.append(Data("5".utf8)) }
        let declared = try StagedUpload(directory: directory, limit: 100, expectedSize: 4)
        #expect(throws: StagedUpload.Failure.tooLarge) { try declared.append(Data("12345".utf8)) }
        #expect(names().isEmpty, "a refused upload leaves nothing behind")
    }

    @Test func anInterruptedOrEmptyUploadIsRefused() throws {
        defer { cleanup() }
        let short = try StagedUpload(directory: directory, limit: 100, expectedSize: 4)
        try short.append(Data("12".utf8))
        #expect(throws: StagedUpload.Failure.incomplete) { try short.finish() }
        let empty = try StagedUpload(directory: directory, limit: 100)
        #expect(throws: StagedUpload.Failure.incomplete) { try empty.finish() }
        #expect(names().isEmpty)
    }

    @Test func anAbandonedUploadIsRemovedAndLeftoversAreRemovedAtStart() throws {
        defer { cleanup() }
        do {
            let abandoned = try StagedUpload(directory: directory, limit: 100)
            try abandoned.append(Data("x".utf8))
        }
        #expect(names().isEmpty)
        try Data("left".utf8).write(to: directory.appendingPathComponent(StagedUpload.prefix + "crash"))
        try Data("other".utf8).write(to: directory.appendingPathComponent("keep"))
        StagedUpload.removeLeftovers(in: directory)
        #expect(names() == ["keep"])
    }

    @Test func aLinkInPlaceOfTheFolderIsRefused() throws {
        defer { cleanup() }
        let target = directory.appendingPathComponent("target", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let link = directory.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(throws: StagedUpload.Failure.io) { _ = try StagedUpload(directory: link, limit: 10) }
    }
}
