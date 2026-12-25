import Foundation
import VaultKit

/// Reading and writing the Spotlight settings in the defaults of the app (key `spotlight.settings`), the one place
/// both the screen of the settings and the synchronizer use.
public enum SpotlightSettingsStore {
    public static let key = "spotlight.settings"

    /// What the user chose; the defaults (everything indexed) when nothing is stored or it cannot be read.
    public static func load(_ defaults: UserDefaults = .standard) -> SpotlightSettings {
        guard let data = defaults.data(forKey: key),
            let stored = try? JSONDecoder().decode(SpotlightSettings.self, from: data)
        else { return SpotlightSettings() }
        return stored
    }

    /// Stores the settings only when they differ from what is stored, so a screen that writes on every edit does not
    /// make the app react to a change that is none.
    public static func save(_ settings: SpotlightSettings, to defaults: UserDefaults = .standard) {
        guard settings != load(defaults), let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: key)
        NotificationCenter.default.post(name: .excludedFoldersSaved, object: nil)
    }
}

extension SpotlightSettingsStore {
    /// Applies a change to what is stored right now (not to a copy a screen has held for a while), so two screens
    /// (windows of an iPad) never overwrite each other's changes. Returns the settings after the change.
    @discardableResult
    public static func update(
        _ change: (inout SpotlightSettings) -> Void, in defaults: UserDefaults = .standard
    ) -> SpotlightSettings {
        var settings = load(defaults)
        change(&settings)
        save(settings, to: defaults)
        return settings
    }
}

extension SpotlightSettings {
    /// Adds a folder to the excluded ones. A folder inside an excluded one is already covered and is not added; the
    /// excluded folders inside the new one are dropped, because it covers them. Returns whether anything changed.
    @discardableResult
    public mutating func exclude(folder: String) -> Bool {
        let path = VaultPath.normalized(folder)
        guard !path.isEmpty, !excludes(path) else { return false }
        excludedFolders.removeAll { VaultPath.isDescendant($0, of: path) }
        excludedFolders.append(path)
        excludedFolders.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        return true
    }

    /// Takes a folder off the excluded ones (exactly that one: its subfolders were never listed on their own).
    public mutating func include(folder: String) {
        let path = VaultPath.normalized(folder)
        excludedFolders.removeAll { VaultPath.normalized($0) == path }
    }

    /// The folders of a vault the user may still exclude: not the root and not one that an excluded folder covers.
    public func excludableFolders(among folders: [String]) -> [String] {
        folders.filter { !$0.isEmpty && !excludes($0) }
    }
}
