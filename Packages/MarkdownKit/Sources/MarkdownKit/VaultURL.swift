import Foundation

/// A destination in the scheme of the preview (`note62://vault/attachments/photo.png`). The renderer keeps such a
/// destination as it is and the preview serves the file of the vault it names (`PreviewSchemeHandler`), so a note
/// that writes one shows that file just like a relative path does.
public enum VaultURL {
    public struct Parts: Sendable, Equatable {
        /// The scheme and the authority as written (`note62://vault`).
        public var prefix: String
        /// The vault path the URL names: percent-decoded, without `.` and `..` (which cannot leave the root: they
        /// stop there, as in a browser), never starting with `/`.
        public var path: String
        /// The query and the fragment as written, with their first character (`?x`, `#page=2`), or empty.
        public var suffix: String
    }

    /// The parts of `destination` when it names a file of the vault, `nil` for anything else (another scheme or
    /// host, no path, a path the preview refuses: a backslash or a NUL character). The scheme and the host are read
    /// without regard to case, a user name and a port in the authority are ignored: reading more than the preview
    /// serves only protects more.
    public static func parts(of destination: String) -> Parts? {
        let scheme = "note62://"
        guard destination.count > scheme.count, destination.lowercased().hasPrefix(scheme) else { return nil }
        let rest = destination.dropFirst(scheme.count)
        let authorityEnd = rest.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? rest.endIndex
        var host = rest[..<authorityEnd]
        if let at = host.lastIndex(of: "@") { host = host[host.index(after: at)...] }
        if let colon = host.lastIndex(of: ":"), host[host.index(after: colon)...].allSatisfy(\.isASCIIDigit) {
            host = host[..<colon]
        }
        guard host.lowercased() == "vault" else { return nil }
        let tail = rest[authorityEnd...]
        let pathEnd = tail.firstIndex { $0 == "?" || $0 == "#" } ?? tail.endIndex
        let raw = String(tail[..<pathEnd])
        let decoded = raw.removingPercentEncoding ?? raw
        guard !decoded.contains("\u{0}"), !decoded.contains("\\") else { return nil }
        var segments: [Substring] = []
        for segment in decoded.split(separator: "/", omittingEmptySubsequences: true) {
            switch segment {
            case ".": continue
            case "..": _ = segments.popLast()
            default: segments.append(segment)
            }
        }
        guard !segments.isEmpty else { return nil }
        let prefix = String(destination.prefix(scheme.count)) + rest[..<authorityEnd]
        return Parts(prefix: prefix, path: segments.joined(separator: "/"), suffix: String(tail[pathEnd...]))
    }
}

extension VaultURL {
    /// `text` as an HTML parser reads the value of an attribute: the character references (`&amp;`, `&#38;`,
    /// `&#x26;`, any name of the table of the renderer) are decoded, and so are the four that HTML also accepts
    /// without the `;` (`&amp`, `&lt`, `&gt`, `&quot`). Backslashes are not escapes there. A reference that is not
    /// valid stays as written.
    public static func decodingHTMLReferences(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)[...]
        var result = String.UnicodeScalarView()
        var i = scalars.startIndex
        while i < scalars.endIndex {
            if scalars[i] == "&" {
                if let reference = LinkParsing.characterReference(in: scalars, at: i) {
                    result.append(contentsOf: reference.text.unicodeScalars)
                    i = reference.end
                    continue
                }
                if let legacy = legacyReference(in: scalars, at: i) {
                    result.append(legacy.scalar)
                    i += legacy.length
                    continue
                }
            }
            result.append(scalars[i])
            i += 1
        }
        return String(result)
    }

    private static func legacyReference(
        in scalars: ArraySlice<Unicode.Scalar>, at start: Int
    ) -> (scalar: Unicode.Scalar, length: Int)? {
        let names: [(String, Unicode.Scalar)] = [("amp", "&"), ("lt", "<"), ("gt", ">"), ("quot", "\"")]
        for (name, scalar) in names {
            let end = start + 1 + name.unicodeScalars.count
            guard end <= scalars.endIndex, Array(scalars[(start + 1)..<end]).elementsEqual(name.unicodeScalars)
            else { continue }
            // In an attribute a name that goes on with a letter, a digit or `=` is not a reference (`&ampx`).
            if end < scalars.endIndex, scalars[end].properties.isAlphabetic || scalars[end] == "=" { return nil }
            if end < scalars.endIndex, ("0"..."9").contains(scalars[end]) { return nil }
            return (scalar, end - start)
        }
        return nil
    }
}

extension Character {
    fileprivate var isASCIIDigit: Bool { isASCII && isNumber }
}
