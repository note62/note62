import EditorKit
import Foundation
import LockKit
import VaultKit

/// What an attachment is, by its extension. Images and PDFs have a preview in the app, everything else is
/// opened by the system.
public enum AttachmentKind: Sendable, Equatable {
    case image
    case pdf
    case other

    static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tif", "tiff", "bmp", "svg",
    ]

    public init(fileName: String) {
        // A protected attachment (`photo.jpg.n62lock`) is what its plain name says.
        let name = LockedAttachment.plainName(of: fileName) ?? fileName
        switch (name as NSString).pathExtension.lowercased() {
        case "pdf": self = .pdf
        case let ext where Self.imageExtensions.contains(ext): self = .image
        default: self = .other
        }
    }

    /// True when the app shows the file itself (Quick Look) instead of handing it to another app.
    public var hasPreview: Bool { self != .other }
}

/// How the link to a new attachment is written (a setting of the vault; docs/03).
public enum AttachmentLinkStyle: String, Sendable, Equatable, CaseIterable {
    /// `![[name.png]]`: by name, valid wherever the file is moved to (docs/05).
    case wikilink
    /// `![](attachments/name.png)` for images, `[name.pdf](attachments/name.pdf)` for other files: relative to
    /// the note, so other Markdown tools show it too.
    case markdown
}

/// Names of new attachments (docs/05): `<base>-YYYY-MM-DD-HHMM.<extension>`, unique in the whole vault.
public enum AttachmentNaming {
    /// Name of the folder next to a note that holds its attachments.
    public static let folderName = "attachments"

    /// Characters that break links or are not allowed on other systems.
    private static let forbidden = CharacterSet(charactersIn: "[]#^|\\/:*?\"<>").union(.controlCharacters)

    /// `name` without the characters that do not belong in a link or a file name; no leading dots (a hidden
    /// file would be invisible to the vault) and no outer white space. `fallback` when nothing is left.
    public static func sanitized(_ name: String, fallback: String = "Attachment") -> String {
        var text = String(String.UnicodeScalarView(name.unicodeScalars.filter { !forbidden.contains($0) }))
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasPrefix(".") { text.removeFirst() }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? fallback : text
    }

    /// `YYYY-MM-DD-HHMM` in the time zone of `calendar` (the Gregorian calendar of the user, whatever calendar
    /// dates are shown in).
    public static func stamp(_ date: Date, calendar: Calendar = .gregorianLocal) -> String {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        func two(_ value: Int?) -> String { String(format: "%02d", value ?? 0) }
        return String(format: "%04d", parts.year ?? 0) + "-" + two(parts.month) + "-" + two(parts.day) + "-"
            + two(parts.hour) + two(parts.minute)
    }

    /// The first free name for a new attachment. `isTaken` is asked with the folded name (see
    /// ``VaultPath/folded(_:)``); on a collision `-2`, `-3`, ... is added before the extension.
    public static func uniqueName(
        base: String, fileExtension: String, date: Date, calendar: Calendar = .gregorianLocal,
        isTaken: (String) -> Bool
    ) -> String {
        let stem = sanitized(base) + "-" + stamp(date, calendar: calendar)
        return firstFree(stem: stem, fileExtension: fileExtension, isTaken: isTaken)
    }

    /// The first free `stem.ext`, then `stem-2.ext`, `stem-3.ext`, ...
    public static func firstFree(stem: String, fileExtension: String, isTaken: (String) -> Bool) -> String {
        let suffix = fileExtension.isEmpty ? "" : "." + fileExtension
        var counter = 1
        while true {
            let candidate = (counter == 1 ? stem : "\(stem)-\(counter)") + suffix
            if !isTaken(VaultPath.folded(candidate)) { return candidate }
            counter += 1
        }
    }

    /// The extension for a stored file: lower case, only letters and digits (the rest is dropped).
    public static func cleanExtension(_ text: String) -> String {
        String(
            String.UnicodeScalarView(
                text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
    }
}

/// How a file chosen by the command "Attachment…" is put into the note (docs/03): shown in the page (`![[…]]`) or
/// as a link (`[[…]]`). Only images and PDFs can be shown; every other file is a link whatever the choice.
public enum AttachmentInsertMode: String, Sendable, Equatable {
    case embed
    case link

    /// The key of the choice that is the default next time.
    static let defaultsKey = "attachmentInsertMode"

    /// The choice the user made last time (shown in the page at first).
    public static func remembered(in defaults: UserDefaults = .standard) -> AttachmentInsertMode {
        defaults.string(forKey: defaultsKey).flatMap(AttachmentInsertMode.init(rawValue:)) ?? .embed
    }

    public func remember(in defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }

    /// Whether the choice matters for the files: at least one is an image or a PDF. For other files the command
    /// does not ask.
    public static func isOffered(forFileNames names: [String]) -> Bool {
        names.contains { AttachmentKind(fileName: $0).hasPreview }
    }
}

/// What the command "Attachment…" does with images and PDFs (Settings › Attachments, #908): asks every time (the
/// default; the last answer is the default button), or always shows them in the page, or always links them.
public enum AttachmentInsertPreference: String, Sendable, Equatable, CaseIterable {
    case ask
    case embed
    case link

    /// The key of the setting.
    public static let defaultsKey = "attachmentInsertPreference"

    public static func current(in defaults: UserDefaults = .standard) -> AttachmentInsertPreference {
        defaults.string(forKey: defaultsKey).flatMap(AttachmentInsertPreference.init(rawValue:)) ?? .ask
    }

    /// What to do for the picked files: no mode is asked for when no file is an image or a PDF (they are linked)
    /// or when the setting already says how.
    public enum Decision: Equatable, Sendable {
        case use(AttachmentInsertMode)
        case ask
    }

    public func decision(forFileNames names: [String]) -> Decision {
        guard AttachmentInsertMode.isOffered(forFileNames: names) else { return .use(.link) }
        switch self {
        case .ask: return .ask
        case .embed: return .use(.embed)
        case .link: return .use(.link)
        }
    }
}

/// The text that links a stored attachment from a note.
public enum AttachmentLink {
    /// The link the command "Attachment…" writes: a file that has a preview (image, PDF) is shown in the page or
    /// linked as `mode` says; any other file is only linked (`[[name]]`, `[name](path)`).
    public static func text(
        for path: String, from note: String, style: AttachmentLinkStyle, mode: AttachmentInsertMode
    ) -> String {
        let name = VaultPath.name(of: path)
        let kind = AttachmentKind(fileName: name)
        if mode == .embed, kind.hasPreview { return text(for: path, from: note, style: style) }
        switch style {
        case .wikilink: return "[[\(name)]]"
        case .markdown:
            let target = relativePath(from: note, to: path)
                .split(separator: "/", omittingEmptySubsequences: false)
                .map { encodedSegment(String($0)) }
                .joined(separator: "/")
            return "[\(name)](\(target))"
        }
    }

    /// - Parameters:
    ///   - path: vault path of the attachment.
    ///   - note: vault path of the note the link is written in.
    public static func text(for path: String, from note: String, style: AttachmentLinkStyle) -> String {
        let name = VaultPath.name(of: path)
        switch style {
        case .wikilink:
            return "![[\(name)]]"
        case .markdown:
            let target = relativePath(from: note, to: path)
                .split(separator: "/", omittingEmptySubsequences: false)
                .map { $0.addingPercentEncoding(withAllowedCharacters: segmentAllowed) ?? String($0) }
                .joined(separator: "/")
            return AttachmentKind(fileName: name) == .image ? "![](\(target))" : "[\(name)](\(target))"
        }
    }

    /// One path segment of a Markdown link, percent-encoded (`a b.png` is `a%20b.png`).
    static func encodedSegment(_ name: String) -> String {
        name.addingPercentEncoding(withAllowedCharacters: segmentAllowed) ?? name
    }

    private static let segmentAllowed: CharacterSet = {
        var set = CharacterSet.urlPathAllowed
        // `/` separates segments; the parentheses end a Markdown link destination (`scan)-2.png` would end it early).
        // `&` starts a character reference (`&amp;` in a name would be read as `&`). The quotes end an HTML attribute
        // or a `url('…')` the name is written into, so a name never carries them raw, whatever the context.
        set.remove(charactersIn: "/()&'\"`<>\\")
        return set
    }()

    /// Path of `target` relative to the folder of `note` (`attachments/a.png`, `../attachments/a.png`).
    static func relativePath(from note: String, to target: String) -> String {
        let from = Array(VaultPath.components(note).dropLast())
        let to = VaultPath.components(target)
        let same = { (index: Int) in VaultPath.normalized(from[index]) == VaultPath.normalized(to[index]) }
        var common = 0
        while common < min(from.count, to.count - 1), same(common) { common += 1 }
        let up = Array(repeating: "..", count: from.count - common)
        return (up + to[common...]).joined(separator: "/")
    }
}
