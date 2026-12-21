import Foundation

/// The link `note62://open?id=<uuid>&path=<path>` that opens a note from outside the app (docs/10): from an event in
/// Calendar, a reminder or another app. The vault ID names the vault; a link without one is not valid (#1026).
///
/// Parsing is a pure function and decides only what the text says: which vault ID and which path. Whether that vault
/// is known and the note exists is decided by the app. The path is accepted only when it is a relative path that
/// stays below the root of the vault: no `..`, no absolute path, no empty or backslash components.
public struct NoteLink: Equatable, Sendable {
    /// The `vaultID` of the vault. Read case-insensitively.
    public let vaultID: UUID
    /// The path of the note from the root of the vault, `/`-separated, in NFC.
    public let path: String

    /// The scheme of the link. The preview of the app uses the same scheme inside its web view (`app` and
    /// `vault` hosts); those are never an open request.
    public static let scheme = "note62"
    /// The only host the app acts on.
    public static let openHost = "open"

    public init?(vaultID: UUID, path: String) {
        guard let path = Self.cleanedPath(path) else { return nil }
        self.vaultID = vaultID
        self.path = path
    }

    /// The link of a URL, or `nil` when it is not a valid open link. Anything but the host `open` is refused, as are
    /// a user, a password, a port, a path after the host and a missing, empty or malformed `id` or `path`. Other
    /// query items are ignored; a repeated `id` or `path` makes the link ambiguous and is refused.
    public init?(url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            parts.scheme?.lowercased() == Self.scheme, parts.host?.lowercased() == Self.openHost,
            parts.user == nil, parts.password == nil, parts.port == nil,
            parts.percentEncodedPath.isEmpty || parts.percentEncodedPath == "/",
            let query = parts.percentEncodedQuery
        else { return nil }
        var path: String?
        var vaultID: UUID?
        for item in query.split(separator: "&", omittingEmptySubsequences: true) {
            let pair = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let key = pair.first else { continue }
            let value = pair.count == 2 ? String(pair[1]) : ""
            switch key {
            case "id":
                // A repeated or malformed ID makes the link ambiguous; UUID(uuidString:) is case-insensitive.
                guard vaultID == nil, let decoded = value.removingPercentEncoding,
                    let id = UUID(uuidString: decoded)
                else { return nil }
                vaultID = id
            case "path":
                guard path == nil, let decoded = value.removingPercentEncoding else { return nil }
                path = decoded
            default: continue
            }
        }
        guard let vaultID, let path else { return nil }
        self.init(vaultID: vaultID, path: path)
    }

    /// The text of the link, percent-encoded (everything but unreserved characters and `/` in the path).
    public var urlString: String {
        "\(Self.scheme)://\(Self.openHost)?id=\(vaultID.uuidString.lowercased())&path=\(Self.encode(path))"
    }

    // MARK: Validation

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

    private static func encode(_ text: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }
}
