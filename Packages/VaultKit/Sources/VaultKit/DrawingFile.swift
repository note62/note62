import Foundation

/// A drawing (docs/05): one PNG file that also carries the strokes in its own chunk, so that other apps show a
/// picture and Note62 can edit it again. The chunk is `ndRw`: ancillary, private and safe to copy. Its data is one
/// byte with the version of the format, then the data of the drawing (`PKDrawing`, opaque here).
///
/// The reader never trusts the file: a damaged or foreign file is a plain picture.
public enum DrawingFile {
    /// The extension of a new drawing (without the leading dot).
    public static let fileExtension = "sketch.png"
    /// The version of the chunk this code writes; a higher one is a picture only.
    static let version: UInt8 = 1
    /// The most drawing data that is read or written.
    public static let maximumDataSize = 32 * 1024 * 1024
    /// The biggest file that is opened for editing.
    public static let maximumFileSize = 64 * 1024 * 1024

    private static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let type = Array("ndRw".utf8)
    private static let end = Array("IEND".utf8)

    /// The drawing data of `png`; `nil` when it has none that can be edited (no chunk, a newer version, a wrong
    /// CRC, a cut or damaged file).
    public static func drawing(in png: Data) -> Data? {
        let bytes = [UInt8](png)
        guard let chunks = chunks(of: bytes), let chunk = chunks.first(where: { $0.type == type }) else { return nil }
        let data = bytes[(chunk.range.lowerBound + 8)..<(chunk.range.upperBound - 4)]
        guard data.count <= maximumDataSize + 1, data.first == version,
            crc(bytes[(chunk.range.lowerBound + 4)..<(chunk.range.upperBound - 4)])
                == number(bytes, at: chunk.range.upperBound - 4)
        else { return nil }
        return Data(data.dropFirst())
    }

    /// `png` with `drawing` in the chunk before `IEND`, replacing one that is there. `nil` when `png` is not a
    /// whole PNG or the data is too large.
    public static func embedding(_ drawing: Data, in png: Data) -> Data? {
        let bytes = [UInt8](png)
        guard drawing.count <= maximumDataSize, let chunks = chunks(of: bytes), let last = chunks.last else {
            return nil
        }
        var result = Data(signature)
        for chunk in chunks.dropLast() where chunk.type != type { result.append(contentsOf: bytes[chunk.range]) }
        var body = type
        body.append(version)
        body.append(contentsOf: drawing)
        result.append(contentsOf: bigEndian(UInt32(drawing.count + 1)))
        result.append(contentsOf: body)
        result.append(contentsOf: bigEndian(crc(body[...])))
        result.append(contentsOf: bytes[last.range])
        return result
    }

    private struct Chunk {
        let type: [UInt8]
        /// Length, type, data and CRC.
        let range: Range<Int>
    }

    /// The chunks up to and including `IEND`; `nil` when the file is not a PNG or is cut before that.
    private static func chunks(of bytes: [UInt8]) -> [Chunk]? {
        guard bytes.count >= signature.count, Array(bytes[..<signature.count]) == signature else { return nil }
        var chunks: [Chunk] = []
        var start = signature.count
        while bytes.count - start >= 12 {
            let length = Int(number(bytes, at: start))
            guard length <= bytes.count - start - 12 else { return nil }
            let chunk = Chunk(type: Array(bytes[(start + 4)..<(start + 8)]), range: start..<(start + 12 + length))
            chunks.append(chunk)
            if chunk.type == end { return chunks }
            start = chunk.range.upperBound
        }
        return nil
    }

    private static func number(_ bytes: [UInt8], at index: Int) -> UInt32 {
        bytes[index..<(index + 4)].reduce(0) { $0 << 8 | UInt32($1) }
    }

    private static func bigEndian(_ value: UInt32) -> [UInt8] {
        [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
    }

    private static let table: [UInt32] = (0..<256).map { index in
        (0..<8).reduce(UInt32(index)) { value, _ in value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
    }

    /// The CRC of PNG (ISO 3309).
    static func crc(_ bytes: ArraySlice<UInt8>) -> UInt32 {
        ~bytes.reduce(UInt32.max) { table[Int(($0 ^ UInt32($1)) & 0xFF)] ^ ($0 >> 8) }
    }
}
