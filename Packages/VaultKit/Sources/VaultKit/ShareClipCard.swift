import Foundation

/// A contact card that came with a shared address, as from a map: the address is what was shared (docs/10).
enum ShareClipCard {
    static let extensions: Set<String> = ["vcf", "vcard"]
    /// A bigger card has a picture or many contacts in it, so it is never read, only kept.
    static let readLimit = 64 * 1024

    /// Whether `card` says nothing besides `address` and `names` (what the note holds anyway). Anything that is not
    /// understood counts as more: a card is dropped only when nothing is lost.
    static func holdsOnly(address: URL, names: [String], card: Data) -> Bool {
        guard card.count <= readLimit, let text = String(data: card, encoding: .utf8) else { return false }
        var lines: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            // A line that starts with a space goes on with the one before it.
            if let first = line.first, first == " " || first == "\t", !lines.isEmpty {
                lines[lines.count - 1] += line.dropFirst()
            } else if !line.allSatisfy(\.isWhitespace) {
                lines.append(String(line))
            }
        }
        guard lines.first?.uppercased().hasPrefix("BEGIN:VCARD") == true else { return false }
        let known = Set((names + [address.absoluteString, address.host() ?? ""]).map(words))
        return lines.allSatisfy { line in
            guard let colon = line.firstIndex(of: ":") else { return false }
            let value = String(line[line.index(after: colon)...])
            // `item1.URL;type=pref` is a URL.
            let property = line[..<colon].prefix { $0 != ";" }.split(separator: ".").last.map { $0.uppercased() }
            switch property {
            case "BEGIN", "END", "VERSION", "PRODID", "REV", "UID", "X-ABLABEL": return true
            case "URL": return isSame(plain(value), address)
            case "N", "FN", "ORG":
                let name = words(plain(value).replacingOccurrences(of: ";", with: " "))
                return name.isEmpty || known.contains(name)
            default: return value.allSatisfy { $0 == ";" || $0.isWhitespace }
            }
        }
    }

    /// The value without the backslashes of the format.
    private static func plain(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "").trimmingCharacters(in: .whitespaces)
    }

    /// The words in any order: a card has the family name first.
    private static func words(_ name: String) -> [String] {
        name.lowercased().split(whereSeparator: \.isWhitespace).map(String.init).sorted()
    }

    private static func isSame(_ value: String, _ address: URL) -> Bool {
        /// Only the slash right after the host means nothing.
        func key(_ text: String) -> String {
            guard var parts = URLComponents(string: text), parts.host != nil, parts.percentEncodedPath.isEmpty else {
                return text
            }
            parts.percentEncodedPath = "/"
            return parts.string ?? text
        }
        return key(value) == key(address.absoluteString)
    }
}

extension ShareClipFile {
    /// A contact card.
    public var isCard: Bool { ShareClipCard.extensions.contains((path as NSString).pathExtension.lowercased()) }
}

extension ShareStaging {
    /// Drops the contact cards that say nothing besides `address` and `names`.
    public mutating func dropCards(of address: URL, names: [String]) {
        let directory = directory
        drop { file in
            let url = directory.appending(path: file.path)
            guard file.isCard, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                size <= ShareClipCard.readLimit, let card = try? Data(contentsOf: url)
            else { return false }
            return ShareClipCard.holdsOnly(address: address, names: names, card: card)
        }
    }
}
