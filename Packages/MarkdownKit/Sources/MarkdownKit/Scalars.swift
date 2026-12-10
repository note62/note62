// swiftlint:disable identifier_name
// Index arithmetic over scalar arrays reads best with short names.

import Foundation

typealias Scalars = [Unicode.Scalar]

@inline(__always) func isSpace(_ c: Unicode.Scalar) -> Bool { c == " " || c == "\t" }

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

/// A line of text as scalars plus the UTF-16 offset of each scalar (`offsets.count == scalars.count + 1`).
/// A lone surrogate (not possible in a valid `String`, but possible after cutting `NSRange`s) becomes U+FFFD
/// of the same UTF-16 length, so the offsets stay exact.
struct DecodedLine {
    var scalars = Scalars()
    var offsets = [Int]()

    init(_ units: ArraySlice<UInt16>) {
        scalars.reserveCapacity(units.count)
        offsets.reserveCapacity(units.count + 1)
        var position = 0
        var index = units.startIndex
        while index < units.endIndex {
            let unit = units[index]
            let following: UInt16 = index + 1 < units.endIndex ? units[index + 1] : 0
            offsets.append(position)
            var length = 1
            var value = UInt32(unit)
            if unit >= 0xD800 && unit <= 0xDFFF {
                if unit < 0xDC00 && following >= 0xDC00 && following <= 0xDFFF {
                    value = 0x10000 + ((UInt32(unit) - 0xD800) << 10) + (UInt32(following) - 0xDC00)
                    length = 2
                } else {
                    value = 0xFFFD
                }
            }
            scalars.append(Unicode.Scalar(value) ?? "\u{FFFD}")
            index += length
            position += length
        }
        offsets.append(position)
    }
}

// swiftlint:enable identifier_name
