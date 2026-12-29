import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The place where a photo was taken, in its metadata: the coordinates (GPS in EXIF and XMP) and the names of places
/// (IPTC and XMP). A photo loses it when it is put into the vault (docs/05), everything else stays: the picture is not
/// compressed again, and the date, the orientation, the color profile and the rest of the metadata are kept.
enum PhotoLocation {
    /// The photo has a location that cannot be removed without changing the picture (a format the system cannot
    /// rewrite, damaged metadata).
    struct CannotRemove: Error {}

    /// `data` without the location. What is no picture, and a picture without a location, comes back as it is.
    static func removed(from data: Data) throws(CannotRemove) -> Data {
        guard let source = picture(data) else { return data }
        if CGImageSourceGetType(source) as String? == UTType.png.identifier {
            let cleaned = try PNGLocation.removed(from: data)
            guard !hasLocation(cleaned) else { throw CannotRemove() }
            return cleaned
        }
        guard hasLocation(data) else { return data }
        var cleaned = data
        if hasMetadataLocation(source) {
            cleaned = try rewritten(source)
            // What follows the picture of a JPEG (a video) is copied by the system too; without it nothing is stored.
            let isJPEG = CGImageSourceGetType(source) as String? == UTType.jpeg.identifier
            guard !isJPEG || cleaned.suffix(64) == data.suffix(64) else { throw CannotRemove() }
        }
        cleaned = MotionPhoto.withoutLocation(cleaned)
        // The result is read again: nothing is stored on trust.
        guard let result = picture(cleaned), CGImageSourceGetCount(result) == CGImageSourceGetCount(source),
            !hasLocation(cleaned)
        else { throw CannotRemove() }
        return cleaned
    }

    static func hasLocation(_ data: Data) -> Bool {
        guard let source = picture(data) else { return false }
        return hasMetadataLocation(source) || MotionPhoto.hasLocation(data)
    }

    /// Whether `stored` is `original` put into the vault: the same bytes, or the same picture with the
    /// same properties, only without the location (the order of the rewritten metadata is not always the same, so its
    /// bytes cannot be compared).
    static func isStoredCopy(_ stored: Data, of original: Data) -> Bool {
        if stored == original { return true }
        // Of several pictures only the first would be compared: such a file counts only when its bytes are equal.
        guard picture(original).map(CGImageSourceGetCount) == 1, hasLocation(original),
            let cleaned = try? removed(from: original),
            let first = properties(stored), first == properties(cleaned), let picture = pixels(stored)
        else { return false }
        // A video behind a JPEG is no part of the pixels.
        return picture == pixels(cleaned) && sinceScan(stored) == sinceScan(cleaned)
    }

    // MARK: - Reading

    private static func picture(_ data: Data) -> CGImageSource? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
            let type = (CGImageSourceGetType(source) as String?).flatMap({ UTType($0) }), type.conforms(to: .image)
        else { return nil }
        return source
    }

    /// The orientation, the date and everything else that is kept.
    private static func properties(_ data: Data) -> NSDictionary? {
        picture(data).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) }
    }

    /// The bytes of a JPEG from its compressed picture to the end of the file, with everything that was put behind
    /// it; the system copies them as they are. `nil` for what is no JPEG.
    private static func sinceScan(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.starts(with: [0xFF, 0xD8]) else { return nil }
        var position = 2
        while position + 4 <= bytes.count, bytes[position] == 0xFF, bytes[position + 1] != 0xDA {
            position += 2 + ByteOrder.big.number(bytes, at: position + 2, count: 2)
        }
        return Data(bytes.dropFirst(position))
    }

    private static func pixels(_ data: Data) -> Data? {
        guard let source = picture(data) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)?.dataProvider?.data as Data?
    }

    /// A file may hold several pictures; an animation has one set of metadata for all of its frames.
    private static func hasMetadataLocation(_ source: CGImageSource) -> Bool {
        let isAnimation = CGImageSourceGetType(source) as String? == UTType.gif.identifier
        return (0..<(isAnimation ? 1 : CGImageSourceGetCount(source))).contains { index in
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
            if properties[kCGImagePropertyGPSDictionary] != nil { return true }
            let iptc = properties[kCGImagePropertyIPTCDictionary] as? [CFString: Any] ?? [:]
            if iptcPlaces.contains(where: { iptc[$0] != nil }) { return true }
            return CGImageSourceCopyMetadataAtIndex(source, index, nil).map { !tags(of: $0).isEmpty } ?? false
        }
    }

    private static var iptcPlaces: [CFString] {
        [
            kCGImagePropertyIPTCCity, kCGImagePropertyIPTCSubLocation, kCGImagePropertyIPTCProvinceState,
            kCGImagePropertyIPTCCountryPrimaryLocationCode, kCGImagePropertyIPTCCountryPrimaryLocationName,
            kCGImagePropertyIPTCContentLocationCode, kCGImagePropertyIPTCContentLocationName,
        ]
    }

    /// The names of the XMP properties that say a place, whatever their namespace is.
    private static let placeNames: Set<String> = [
        "City", "State", "Country", "CountryCode", "CountryName", "ProvinceState", "Location", "Sublocation",
        "WorldRegion", "LocationCreated", "LocationShown", "LocationName", "LocationId", "shotLocation",
    ]

    static func isPlace(_ name: String) -> Bool { name.hasPrefix("GPS") || placeNames.contains(name) }

    /// The paths of the properties of `metadata` that say a place.
    static func tags(of metadata: CGImageMetadata) -> [String] {
        var paths: [String] = []
        CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, nil) { path, _ in
            let path = path as String
            if isPlace(String(path.split(separator: ":").last ?? "")) { paths.append(path) }
            return true
        }
        return paths
    }

    /// `metadata` without the place; `nil` when there is none in it.
    static func withoutPlace(_ metadata: CGImageMetadata) -> CGMutableImageMetadata? {
        let paths = tags(of: metadata)
        guard !paths.isEmpty, let copy = CGImageMetadataCreateMutableCopy(metadata) else { return nil }
        for path in paths { CGImageMetadataRemoveTagWithPath(copy, nil, path as CFString) }
        return copy
    }

    // MARK: - Writing

    /// JPEG and HEIC: the system copies the compressed picture as it is and writes only the metadata anew. (Other
    /// formats it can copy keep the old metadata as unused bytes, see `PNGLocation` for PNG.)
    private static func rewritten(_ source: CGImageSource) throws(CannotRemove) -> Data {
        guard let type = CGImageSourceGetType(source),
            [UTType.jpeg, .heic].contains(where: { $0.identifier == type as String }),
            let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
            let cleaned = withoutPlace(metadata) ?? CGImageMetadataCreateMutableCopy(metadata)
        else { throw CannotRemove() }
        let output = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(output, type, CGImageSourceGetCount(source), nil),
            CGImageDestinationCopyImageSource(
                destination, source, [kCGImageDestinationMetadata: cleaned] as CFDictionary, nil)
        else { throw CannotRemove() }
        return output as Data
    }
}

/// The short video some phones put behind the picture of a JPEG has a location of its own (the atom `©xyz`). It
/// becomes free space of the same length, so the video still plays.
enum MotionPhoto {
    static func hasLocation(_ data: Data) -> Bool { !atoms(in: data).isEmpty }

    static func withoutLocation(_ data: Data) -> Data {
        let found = atoms(in: data)
        guard !found.isEmpty else { return data }
        var bytes = [UInt8](data)
        for atom in found {
            bytes.replaceSubrange(atom.lowerBound..<atom.lowerBound + 4, with: Array("free".utf8))
            for index in atom.lowerBound + 4..<atom.upperBound { bytes[index] = 0 }
        }
        return Data(bytes)
    }

    /// The atoms from their name to their end: `size ©xyz length language +12.3456+045.6789/`.
    private static func atoms(in data: Data) -> [Range<Int>] {
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard let base = bytes.baseAddress else { return [] }
            var found: [Range<Int>] = []
            var position = 0
            let name: [UInt8] = [0xA9, 0x78, 0x79, 0x7A]
            while let hit = memmem(base + position, bytes.count - position, name, name.count) {
                let start = base.distance(to: UnsafeRawPointer(hit))
                position = start + name.count
                guard start >= 4, start + 9 <= bytes.count, [0x2B, 0x2D].contains(bytes[start + 8]) else { continue }
                let size = bytes[start - 4..<start].reduce(0) { $0 << 8 | Int($1) }
                guard size > 12, size < 256, start - 4 + size <= bytes.count else { continue }
                found.append(start..<start - 4 + size)
            }
            return found
        }
    }
}
