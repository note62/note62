import Foundation
import Testing

@testable import VaultKit

/// The drawing chunk in a PNG (docs/05): round trip, and damaged or foreign files that must stay pictures.
@Suite struct DrawingFileTests {
    /// A 1×1 PNG.
    private static let png = Data(
        base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!
    private static let drawing = Data((0..<2048).map { UInt8(truncatingIfNeeded: $0 &* 31) })

    private func embedded() throws -> Data { try #require(DrawingFile.embedding(Self.drawing, in: Self.png)) }

    private func chunkStart(_ data: Data) throws -> Int {
        try #require(data.range(of: Data("ndRw".utf8))).lowerBound - 4
    }

    @Test func theDataComesBackAndTheFileIsStillThePicture() throws {
        let file = try embedded()
        #expect(DrawingFile.drawing(in: file) == Self.drawing)
        #expect(file.count == Self.png.count + Self.drawing.count + 13)
        #expect(file.prefix(33) == Self.png.prefix(33))  // signature and header as they were
        #expect(file.suffix(12) == Self.png.suffix(12))  // IEND stays last
        #expect(DrawingFile.crc(ArraySlice("IEND".utf8)) == 0xAE42_6082)
    }

    @Test func aChunkThatIsThereIsReplaced() throws {
        let second = try #require(DrawingFile.embedding(Data([7]), in: try embedded()))
        #expect(DrawingFile.drawing(in: second) == Data([7]))
        #expect(second.count == Self.png.count + 14)
    }

    @Test func aPictureWithoutTheChunkIsNotADrawing() {
        #expect(DrawingFile.drawing(in: Self.png) == nil)
        #expect(DrawingFile.drawing(in: Data()) == nil)
        #expect(DrawingFile.drawing(in: Data("not a png".utf8)) == nil)
        #expect(DrawingFile.embedding(Self.drawing, in: Data("not a png".utf8)) == nil)
    }

    @Test func aCutFileNeverCrashesAndIsNotADrawing() throws {
        let file = try embedded()
        for length in [0, 4, 8, 9, 20, 40, file.count / 2, file.count - 13, file.count - 1] {
            #expect(DrawingFile.drawing(in: file.prefix(length)) == nil)
            #expect(DrawingFile.embedding(Self.drawing, in: file.prefix(length)) == nil)
        }
    }

    @Test func aWrongCRCOrANewerVersionIsAPicture() throws {
        var damaged = try embedded()
        let start = try chunkStart(damaged)
        damaged[start + 20] ^= 1
        #expect(DrawingFile.drawing(in: damaged) == nil)

        var newer = try embedded()
        newer[start + 8] = 2
        let body = [UInt8](newer[(start + 4)..<(start + 8 + Self.drawing.count + 1)])
        let crc = DrawingFile.crc(body[...])
        for index in 0..<4 {
            newer[start + 9 + Self.drawing.count + index] = UInt8(truncatingIfNeeded: crc >> (24 - 8 * index))
        }
        #expect(DrawingFile.drawing(in: newer) == nil)
    }

    @Test func anUnreasonableLengthIsRefused() throws {
        var file = try embedded()
        let start = try chunkStart(file)
        file.replaceSubrange(start..<(start + 4), with: [0xFF, 0xFF, 0xFF, 0xFF])
        #expect(DrawingFile.drawing(in: file) == nil)
        #expect(DrawingFile.embedding(Data(count: DrawingFile.maximumDataSize + 1), in: Self.png) == nil)
    }
}
