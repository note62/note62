import Foundation
import Observation
import ThemeKit

/// What a `.note62theme` file contains, shown before the theme is installed (docs/14).
public struct ThemeImportPreview: Sendable, Equatable {
    /// The archive, so the theme that was shown is the one that is installed.
    public let archive: Data
    public let theme: LoadedTheme
    /// A theme with this id is installed already; installing replaces it.
    public let replacesInstalled: Bool
    /// Per supported appearance, how many pairs of colors miss the minimum contrast (WCAG AA).
    public let lowContrastPairs: [Appearance: Int]

    public var name: String { theme.theme.name }
    public var author: String? { theme.theme.author }
    public var version: String { theme.theme.version }
    public var supportsLight: Bool { theme.theme.supports(.light) }
    public var supportsDark: Bool { theme.theme.supports(.dark) }
    /// The total of ``lowContrastPairs``.
    public var lowContrastCount: Int { lowContrastPairs.values.reduce(0, +) }
}

extension AppearanceModel {
    /// `Application Support/Note62/Themes`: the themes of this device (docs/14).
    public nonisolated static var deviceThemesFolder: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Note62", isDirectory: true)
            .appendingPathComponent("Themes", isDirectory: true)
    }

    /// Reads a `.note62theme` file (the size is checked before it is read).
    public nonisolated static func readThemeFile(_ file: URL) throws(ThemePackageError) -> Data {
        let size = ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.intValue
        if let size, size > ThemePackage.maxArchiveSize { throw .archiveTooLarge }
        guard let data = try? Data(contentsOf: file) else { throw .fileSystem(file.lastPathComponent) }
        return data
    }

    /// Validates an archive without installing it (it is unpacked into a temporary folder that is removed).
    public func previewTheme(archive: Data) throws(ThemePackageError) -> ThemeImportPreview {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
            "theme-preview-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        do { try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true) } catch {
            throw .fileSystem(scratch.lastPathComponent)
        }
        let loaded = try ThemePackage.import(data: archive, into: scratch)
        var low: [Appearance: Int] = [:]
        for appearance in Appearance.allCases {
            if let tokens = loaded.theme.resolved(appearance) {
                low[appearance] = tokens.contrastReport().filter { !$0.passes }.count
            }
        }
        // The folder decides, not the list of loaded themes: a broken theme is no loaded theme, but the import would
        // still collide with its folder, and replacing it is how it is repaired.
        let folder = themesFolder?.appendingPathComponent(loaded.theme.id)
        let exists = folder.map { (try? FileManager.default.attributesOfItem(atPath: $0.path)) != nil } ?? false
        return ThemeImportPreview(
            archive: archive, theme: loaded,
            replacesInstalled: exists || userThemes.contains { $0.theme.id == loaded.theme.id },
            lowContrastPairs: low)
    }

    /// Installs the theme of a previewed archive into the themes folder and reloads the user themes. An installed
    /// theme with the same id is replaced only when `replacing`; the id of a built-in theme is always refused.
    @discardableResult
    public func installTheme(archive: Data, replacing: Bool) throws(ThemePackageError) -> LoadedTheme {
        guard let themesFolder else { throw .fileSystem("Themes") }
        do { try FileManager.default.createDirectory(at: themesFolder, withIntermediateDirectories: true) } catch {
            throw .fileSystem(themesFolder.lastPathComponent)
        }
        let loaded = try ThemePackage.import(data: archive, into: themesFolder, replacingExisting: replacing)
        reloadUserThemes()
        return loaded
    }

    /// Whether the theme is a custom one that can be removed.
    public func canRemoveTheme(id: String) -> Bool { userThemes.contains { $0.theme.id == id } }

    /// Deletes an installed custom theme. When the theme was chosen, the default theme takes its place; the stored
    /// values of its options are forgotten. Returns whether the theme is gone.
    @discardableResult
    public func removeTheme(id: String) -> Bool {
        guard let themesFolder, canRemoveTheme(id: id) else { return false }
        do { try FileManager.default.removeItem(at: themesFolder.appendingPathComponent(id)) } catch { return false }
        update {
            if $0.lightTheme == id { $0.lightTheme = Theme.note62.id }
            if $0.darkTheme == id { $0.darkTheme = Theme.note62.id }
            $0.options[id] = nil
        }
        reloadUserThemes()
        return true
    }
}

/// The steps of installing a theme from a file, for the dialogs: the confirmation with the facts about the theme, the
/// offer to use it at once, and the error. One per place that shows the dialogs (a window, the Settings).
@MainActor
@Observable
public final class ThemeImportModel {
    public enum Stage: Equatable {
        case confirm(ThemeImportPreview)
        case offerUse(Theme)
        case failed(String)
    }

    public private(set) var stage: Stage?

    public init() {}

    /// Reads and validates a file; the confirmation (or the error) follows. Needs access to the file (the caller
    /// has opened the security scope of a URL from a panel).
    public func begin(file: URL, appearance: AppearanceModel) {
        do {
            stage = .confirm(try appearance.previewTheme(archive: try AppearanceModel.readThemeFile(file)))
        } catch {
            stage = .failed(error.localizedDescription)
        }
    }

    /// The user confirmed the installation of `preview` (it replaces an installed theme with the same id). The
    /// preview is passed in: the alert closes and clears the stage before its button action runs.
    public func confirm(_ preview: ThemeImportPreview, appearance: AppearanceModel) {
        do {
            let loaded = try appearance.installTheme(archive: preview.archive, replacing: preview.replacesInstalled)
            stage = .offerUse(loaded.theme)
        } catch {
            stage = .failed(error.localizedDescription)
        }
    }

    /// Chooses the installed theme for every appearance it defines (passed in, see ``confirm(_:appearance:)``).
    public func useNow(_ theme: Theme, appearance: AppearanceModel) {
        appearance.selectEverywhere(theme: theme.id)
        stage = nil
    }

    public func dismiss() { stage = nil }
}
