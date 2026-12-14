import Foundation

// Minimal RFC 5545 text writer: content lines, escaping, line folding. No dependency on Foundation's date
// formatters, so the bytes are the same on every platform.

/// Collects content lines and renders them folded and joined with CRLF.
struct ICalWriter {
    private(set) var lines: [String] = []

    /// Adds `NAME;PARAM=value:value`. `value` must already be escaped for its type (see `ICalWriter.escapeText`).
    mutating func add(_ name: String, parameters: [(String, String)] = [], _ value: String) {
        var line = name
        for (key, parameter) in parameters { line += ";\(key)=\(parameter)" }
        lines.append(line + ":" + value)
    }

    mutating func begin(_ component: String) { lines.append("BEGIN:\(component)") }
    mutating func end(_ component: String) { lines.append("END:\(component)") }

    /// The whole document: every line folded, each ended by CRLF (also the last one).
    func render() -> String {
        var output = ""
        for line in lines {
            output += ICalWriter.fold(line)
            output += "\r\n"
        }
        return output
    }

    // MARK: Escaping

    /// Escapes a TEXT value: backslash, semicolon, comma and line breaks (`\n`). Other control characters
    /// (except tab) are dropped because they are not allowed in a content line.
    static func escapeText(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        let scalars = Array(text.unicodeScalars)
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            switch scalar {
            case "\\", ";", ",":
                result.append("\\")
                result.append(scalar)
            case "\n":
                result.append(contentsOf: "\\n".unicodeScalars)
            case "\r":
                result.append(contentsOf: "\\n".unicodeScalars)
                if index + 1 < scalars.count, scalars[index + 1] == "\n" { index += 1 }
            default:
                if scalar == "\t" || (scalar.value >= 0x20 && scalar.value != 0x7F) { result.append(scalar) }
            }
            index += 1
        }
        return String(result)
    }

    /// Percent-encodes UTF-8 bytes except unreserved characters and, with `keepingSlash`, `/`; for the parts of a
    /// `note62://` link (the path keeps its slashes, the name of the vault does not).
    static func percentEncode(_ text: String, keepingSlash: Bool = true) -> String {
        let hex = Array("0123456789ABCDEF")
        var result = ""
        for byte in text.utf8 {
            let unreserved =
                (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
                || byte == 0x2D || byte == 0x2E || byte == 0x5F || byte == 0x7E || (keepingSlash && byte == 0x2F)
            if unreserved {
                result.unicodeScalars.append(Unicode.Scalar(byte))
            } else {
                result.append("%")
                result.append(hex[Int(byte >> 4)])
                result.append(hex[Int(byte & 0x0F)])
            }
        }
        return result
    }

    // MARK: Folding

    /// Maximum length of a physical line in octets, without the CRLF.
    static let maxOctets = 75

    /// Folds a content line so no physical line is longer than 75 octets (continuation lines start with one
    /// space, which counts). Breaks only between Unicode scalars, never inside a UTF-8 sequence. A line that
    /// fits is returned unchanged.
    static func fold(_ line: String) -> String {
        guard line.utf8.count > maxOctets else { return line }
        var result = ""
        var used = 0
        for scalar in line.unicodeScalars {
            let width = UTF8.width(scalar)
            if used + width > maxOctets {
                result += "\r\n "
                used = 1
            }
            result.unicodeScalars.append(scalar)
            used += width
        }
        return result
    }
}
