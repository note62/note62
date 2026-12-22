import Foundation

/// The link `note62://open?vault=<uuid>&note=<note id>` that opens a note from outside the app (docs/10): from an
/// event in Calendar, a reminder or another app. The vault ID names the vault (#1026); the note is named by its stable
/// ID, the `id` key of its frontmatter (docs/02, #1030), so the link survives a rename or a move.
///
/// Parsing is a pure function and decides only what the text says: which vault ID and which note ID. Whether that
/// vault is known and has a note with the ID is decided by the app. There is no other form of the link: one that
/// names a path is not valid.
public struct NoteLink: Equatable, Sendable {
    /// The `vaultID` of the vault. Read case-insensitively.
    public let vaultID: UUID
    /// The stable ID of the note as written in its `id` key: any text of one line, compared exactly.
    public let noteID: String

    /// The scheme of the link. The preview of the app uses the same scheme inside its web view (`app` and
    /// `vault` hosts); those are never an open request.
    public static let scheme = "note62"
    /// The only host the app acts on.
    public static let openHost = "open"

    /// The link of a note, or nil for an ID that no note can have (empty, more lines, control characters).
    public init?(vaultID: UUID, noteID: String) {
        guard !noteID.isEmpty, !noteID.unicodeScalars.contains(where: Self.isControl) else { return nil }
        self.vaultID = vaultID
        self.noteID = noteID
    }

    /// The link of a URL, or `nil` when it is not a valid open link. Anything but the host `open` is refused, as are
    /// a user, a password, a port, a path after the host and a missing, empty or malformed `vault` or `note`. Other
    /// query items are ignored; a repeated `vault` or `note` makes the link ambiguous and is refused.
    public init?(url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            parts.scheme?.lowercased() == Self.scheme, parts.host?.lowercased() == Self.openHost,
            parts.user == nil, parts.password == nil, parts.port == nil,
            parts.percentEncodedPath.isEmpty || parts.percentEncodedPath == "/",
            let query = parts.percentEncodedQuery
        else { return nil }
        var noteID: String?
        var vaultID: UUID?
        for item in query.split(separator: "&", omittingEmptySubsequences: true) {
            let pair = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let key = pair.first else { continue }
            let value = pair.count == 2 ? String(pair[1]) : ""
            switch key {
            case "vault":
                // A repeated or malformed ID makes the link ambiguous; UUID(uuidString:) is case-insensitive.
                guard vaultID == nil, let decoded = value.removingPercentEncoding,
                    let id = UUID(uuidString: decoded)
                else { return nil }
                vaultID = id
            case "note":
                guard noteID == nil, let decoded = value.removingPercentEncoding else { return nil }
                noteID = decoded
            default: continue
            }
        }
        guard let vaultID, let noteID else { return nil }
        self.init(vaultID: vaultID, noteID: noteID)
    }

    /// The text of the link, percent-encoded (everything but unreserved characters in the note ID).
    public var urlString: String {
        "\(Self.scheme)://\(Self.openHost)?vault=\(vaultID.uuidString.lowercased())&note=\(Self.encode(noteID))"
    }

    private static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        let category = scalar.properties.generalCategory
        return scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value) || category == .lineSeparator
            || category == .paragraphSeparator
    }

    /// Percent-encodes everything but the unreserved characters of RFC 3986, so the ID reads back exactly.
    public static func encode(_ text: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }
}
