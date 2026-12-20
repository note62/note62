import Foundation
import PreviewKit

/// Why a snippet is not applied although it is on (docs/14, "Úryvky CSS"). The text next to its switch says it.
public enum SnippetRejection: Sendable, Equatable {
    /// The file is larger than ``CSSSnippets/maxBytes``.
    case tooLarge
    /// The snippets that are on together would be larger than ``CSSSnippets/maxTotalBytes``; this one is the one
    /// that does not fit (the earlier ones in file name order are applied).
    case totalTooLarge
    /// The text contains `</style`, which could close the element of the page.
    case closesStyle
    /// The file is not UTF-8 text, or it could not be read.
    case unreadable
}

/// A `.css` file of `.note62/snippets/` of the vault.
public struct CSSSnippet: Sendable, Equatable, Identifiable {
    /// The file name with the extension; the identity of the snippet (what the setting stores).
    public var name: String
    /// The text, `nil` when the file was refused (``rejection``).
    public var css: String?
    public var rejection: SnippetRejection?

    public var id: String { name }
}

/// The CSS snippets of a vault: small changes of the preview and the export without a whole theme. They live in
/// `.note62/snippets/`, go after the `preview.css` of the theme and keep the same safety (docs/14): the preview
/// Content-Security-Policy is not touched, the text is limited and injected as text.
public enum CSSSnippets {
    public static let folderName = "snippets"
    /// The most one snippet may have.
    public static let maxBytes = 128 * 1024
    /// The most the snippets that are on may have together (the limit of ``PreviewTheme/maxSnippetCSSBytes``).
    public static let maxTotalBytes = PreviewTheme.maxSnippetCSSBytes

    /// `.note62/snippets` of the vault at `root`.
    public static func folder(in root: URL) -> URL {
        root.appendingPathComponent(".note62", isDirectory: true).appendingPathComponent(folderName, isDirectory: true)
    }

    /// The snippets of the vault in file name order. A missing folder gives none. A folder, a hidden file, a file
    /// of another kind and a symbolic link are skipped (a link could carry a file from outside the vault into an
    /// exported page), as is the folder itself when it is a link.
    public static func discover(in root: URL) -> [CSSSnippet] {
        let folder = folder(in: root)
        guard isDirectory(folder) else { return [] }
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { !$0.hasPrefix(".") && $0.lowercased().hasSuffix(".css") }
            .sorted(by: precedes)
        return names.compactMap { name in
            let file = folder.appendingPathComponent(name)
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
                attributes[.type] as? FileAttributeType == .typeRegular
            else { return nil }
            return read(file, name: name, size: (attributes[.size] as? NSNumber)?.intValue ?? 0)
        }
    }

    /// File name order: case-insensitive, then exact, so the order never depends on the language.
    static func precedes(_ lhs: String, _ rhs: String) -> Bool {
        let (a, b) = (lhs.lowercased(), rhs.lowercased())
        return a == b ? lhs < rhs : a < b
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeDirectory
    }

    private static func read(_ file: URL, name: String, size: Int) -> CSSSnippet {
        // The size is checked before the file is read, so a huge file never gets into memory.
        guard size <= maxBytes else { return CSSSnippet(name: name, css: nil, rejection: .tooLarge) }
        guard let data = try? Data(contentsOf: file) else {
            return CSSSnippet(name: name, css: nil, rejection: .unreadable)
        }
        guard data.count <= maxBytes else { return CSSSnippet(name: name, css: nil, rejection: .tooLarge) }
        guard let text = String(data: data, encoding: .utf8) else {
            return CSSSnippet(name: name, css: nil, rejection: .unreadable)
        }
        guard text.range(of: "</style", options: .caseInsensitive) == nil else {
            return CSSSnippet(name: name, css: nil, rejection: .closesStyle)
        }
        return CSSSnippet(name: name, css: text, rejection: nil)
    }

    /// What a snippet shows in the settings: whether it is on and why it is not applied.
    public struct State: Sendable, Equatable, Identifiable {
        public var snippet: CSSSnippet
        public var isEnabled: Bool
        /// Set only for a snippet that is on; a snippet that is off shows no problem.
        public var rejection: SnippetRejection?
        public var id: String { snippet.name }
    }

    /// The states of `snippets` for the names that are on, and the CSS of the ones that apply, joined in order. The
    /// ones that do not fit in the total limit are refused (`totalTooLarge`), the rest still apply.
    public static func resolve(_ snippets: [CSSSnippet], enabled: Set<String>) -> (states: [State], css: String) {
        var states: [State] = []
        var applied: [String] = []
        var total = 0
        for snippet in snippets {
            let on = enabled.contains(snippet.name)
            var rejection = on ? snippet.rejection : nil
            if on, rejection == nil, let css = snippet.css {
                let size = css.utf8.count + 1
                if total + size > maxTotalBytes {
                    rejection = .totalTooLarge
                } else {
                    total += size
                    applied.append(css)
                }
            }
            states.append(State(snippet: snippet, isEnabled: on, rejection: rejection))
        }
        return (states, applied.joined(separator: "\n"))
    }

    /// Names, sizes and times of the files: it differs when a snippet was added, removed or changed.
    static func signature(in root: URL) -> [String] {
        let folder = folder(in: root)
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        return files.filter { $0.pathExtension.lowercased() == "css" }.map { file in
            let values = try? file.resourceValues(forKeys: Set(keys))
            let time = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
            return "\(file.lastPathComponent)|\(values?.fileSize ?? 0)|\(time)"
        }.sorted()
    }
}
