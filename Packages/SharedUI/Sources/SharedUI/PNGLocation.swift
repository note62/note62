import Compression
import Foundation
import ImageIO

/// The location in the metadata of a PNG. The system leaves the old EXIF in the file when it rewrites the metadata of
/// a PNG, so the chunks are changed here: every other chunk, the picture first of all, keeps its bytes.
enum PNGLocation {
    private static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    /// The most text of a chunk that is looked into, packed or unpacked; more is refused, not skipped.
    static let longestText = 4 << 20

    static func removed(from data: Data) throws(PhotoLocation.CannotRemove) -> Data {
        let bytes = [UInt8](data)
        guard bytes.starts(with: signature) else { throw PhotoLocation.CannotRemove() }
        var output = signature
        var changed = false
        var position = signature.count
        while position + 12 <= bytes.count {
            let length = ByteOrder.big.number(bytes, at: position, count: 4)
            let end = position + 12 + length
            // A damaged end is copied as it is: a reader stops there too.
            guard end <= bytes.count else { break }
            let type = String(bytes: bytes[position + 4..<position + 8], encoding: .utf8) ?? ""
            let isMetadata = ["eXIf", "tEXt", "zTXt", "iTXt"].contains(type)
            switch isMetadata ? try change(type: type, content: Array(bytes[position + 8..<end - 4])) : .keep {
            case .keep: output += bytes[position..<end]
            case .drop: changed = true
            case .replace(let new):
                changed = true
                output += chunk(type, new)
            }
            position = end
        }
        guard changed else { return data }
        return Data(output + bytes[position...])
    }

    private enum Change {
        case keep, drop
        case replace([UInt8])
    }

    private static func change(type: String, content: [UInt8]) throws(PhotoLocation.CannotRemove) -> Change {
        switch type {
        case "eXIf":
            var block = content
            return try ExifBlock.removeGPS(from: &block) ? .replace(block) : .keep
        case "tEXt", "zTXt", "iTXt":
            guard let nul = content.firstIndex(of: 0) else { return .keep }
            let keyword = String(bytes: content[..<nul], encoding: .utf8) ?? ""
            // ImageMagick writes single properties as texts: `exif:GPSLatitude`, `photoshop:City`.
            if PhotoLocation.isPlace(String(keyword.split(separator: ":").last ?? "")) { return .drop }
            let isXMP = keyword == "XML:com.adobe.xmp"
            guard isXMP || keyword.hasPrefix("Raw profile type ") else { return .keep }
            guard let text = text(of: type, content[(nul + 1)...]) else { throw PhotoLocation.CannotRemove() }
            guard isXMP else {
                // A profile as hexadecimal text (older tools) is only looked into; one with a place is refused.
                if try hasPlace(inRawProfile: text) { throw PhotoLocation.CannotRemove() }
                return .keep
            }
            guard let metadata = CGImageMetadataCreateFromXMPData(Data(text) as CFData) else {
                throw PhotoLocation.CannotRemove()
            }
            guard let cleaned = PhotoLocation.withoutPlace(metadata) else { return .keep }
            // XMP belongs into iTXt; a compressed zTXt cannot take the plain packet.
            guard type != "zTXt", let packet = CGImageMetadataCreateXMPData(cleaned, nil) as Data? else {
                throw PhotoLocation.CannotRemove()
            }
            // Not compressed, no language, no translated keyword.
            let head = type == "iTXt" ? Array(keyword.utf8) + [0, 0, 0, 0, 0] : Array(content[...nul])
            return .replace(head + [UInt8](packet))
        default: return .keep
        }
    }

    /// The text of a chunk after its keyword; `nil` when it cannot be read.
    private static func text(of type: String, _ rest: ArraySlice<UInt8>) -> [UInt8]? {
        guard rest.count <= longestText else { return nil }
        switch type {
        case "tEXt": return Array(rest)
        case "zTXt": return rest.first == 0 ? inflated(rest.dropFirst()) : nil
        default:
            // Compression flag, method, language, 0, translated keyword, 0, text.
            guard rest.count >= 4, let flag = rest.first else { return nil }
            let parts = rest.dropFirst(2).split(separator: 0, maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { return nil }
            return flag == 0 ? Array(parts[2]) : inflated(parts[2])
        }
    }

    /// Unpacked piece by piece and only up to the limit: a few kilobytes can hold hundreds of megabytes.
    private static func inflated(_ data: ArraySlice<UInt8>) -> [UInt8]? {
        // The system takes the deflated data without the two bytes of the zlib header.
        var rest = Data(data.dropFirst(2))
        let filter = try? InputFilter(.decompress, using: .zlib) { (count: Int) -> Data? in
            let part = rest.prefix(count)
            rest = rest.dropFirst(count)
            return part.isEmpty ? nil : part
        }
        guard let filter else { return nil }
        var text: [UInt8] = []
        do {
            while let part = try filter.readData(ofLength: 1 << 16), !part.isEmpty {
                text += part
                guard text.count <= longestText else { return nil }
            }
        } catch {
            return nil
        }
        return text
    }

    /// `\n<name>\n<length>\n<hexadecimal bytes in lines>`.
    private static func hasPlace(inRawProfile text: [UInt8]) throws(PhotoLocation.CannotRemove) -> Bool {
        let lines = text.split(separator: 0x0A)
        guard let name = lines.first.map({ String(bytes: $0, encoding: .utf8) ?? "" }) else { return false }
        let digits = lines.dropFirst(2).joined().compactMap { Character(UnicodeScalar($0)).hexDigitValue }
        var profile = stride(from: 0, to: digits.count - 1, by: 2).map { UInt8(digits[$0] << 4 | digits[$0 + 1]) }
        if name == "iptc" {
            // Datasets `1C 02 <number>`: content location, city, sublocation, state, country.
            let places: Set<UInt8> = [26, 27, 90, 92, 95, 100, 101]
            return profile.indices.dropLast(2).contains {
                profile[$0] == 0x1C && profile[$0 + 1] == 2 && places.contains(profile[$0 + 2])
            }
        }
        if profile.starts(with: Array("Exif".utf8)) { return try ExifBlock.removeGPS(from: &profile) }
        guard let metadata = CGImageMetadataCreateFromXMPData(Data(profile) as CFData) else { return false }
        return !PhotoLocation.tags(of: metadata).isEmpty
    }

    static func chunk(_ type: String, _ content: [UInt8]) -> [UInt8] {
        let body = Array(type.utf8) + content
        return ByteOrder.big.bytes(content.count) + body + ByteOrder.big.bytes(Int(checksum(body)))
    }

    /// CRC-32 as PNG has it.
    private static func checksum(_ bytes: [UInt8]) -> UInt32 {
        ~bytes.reduce(~0) { crc, byte in
            (0..<8).reduce(crc ^ UInt32(byte)) { value, _ in value & 1 == 1 ? value >> 1 ^ 0xEDB8_8320 : value >> 1 }
        }
    }
}

/// The order of the bytes of a number.
enum ByteOrder {
    case big, little

    func number(_ bytes: [UInt8], at start: Int, count: Int) -> Int {
        let part = bytes[start..<start + count]
        return self == .big ? part.reduce(0) { $0 << 8 | Int($1) } : part.reversed().reduce(0) { $0 << 8 | Int($1) }
    }

    /// Four bytes.
    func bytes(_ number: Int) -> [UInt8] {
        let big = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: number >> $0) }
        return self == .big ? big : big.reversed()
    }
}

/// A block of EXIF (a small TIFF). The coordinates are a directory of their own that the first one points to.
enum ExifBlock {
    /// Overwrites the coordinates with zeros and takes the pointer to them out; nothing else moves, so every other
    /// offset stays right. Says whether there were any.
    static func removeGPS(from block: inout [UInt8]) throws(PhotoLocation.CannotRemove) -> Bool {
        // Some writers keep the name of the JPEG segment in front.
        let start = block.starts(with: Array("Exif".utf8)) ? 6 : 0
        guard block.count >= start + 8 else { return false }
        let order: ByteOrder
        switch block[start] {
        case 0x4D: order = .big
        case 0x49: order = .little
        default: return false
        }
        let directory = start + order.number(block, at: start + 4, count: 4)
        // Damaged before any place is found: the photo is read again after the change, that decides.
        guard let entries = try? entries(of: directory, in: block, order) else { return false }
        guard let pointer = entries.first(where: { order.number(block, at: $0, count: 2) == 0x8825 }) else {
            return false
        }
        let gps = start + order.number(block, at: pointer + 8, count: 4)
        let sizes = [1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 6: 1, 7: 1, 8: 2, 9: 4, 10: 8, 11: 4, 12: 8]
        let places = try self.entries(of: gps, in: block, order)
        for entry in places {
            let count = order.number(block, at: entry + 4, count: 4)
            let size = count * (sizes[order.number(block, at: entry + 2, count: 2)] ?? 1)
            guard size > 4 else { continue }
            let value = start + order.number(block, at: entry + 8, count: 4)
            guard value + size <= block.count else { throw PhotoLocation.CannotRemove() }
            for index in value..<value + size { block[index] = 0 }
        }
        for index in gps..<gps + 2 + places.count * 12 { block[index] = 0 }
        // The entries after the pointer, and the offset of the next directory behind them, move over it.
        let end = directory + 2 + entries.count * 12 + 4
        block.replaceSubrange(pointer..<end, with: block[pointer + 12..<end] + [UInt8](repeating: 0, count: 12))
        let count = order.bytes(entries.count - 1)
        block.replaceSubrange(directory..<directory + 2, with: order == .big ? count[2...] : count[..<2])
        return true
    }

    /// Where the entries of the directory at `start` begin.
    private static func entries(
        of start: Int, in block: [UInt8], _ order: ByteOrder
    ) throws(PhotoLocation.CannotRemove) -> [Int] {
        guard start + 2 <= block.count else { throw PhotoLocation.CannotRemove() }
        let count = order.number(block, at: start, count: 2)
        guard start + 2 + count * 12 + 4 <= block.count else { throw PhotoLocation.CannotRemove() }
        return (0..<count).map { start + 2 + $0 * 12 }
    }
}
