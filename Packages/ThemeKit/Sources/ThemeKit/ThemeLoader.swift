import Foundation

/// A theme read from a folder: `theme.json` and the optional `preview.css`.
public struct LoadedTheme: Sendable, Equatable {
    public var theme: Theme
    /// The custom CSS of the theme (`preview.css`), for the preview and the export only.
    public var previewCSS: String?
    /// Why the `preview.css` in the folder is not used; `previewCSS` is `nil` then.
    public var previewCSSProblem: PreviewCSSProblem?
}

/// A theme folder that could not be loaded.
public struct ThemeLoadFailure: Error, Sendable, Equatable {
    /// The name of the folder.
    public var folder: String
    public var error: ThemeValidationError
}

/// Loads user themes from folders (`<id>/` in the themes folder, `Application Support/Note62/Themes`).
///
/// The folder name must equal the `id` of the theme, so ids are unique within a directory and the id can never
/// contain a path. Symbolic links are not followed (the folder may be synchronized from elsewhere) and the sizes
/// are limited. Importing and exporting `.note62theme` (zip) is in `ThemePackage`.
public enum ThemeLoader {
    public static let themeFileName = "theme.json"
    public static let previewFileName = "preview.css"
    /// The maximum size of `preview.css`.
    public static let maxPreviewCSSSize = 512 * 1024

    /// Loads one theme folder.
    public static func load(directory: URL) throws(ThemeValidationError) -> LoadedTheme {
        guard fileType(directory) == .typeDirectory else {
            throw ThemeValidationError(message: "the theme folder does not exist or is not a folder")
        }
        let themeURL = directory.appendingPathComponent(themeFileName)
        guard fileType(themeURL) == .typeRegular else {
            throw ThemeValidationError(message: "\(themeFileName) is missing or is not a regular file")
        }
        let data = try read(themeURL, limit: ThemeParser.maxSize)
        let theme = try Theme(json: data)
        guard theme.id == directory.lastPathComponent else {
            throw ThemeValidationError(
                path: "id", message: "\(quoted(theme.id)) must equal the name of the folder")
        }
        let css = try loadPreviewCSS(directory)
        let problem = css.flatMap { PreviewCSSReader.problem(in: $0) }
        // A theme of schema 1 was there before this rule and goes on without the file.
        if let problem, theme.schemaVersion >= 2 { throw ThemeValidationError(issues: [.previewCSS(problem)]) }
        return LoadedTheme(theme: theme, previewCSS: problem == nil ? css : nil, previewCSSProblem: problem)
    }

    /// Loads every theme folder inside `directory`, in alphabetical order of the folder names. Hidden entries and
    /// files are skipped. A missing `directory` gives no themes.
    public static func loadAll(in directory: URL) -> (themes: [LoadedTheme], failures: [ThemeLoadFailure]) {
        let entries =
            (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        var themes: [LoadedTheme] = []
        var failures: [ThemeLoadFailure] = []
        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
        where fileType(entry) == .typeDirectory {
            do {
                themes.append(try load(directory: entry))
            } catch {
                failures.append(ThemeLoadFailure(folder: entry.lastPathComponent, error: error))
            }
        }
        return (themes, failures)
    }

    private static func loadPreviewCSS(_ directory: URL) throws(ThemeValidationError) -> String? {
        let url = directory.appendingPathComponent(previewFileName)
        guard let type = fileType(url) else { return nil }
        guard type == .typeRegular else {
            throw ThemeValidationError(message: "\(previewFileName) is not a regular file")
        }
        let data = try read(url, limit: maxPreviewCSSSize)
        guard let css = String(data: data, encoding: .utf8) else {
            throw ThemeValidationError(message: "\(previewFileName) is not UTF-8 text")
        }
        if css.lowercased().contains("</style") {
            throw ThemeValidationError(message: "\(previewFileName) must not contain \"</style\"")
        }
        return css
    }

    /// The type of the item itself (a symbolic link is reported as such, not followed); `nil` when it is missing.
    private static func fileType(_ url: URL) -> FileAttributeType? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
    }

    private static func read(_ url: URL, limit: Int) throws(ThemeValidationError) -> Data {
        let name = url.lastPathComponent
        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue
        if let size, size > limit {
            throw ThemeValidationError(message: "\(name) is too large (at most \(limit / 1024) KiB)")
        }
        guard let data = try? Data(contentsOf: url) else {
            throw ThemeValidationError(message: "\(name) cannot be read")
        }
        guard data.count <= limit else {
            throw ThemeValidationError(message: "\(name) is too large (at most \(limit / 1024) KiB)")
        }
        return data
    }
}
