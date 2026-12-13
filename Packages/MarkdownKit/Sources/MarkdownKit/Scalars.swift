// swiftlint:disable identifier_name
// Index arithmetic over scalar arrays reads best with short names.

import Foundation

typealias Scalars = [Unicode.Scalar]

@inline(__always) func isSpace(_ c: Unicode.Scalar) -> Bool { c == " " || c == "\t" }

/// Where a tag (`#tag`), a date (`@2026-12-11`) or a priority may start inside a line: at the start of its
/// content or after a space or a tab (the parser, `InlineScanner`, and the editor use this one rule).
public enum TriggerBoundary {
    /// Whether a trigger may follow the character `scalar` of the same line.
    @inline(__always) public static func allows(after scalar: Unicode.Scalar) -> Bool { isSpace(scalar) }

    /// The same for a UTF-16 unit (a surrogate is never a space).
    public static func allows(after unit: UInt16) -> Bool {
        Unicode.Scalar(unit).map(allows(after:)) ?? false
    }
}

@inline(__always) func isASCIIDigit(_ c: Unicode.Scalar) -> Bool { c.value >= 48 && c.value <= 57 }

@inline(__always) func isASCIILetter(_ c: Unicode.Scalar) -> Bool {
    (c.value >= 65 && c.value <= 90) || (c.value >= 97 && c.value <= 122)
}

func isASCIIPunctuation(_ c: Unicode.Scalar) -> Bool {
    (c.value >= 33 && c.value <= 47) || (c.value >= 58 && c.value <= 64) || (c.value >= 91 && c.value <= 96)
        || (c.value >= 123 && c.value <= 126)
}

/// Unicode white space (CommonMark flanking rules).
func isUnicodeWhitespace(_ c: Unicode.Scalar) -> Bool {
    c.value < 128 ? (c == " " || (c.value >= 9 && c.value <= 13)) : c.properties.isWhitespace
}

/// Punctuation or symbol (CommonMark flanking rules).
func isPunctuationOrSymbol(_ c: Unicode.Scalar) -> Bool {
    if c.value < 128 { return isASCIIPunctuation(c) }
    switch c.properties.generalCategory {
    case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation,
        .finalPunctuation, .otherPunctuation, .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
        return true
    default: return false
    }
}

/// The UTF-16 offset of each scalar of a `DecodedLine` (and of its end). Most lines have no surrogate pair, so
/// the offset of a scalar is its index and no table is built.
struct ScalarOffsets {
    /// Nil when every scalar is one UTF-16 code unit.
    fileprivate var table: [Int]?

    subscript(index: Int) -> Int { table.map { $0[index] } ?? index }
}

/// A line of text as scalars plus the UTF-16 offset of each scalar (`offsets[scalars.count]` is the length).
/// A lone surrogate (not possible in a valid `String`, but possible after cutting `NSRange`s) becomes U+FFFD
/// of the same UTF-16 length, so the offsets stay exact.
struct DecodedLine {
    var scalars = Scalars()
    var offsets: ScalarOffsets

    init(_ units: ArraySlice<UInt16>) {
        var table: [Int]?
        var position = 0
        let end = units.endIndex
        scalars = Scalars(unsafeUninitializedCapacity: units.count) { buffer, count in
            var index = units.startIndex
            var o = 0
            while index < end {
                let unit = units[index]
                var length = 1
                var value = UInt32(unit)
                if unit >= 0xD800 && unit <= 0xDFFF {
                    let following: UInt16 = index + 1 < end ? units[index + 1] : 0
                    if unit < 0xDC00 && following >= 0xDC00 && following <= 0xDFFF {
                        value = 0x10000 + ((UInt32(unit) - 0xD800) << 10) + (UInt32(following) - 0xDC00)
                        length = 2
                        if table == nil { table = Array(0...o) }
                    } else {
                        value = 0xFFFD
                    }
                }
                // `table` holds the offsets of the scalars before this one and, as its last element, this one's.
                if table != nil { table?.append(position + length) }
                buffer[o] = Unicode.Scalar(value) ?? "\u{FFFD}"
                o += 1
                index += length
                position += length
            }
            count = o
        }
        offsets = ScalarOffsets(table: table)
    }
}

/// The UTF-16 code units of `text`. The same as `Array(text.utf16)`, which walks a non-ASCII string one unit at a
/// time through the UTF-16 view; this reads the contiguous UTF-8 bytes instead (about as fast as a copy for ASCII).
func utf16Units(of text: String) -> [UInt16] {
    var text = text
    return text.withUTF8 { (bytes: UnsafeBufferPointer<UInt8>) -> [UInt16] in
        // A scalar takes at least as many UTF-8 bytes as UTF-16 units, so the byte count is enough room.
        [UInt16](unsafeUninitializedCapacity: bytes.count) { buffer, count in
            count = transcode(bytes, into: &buffer)
        }
    }
}

/// Writes the UTF-16 code units of the UTF-8 `bytes` into `buffer` and returns how many there are. The steps are
/// spelled out one operation at a time: one long expression of shifts and masks is slow to type-check.
private func transcode(
    _ bytes: UnsafeBufferPointer<UInt8>, into buffer: inout UnsafeMutableBufferPointer<UInt16>
) -> Int {
    let n = bytes.count
    var i = 0
    var o = 0
    while i < n {
        let b0 = UInt32(bytes[i])
        if b0 < 0x80 {
            buffer[o] = UInt16(b0)
            i += 1
        } else if b0 < 0xE0, i + 1 < n {
            let high: UInt32 = (b0 & 0x1F) << 6
            let low: UInt32 = UInt32(bytes[i + 1]) & 0x3F
            buffer[o] = UInt16(high | low)
            i += 2
        } else if b0 < 0xF0, i + 2 < n {
            let high: UInt32 = (b0 & 0x0F) << 12
            let middle: UInt32 = (UInt32(bytes[i + 1]) & 0x3F) << 6
            let low: UInt32 = UInt32(bytes[i + 2]) & 0x3F
            buffer[o] = UInt16(high | middle | low)
            i += 3
        } else if i + 3 < n {
            let first: UInt32 = (b0 & 0x07) << 18
            let second: UInt32 = (UInt32(bytes[i + 1]) & 0x3F) << 12
            let third: UInt32 = (UInt32(bytes[i + 2]) & 0x3F) << 6
            let fourth: UInt32 = UInt32(bytes[i + 3]) & 0x3F
            let offset: UInt32 = (first | second | third | fourth) - 0x10000
            buffer[o] = UInt16(0xD800 + (offset >> 10))
            o += 1
            buffer[o] = UInt16(0xDC00 + (offset & 0x3FF))
            i += 4
        } else {
            // Not reachable for a valid `String`; keep the length honest anyway.
            buffer[o] = 0xFFFD
            i += 1
        }
        o += 1
    }
    return o
}

// swiftlint:enable identifier_name
