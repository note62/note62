import Foundation
import Observation
import ThemeKit

/// Which appearance the app uses (docs/14: the system one or a fixed one).
public enum AppearanceMode: String, Sendable, Codable, CaseIterable, Identifiable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    /// The appearance forced by the mode; `nil` follows the system.
    public var forced: Appearance? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// The appearance of the note surface (the editor and the preview) next to the one of the app (docs/09, "Plocha
/// poznámky"). Every theme has a light and a dark palette, so the window can be dark with a light page and the
/// other way round.
public enum NoteSurface: String, Sendable, Codable, CaseIterable, Identifiable {
    /// The surface looks like the rest of the app (the default).
    case followApp
    case light
    case dark

    public var id: String { rawValue }

    /// The appearance of the surface when the app shows `app`.
    public func appearance(app: Appearance) -> Appearance {
        switch self {
        case .followApp: app
        case .light: .light
        case .dark: .dark
        }
    }
}

/// What the user chose about the look of the app. Stored on the device (docs/14), apart from the themes, so a
/// theme update never overwrites it.
public struct AppearanceSettings: Sendable, Codable, Equatable {
    public var mode: AppearanceMode = .system
    /// The appearance of the note surface; it does not depend on `mode`.
    public var noteSurface: NoteSurface = .followApp
    /// The theme used in the light appearance and in the dark one (ids; unknown ids fall back to Note62).
    public var lightTheme = Theme.note62.id
    public var darkTheme = Theme.note62.id
    /// The accent color (`#RRGGBB`) that replaces the one of the theme.
    public var accent: String?
    /// Use the High Contrast theme while the system setting "Increase contrast" is on.
    public var highContrastAutomatic = true
    /// Values of the options of the themes: theme id -> option id -> value.
    public var options: [String: [String: OptionValue]] = [:]
    /// The dimmed folders (paths from the vault root). Paths in the vault, not a look, so one list for every
    /// theme and both palettes.
    public var dimFolders: [String] = []
    /// The folder with the role Archive is dimmed too (#1536); the list above does not name it.
    public var dimsArchive = true
    /// Folder names in bold in the sidebar. A setting of the app, the same for every theme.
    public var boldFolders = true
    /// The icon in the Dock while the app runs (#927); the default is the icon of the app.
    public var dockIcon = DockIconStyle()
    /// The mark in the menu bar (#927); the default is the square with the circle.
    public var menuBarIcon = MenuBarIconStyle.squareCircle

    private static let dimFoldersKey = "dimFolders"
    private static let boldFoldersKey = "boldFolders"

    public init() {}

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppearanceSettings()
        mode = (try? container.decodeIfPresent(AppearanceMode.self, forKey: .mode)) ?? defaults.mode
        noteSurface =
            (try? container.decodeIfPresent(NoteSurface.self, forKey: .noteSurface)) ?? defaults.noteSurface
        lightTheme = (try? container.decodeIfPresent(String.self, forKey: .lightTheme)) ?? defaults.lightTheme
        darkTheme = (try? container.decodeIfPresent(String.self, forKey: .darkTheme)) ?? defaults.darkTheme
        accent = try? container.decodeIfPresent(String.self, forKey: .accent)
        highContrastAutomatic =
            (try? container.decodeIfPresent(Bool.self, forKey: .highContrastAutomatic))
            ?? defaults.highContrastAutomatic
        options = (try? container.decodeIfPresent([String: [String: OptionValue]].self, forKey: .options)) ?? [:]
        if let stored = try? container.decodeIfPresent([String].self, forKey: .dimFolders) {
            dimFolders = Self.cleaned(stored)
        } else {
            migrateDimFolders()
        }
        if let stored = try? container.decodeIfPresent(Bool.self, forKey: .boldFolders) {
            boldFolders = stored
        } else {
            migrateBoldFolders()
        }
        dimsArchive = (try? container.decodeIfPresent(Bool.self, forKey: .dimsArchive)) ?? defaults.dimsArchive
        dockIcon = (try? container.decodeIfPresent(DockIconStyle.self, forKey: .dockIcon)) ?? defaults.dockIcon
        menuBarIcon =
            (try? container.decodeIfPresent(MenuBarIconStyle.self, forKey: .menuBarIcon)) ?? defaults.menuBarIcon
    }

    /// Settings of the versions that kept bold folders per theme: the value stored for a theme in use wins
    /// (the light one, the dark one, then the others by id), otherwise the default stays. The per-theme copies
    /// are removed.
    private mutating func migrateBoldFolders() {
        let key = Self.boldFoldersKey
        let used = [lightTheme, darkTheme]
        let order = used + options.keys.filter { !used.contains($0) }.sorted()
        var found: Bool?
        for id in order {
            if found == nil, case .bool(let flag)? = options[id]?[key] { found = flag }
            options[id]?[key] = nil
            if options[id]?.isEmpty == true { options[id] = nil }
        }
        if let found { boldFolders = found }
    }

    /// Settings of the versions that kept the dimmed folders per theme: the lists of all themes are united (the
    /// themes in use first, the rest by id), so nothing the user typed is lost and a theme switch changes
    /// nothing. Dimming a folder more is harmless and easy to undo; the choice of one theme would drop the
    /// lists typed under the others. The per-theme copies are removed.
    private mutating func migrateDimFolders() {
        let key = Self.dimFoldersKey
        let used = [lightTheme, darkTheme]
        let order = used + options.keys.filter { !used.contains($0) }.sorted()
        var united: [String] = []
        for id in order {
            if let folders = options[id]?[key]?.foldersValue { united += folders }
            options[id]?[key] = nil
            if options[id]?.isEmpty == true { options[id] = nil }
        }
        dimFolders = Self.cleaned(united)
    }

    /// Without empty entries and duplicates, at most `ThemeOption.maxFolders` of them.
    static func cleaned(_ paths: [String]) -> [String] {
        var seen = Set<String>()
        return Array(paths.filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(ThemeOption.maxFolders))
    }
}

/// Where the settings live.
public protocol AppearanceStore: Sendable {
    func load() -> AppearanceSettings
    func save(_ settings: AppearanceSettings)
}

/// Settings in `UserDefaults` as one JSON value.
public struct UserDefaultsAppearanceStore: AppearanceStore, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "appearanceSettings") {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> AppearanceSettings {
        guard let data = defaults.data(forKey: key),
            let settings = try? JSONDecoder().decode(AppearanceSettings.self, from: data)
        else { return AppearanceSettings() }
        return settings
    }

    public func save(_ settings: AppearanceSettings) {
        if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: key) }
    }
}

/// Settings kept in memory (tests, previews).
public final class MemoryAppearanceStore: AppearanceStore, @unchecked Sendable {
    private let lock = NSLock()
    private var settings: AppearanceSettings

    public init(_ settings: AppearanceSettings = AppearanceSettings()) { self.settings = settings }

    public func load() -> AppearanceSettings { lock.withLock { settings } }
    public func save(_ settings: AppearanceSettings) { lock.withLock { self.settings = settings } }
}

/// The theme the windows use right now: everything the editor, the preview, the export and the chrome need.
/// Equatable, so a view can react to a change of it.
public struct ActiveTheme: Sendable, Equatable {
    public var theme: Theme
    public var appearance: Appearance
    /// The accent the user chose (replaces the one of the theme), `nil` for the accent of the theme.
    public var accent: RGBA?
    public var options: [String: OptionValue]
    /// The custom CSS of a user theme (`preview.css`) for the preview and the export; `nil` for the built-in themes.
    public var previewCSS: String?

    public init(
        theme: Theme, appearance: Appearance, accent: RGBA?, options: [String: OptionValue],
        previewCSS: String? = nil
    ) {
        self.theme = theme
        self.appearance = appearance
        self.accent = accent
        self.options = options
        self.previewCSS = previewCSS
    }

    /// The accent color the app is tinted with.
    public var effectiveAccent: RGBA {
        accent ?? theme.resolved(appearance)?[.accent] ?? RGBA(red8: 0x1F, green8: 0x6F, blue8: 0xEB)
    }

    /// The CSS variables of the theme for the preview and the export.
    public var css: String? {
        ThemeCSS.render(theme, appearance: appearance, accent: accent, options: options)
    }

    /// The rules for the surfaces of a note the theme colors itself (a card, a lane, the head of a table).
    public var surfaceCSS: String {
        ThemeCSS.surfaceRules(theme, appearance: appearance, accent: accent)
    }
}

/// A user theme folder that did not load, or whose `preview.css` is not used, with the reasons in words.
public struct ThemeProblem: Sendable, Equatable, Identifiable {
    public var id: String { folder }
    public var folder: String
    /// What is wrong with a theme that works; `nil` for one that did not load.
    public var notice: String?
    public var issues: [String]
}

/// The model behind the Appearance settings and the theme commands: the available themes (built-in and the
/// user's), the choice of the user and the resulting theme for an appearance. Changes are saved at once.
@MainActor
@Observable
public final class AppearanceModel {
    public private(set) var settings: AppearanceSettings
    public private(set) var userThemes: [LoadedTheme] = []
    public private(set) var problems: [ThemeProblem] = []
    @ObservationIgnored private let store: any AppearanceStore
    /// The folder the themes are installed into (`Application Support/Note62/Themes`).
    @ObservationIgnored var themesFolder: URL?

    public init(store: any AppearanceStore) {
        self.store = store
        settings = store.load()
    }

    // MARK: Themes

    /// Every theme: the built-in ones, then the user's (a user theme never replaces a built-in one or an
    /// earlier user theme with the same id).
    public var themes: [Theme] {
        var seen = Set<String>()
        return (Theme.builtIn + userThemes.map(\.theme)).filter { seen.insert($0.id).inserted }
    }

    /// The themes that define `appearance` (a dark-only theme cannot be chosen for the light appearance).
    public func themes(for appearance: Appearance) -> [Theme] {
        themes.filter { $0.supports(appearance) }
    }

    public func theme(id: String) -> Theme? { themes.first { $0.id == id } }

    /// The `preview.css` of a user theme; `nil` for a built-in theme (a user theme never replaces one) and for a
    /// theme without the file.
    func previewCSS(of theme: Theme) -> String? {
        guard !Theme.builtIn.contains(where: { $0.id == theme.id }) else { return nil }
        return userThemes.first { $0.theme.id == theme.id }?.previewCSS
    }

    /// The chosen theme for `appearance`; Note62 when it is gone or does not define the appearance.
    public func selectedTheme(for appearance: Appearance) -> Theme {
        let id = appearance == .dark ? settings.darkTheme : settings.lightTheme
        if let theme = theme(id: id), theme.supports(appearance) { return theme }
        return Theme.note62
    }

    /// Loads the user themes of the device (`Application Support/Note62/Themes`), the only place themes are
    /// installed into. Folders that cannot be loaded, or only without their `preview.css`, are listed in `problems`.
    public func reloadUserThemes(applicationSupport: URL?) {
        themesFolder = applicationSupport
        reloadUserThemes()
    }

    /// Reads the same folder again.
    public func reloadUserThemes() {
        guard let themesFolder else {
            userThemes = []
            problems = []
            return
        }
        let result = ThemeLoader.loadAll(in: themesFolder)
        userThemes = result.themes
        problems =
            result.failures.map { ThemeProblem(folder: $0.folder, issues: $0.error.issues.map(\.description)) }
            + result.themes.compactMap { loaded in
                guard let problem = loaded.previewCSSProblem else { return nil }
                return ThemeProblem(
                    folder: loaded.theme.id, notice: loaded.previewCSSNotice(), issues: [problem.localizedDescription()]
                )
            }
    }

    // MARK: Choices

    public func setMode(_ mode: AppearanceMode) {
        update { $0.mode = mode }
    }

    public func setDockIcon(_ style: DockIconStyle) {
        update { $0.dockIcon = style }
    }

    public func setMenuBarIcon(_ style: MenuBarIconStyle) {
        update { $0.menuBarIcon = style }
    }

    public func setNoteSurface(_ surface: NoteSurface) {
        update { $0.noteSurface = surface }
    }

    /// Chooses the theme for one appearance. A theme that does not define it is refused.
    @discardableResult
    public func select(theme id: String, for appearance: Appearance) -> Bool {
        guard let theme = theme(id: id), theme.supports(appearance) else { return false }
        update {
            if appearance == .dark { $0.darkTheme = id } else { $0.lightTheme = id }
        }
        return true
    }

    /// Chooses the theme for every appearance it defines.
    public func selectEverywhere(theme id: String) {
        for appearance in Appearance.allCases { select(theme: id, for: appearance) }
    }

    /// Sets the accent color; `nil` goes back to the accent of the theme.
    public func setAccent(_ color: RGBA?) {
        update { $0.accent = color?.withAlpha(1).hex }
    }

    public var accent: RGBA? { settings.accent.flatMap { RGBA(hex: $0) } }

    public func setHighContrastAutomatic(_ enabled: Bool) {
        update { $0.highContrastAutomatic = enabled }
    }

    /// Bold folder names in the sidebar, for every theme.
    public func setBoldFolders(_ enabled: Bool) {
        update { $0.boldFolders = enabled }
    }

    /// The dimmed folders (paths from the vault root), for every theme; the list is cleaned.
    public func setDimFolders(_ folders: [String]) {
        update { $0.dimFolders = AppearanceSettings.cleaned(folders) }
    }

    /// Whether the folder with the role Archive is dimmed, for every theme.
    public func setDimsArchive(_ enabled: Bool) {
        update { $0.dimsArchive = enabled }
    }

    /// Stores the value of an option of a theme; a value the option does not accept is refused.
    @discardableResult
    public func setOption(_ optionID: String, to value: OptionValue, theme: Theme) -> Bool {
        guard let option = theme.options.first(where: { $0.id == optionID }), let valid = option.validated(value)
        else { return false }
        update { $0.options[theme.id, default: [:]][optionID] = valid }
        return true
    }

    /// The options of a theme with the stored values over the defaults.
    public func options(of theme: Theme) -> [String: OptionValue] {
        theme.effectiveOptions(stored: settings.options[theme.id] ?? [:])
    }

    /// Forgets the stored values of the options of a theme (not the settings of the app).
    public func resetOptions(of theme: Theme) {
        update { $0.options[theme.id] = nil }
    }

    /// Back to the defaults (the theme folders stay).
    public func resetAll() {
        update { $0 = AppearanceSettings() }
    }

    func update(_ change: (inout AppearanceSettings) -> Void) {
        var changed = settings
        change(&changed)
        guard changed != settings else { return }
        settings = changed
        store.save(changed)
    }

    // MARK: Result

    /// The appearance the app uses, given the one of the system.
    public func appearance(system: Appearance) -> Appearance { settings.mode.forced ?? system }

    /// The theme to use while the system is in `system` appearance. With `increaseContrast` (the system
    /// setting) and "automatic" on, the High Contrast theme wins.
    public func active(system: Appearance, increaseContrast: Bool = false) -> ActiveTheme {
        let appearance = appearance(system: system)
        let theme =
            increaseContrast && settings.highContrastAutomatic ? Theme.highContrast : selectedTheme(for: appearance)
        return ActiveTheme(
            theme: theme, appearance: appearance, accent: accent, options: options(of: theme),
            previewCSS: previewCSS(of: theme))
    }

    /// The theme of a window that is always dark (the About window), whatever the system appearance and the forced
    /// mode are. The High Contrast rule is the same as in ``active(system:increaseContrast:)``.
    public func activeDark(increaseContrast: Bool = false) -> ActiveTheme {
        let theme =
            increaseContrast && settings.highContrastAutomatic ? Theme.highContrast : selectedTheme(for: .dark)
        return ActiveTheme(
            theme: theme, appearance: .dark, accent: accent, options: options(of: theme),
            previewCSS: previewCSS(of: theme))
    }

    /// The appearance of the note surface while the app shows `app` (the appearance SwiftUI reports, which already
    /// includes a forced mode).
    public func surfaceAppearance(app: Appearance) -> Appearance { settings.noteSurface.appearance(app: app) }

    /// The theme of the note surface (the editor, the preview, the export): the same theme as the window uses
    /// (``active(system:increaseContrast:)``), in the palette of the appearance of the surface. A theme that does not
    /// define that palette (a custom theme for one appearance) keeps its own, so the surface looks like the window.
    public func surface(system: Appearance, increaseContrast: Bool = false) -> ActiveTheme {
        var result = active(system: system, increaseContrast: increaseContrast)
        let wanted = surfaceAppearance(app: result.appearance)
        if result.theme.supports(wanted) { result.appearance = wanted }
        return result
    }

    /// The theme for printing: the light appearance of the chosen light theme, whatever the window shows
    /// (paper is white).
    public func printing() -> ActiveTheme {
        let theme = selectedTheme(for: .light)
        return ActiveTheme(
            theme: theme, appearance: .light, accent: accent, options: options(of: theme),
            previewCSS: previewCSS(of: theme))
    }
}
