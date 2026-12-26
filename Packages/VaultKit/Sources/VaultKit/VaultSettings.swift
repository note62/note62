import Foundation

/// The result of reading `settings.json`, see ``VaultSettings/readFile(of:)``.
public enum VaultSettingsFile: Equatable, Sendable {
    /// There is no file: the defaults and no extra ignore rules.
    case missing
    /// A cloud provider has not downloaded it.
    case notDownloaded
    /// It is there and cannot be read: no permission, a link or something else in its place, an I/O error.
    case unreadable
    /// It was read, but it is not a JSON object or its `ignore` is not a list of texts; with the other settings that
    /// could be taken from it.
    case damaged(VaultSettings)
    case read(VaultSettings, ignore: [String])
}

/// The settings of a vault that daily notes and templates need (`.note62/settings.json`, docs/01 and docs/03).
/// Unknown keys are ignored and a missing or broken file gives the defaults, so a vault always opens.
public struct VaultSettings: Equatable, Sendable {
    public static let defaultDailyFolder = "Journal"
    public static let defaultDailyFormat = "YYYY-MM-DD"
    public static let defaultTemplatesFolder = "Templates"

    /// Folder of the daily notes.
    public var dailyFolder: String
    /// Name of a daily note without the extension, see ``NoteDates/format(_:date:calendar:)``. May contain
    /// `/` to sort the notes into folders (`YYYY/YYYY-MM-DD`).
    public var dailyFormat: String
    /// Template of a new daily note: a vault path or the name of a template. `nil` writes a heading with the date.
    public var dailyTemplate: String?
    /// Folder with the templates.
    public var templatesFolder: String
    /// True when `settings.json` names a daily folder of its own (the folder is then adopted as the journal role).
    public private(set) var dailyFolderWasSet = false

    /// Equal when the values that matter are: where the folder came from does not.
    public static func == (lhs: VaultSettings, rhs: VaultSettings) -> Bool {
        lhs.dailyFolder == rhs.dailyFolder && lhs.dailyFormat == rhs.dailyFormat
            && lhs.dailyTemplate == rhs.dailyTemplate && lhs.templatesFolder == rhs.templatesFolder
    }

    public init(
        dailyFolder: String = defaultDailyFolder, dailyFormat: String = defaultDailyFormat,
        dailyTemplate: String? = nil, templatesFolder: String = defaultTemplatesFolder
    ) {
        self.dailyFolder = dailyFolder
        self.dailyFormat = dailyFormat
        self.dailyTemplate = dailyTemplate
        self.templatesFolder = templatesFolder
    }

    /// Reads the settings from the content of `settings.json`. A value that is not usable (a path that leaves
    /// the vault, a hidden folder, an empty format) is replaced by the default one by one.
    public init(json: Data) {
        self.init()
        guard let object = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else { return }
        if let value = (object["dailyFolder"] as? String).flatMap(Self.safeFolder) {
            dailyFolder = value
            dailyFolderWasSet = !value.isEmpty
        }
        if let value = (object["dailyFormat"] as? String).flatMap(Self.safeFormat) { dailyFormat = value }
        if let value = (object["templatesFolder"] as? String).flatMap(Self.safeFolder) { templatesFolder = value }
        let template = (object["dailyTemplate"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let template, !template.isEmpty { dailyTemplate = template }
    }

    /// What `settings.json` of `vault` holds now. It never waits for a cloud provider, and a file that is there but
    /// says nothing is told apart from a missing one: its `ignore` rules are not known then (#1321).
    public static func readFile(of vault: Vault) -> VaultSettingsFile {
        // Read relative to the root descriptor, like everything else: a link in place of the file is refused.
        let components = [Vault.metadataFolderName, "settings.json"]
        let data: Data
        do {
            data = try vault.readFileData(
                components: components, path: components.joined(separator: "/"), maxBytes: 1_000_000)
        } catch VaultError.notDownloaded {
            return .notDownloaded
        } catch VaultError.notFound {
            return .missing
        } catch VaultError.fileTooLarge {
            return .damaged(VaultSettings())
        } catch {
            return .unreadable
        }
        let settings = VaultSettings(json: data)
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .damaged(settings)
        }
        guard let ignore = object["ignore"] else { return .read(settings, ignore: []) }
        guard let patterns = ignore as? [String] else { return .damaged(settings) }
        return .read(settings, ignore: patterns)
    }

    /// The settings of `vault` (the defaults when there is no usable file).
    public static func load(from vault: Vault) -> VaultSettings {
        loadIfAvailable(from: vault) ?? VaultSettings()
    }

    /// ``load(from:)`` that tells apart a file that is not downloaded: `nil` then, so that what was read last can
    /// stay.
    public static func loadIfAvailable(from vault: Vault) -> VaultSettings? {
        switch readFile(of: vault) {
        case .read(let settings, _), .damaged(let settings): settings
        case .missing, .unreadable: VaultSettings()
        case .notDownloaded: nil
        }
    }

    /// A relative folder path without `.`, `..` and hidden components; `""` (the vault root) is allowed.
    static func safeFolder(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.hasPrefix("/"), !trimmed.unicodeScalars.contains("\0") else { return nil }
        let parts = VaultPath.components(trimmed)
        guard !parts.contains(where: { $0 == "." || $0 == ".." || $0.hasPrefix(".") }) else { return nil }
        return parts.joined(separator: "/")
    }

    /// A format that gives a file name: not empty, no empty, `.`, `..` or hidden component.
    static func safeFormat(_ text: String) -> String? {
        guard !text.isEmpty, !text.unicodeScalars.contains("\0") else { return nil }
        let parts = VaultPath.split(text, keepingEmpty: true)
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0.hasPrefix(".") }) else {
            return nil
        }
        return text
    }
}
