import Foundation

/// The link `note62://open?vault=<name>&path=<path>` that opens a note from outside the app (docs/10): from an
/// event in Calendar, a reminder or another app.
///
/// Parsing is a pure function and decides only what the text says: which vault name and which path. Whether that
/// vault is known and the note exists is decided by the app. The path is accepted only when it is a relative path
/// that stays below the root of the vault: no `..`, no absolute path, no empty or backslash components.
public struct NoteLink: Equatable, Sendable {
    /// The name of the vault as written (not folded).
    public let vault: String
    /// The path of the note from the root of the vault, `/`-separated, in NFC.
    public let path: String

    /// The scheme of the link. The preview of the app uses the same scheme inside its web view (`app` and
    /// `vault` hosts); those are never an open request.
    public static let scheme = "note62"
    /// The only host the app acts on.
    public static let openHost = "open"

    public init?(vault: String, path: String) {
        guard let vault = Self.cleanedVault(vault), let path = Self.cleanedPath(path) else { return nil }
        self.vault = vault
        self.path = path
    }

    /// The link of a URL, or `nil` when it is not a valid open link. Anything but the host `open` is refused, as are
    /// a user, a password, a port, a path after the host and a missing or empty `vault` or `path`. Other query
    /// items are ignored; a repeated `vault` or `path` makes the link ambiguous and is refused.
    public init?(url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            parts.scheme?.lowercased() == Self.scheme, parts.host?.lowercased() == Self.openHost,
            parts.user == nil, parts.password == nil, parts.port == nil,
            parts.percentEncodedPath.isEmpty || parts.percentEncodedPath == "/",
            let query = parts.percentEncodedQuery
        else { return nil }
        var vault: String?
        var path: String?
        for item in query.split(separator: "&", omittingEmptySubsequences: true) {
            let pair = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let key = pair.first else { continue }
            let value = pair.count == 2 ? String(pair[1]) : ""
            switch key {
            case "vault":
                guard vault == nil, let decoded = value.removingPercentEncoding else { return nil }
                vault = decoded
            case "path":
                guard path == nil, let decoded = value.removingPercentEncoding else { return nil }
                path = decoded
            default: continue
            }
        }
        guard let vault, let path else { return nil }
        self.init(vault: vault, path: path)
    }

    /// The text of the link, percent-encoded (everything but unreserved characters and `/` in the path).
    public var urlString: String {
        "\(Self.scheme)://\(Self.openHost)?vault=\(Self.encode(vault, keepingSlash: false))"
            + "&path=\(Self.encode(path, keepingSlash: true))"
    }

    /// Whether `name` is the name of this link's vault: compared as NFC, ignoring letter case.
    public func names(vault name: String) -> Bool {
        VaultPath.folded(name) == VaultPath.folded(vault)
    }

    // MARK: Validation

    private static func cleanedVault(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !hasControl(trimmed) else { return nil }
        return trimmed.precomposedStringWithCanonicalMapping
    }

    private static func cleanedPath(_ raw: String) -> String? {
        guard !raw.isEmpty, !hasControl(raw), !raw.unicodeScalars.contains("\\"), !raw.hasPrefix("/") else {
            return nil
        }
        // One trailing slash is not a note; empty components (`a//b`) and dot components are refused.
        let parts = VaultPath.split(raw, keepingEmpty: true)
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        return parts.joined(separator: "/").precomposedStringWithCanonicalMapping
    }

    private static func hasControl(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }

    private static func encode(_ text: String, keepingSlash: Bool) -> String {
        var allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        if keepingSlash { allowed.insert("/") }
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }
}
