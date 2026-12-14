import Foundation

extension Theme {
    /// The default theme (accent from the logo). Complete: every other theme is filled in from it. Parsed by the
    /// same validating code as user themes.
    public static let note62: Theme = {
        do {
            return try ThemeParser.parse(Data(BuiltInThemeSources.note62.utf8), base: nil).localizingBuiltIn()
        } catch {
            fatalError("Built-in theme note62 is invalid: \(error)")
        }
    }()

    /// Warm cream background and a serif font in the preview, for long reading.
    public static let paper: Theme = builtIn(BuiltInThemeSources.paper)

    /// For accessibility: black and white with strong colors (AAA contrast for text).
    public static let highContrast: Theme = builtIn(BuiltInThemeSources.highContrast)

    /// A night studio: deep navy background, white headings, light blue links and tags without a chip.
    public static let studio: Theme = builtIn(BuiltInThemeSources.studio)

    /// The built-in themes: Note62, Papír, Vysoký kontrast, Studio.
    public static let builtIn: [Theme] = [note62, paper, highContrast, studio]

    private static func builtIn(_ source: String) -> Theme {
        do {
            return try Theme(json: Data(source.utf8)).localizingBuiltIn()
        } catch {
            fatalError("A built-in theme is invalid: \(error)")
        }
    }
}

extension Theme {
    /// A built-in theme whose option labels (written in its source as localization keys) are
    /// `ThemeText.localized`, and whose name is translated through `localizedName`.
    fileprivate func localizingBuiltIn() -> Theme {
        let translated = options.map { option -> ThemeOption in
            var copy = option
            if case .literal(let key) = option.label {
                copy.label = .localized(key: key)
                copy.hint = .localized(key: key + ".hint")
            }
            return copy
        }
        return Theme(
            id: id, name: name, version: version, author: author, appearances: appearances, fonts: fonts,
            options: translated, tokens: tokens, resolved: resolvedTokens, nameKey: "theme.name." + id)
    }
}

/// The `theme.json` of the built-in themes. (Their display names are localized by the app by `id`.)
enum BuiltInThemeSources {
    static let note62 = #"""
        {
          "schemaVersion": 1,
          "id": "note62",
          "name": "Note62",
          "version": "1.0.0",
          "author": "Note62",
          "appearances": ["light", "dark"],
          "tokens": {
            "light": {
              "accent": "#1F6FEB",
              "background": "#FFFFFF",
              "chrome": "#F6F7F9",
              "text": "#1F2329",
              "textMuted": "#5B6270",
              "heading": "accent",
              "border": "#E4E7EC",
              "selection": { "alpha": ["accent", 0.25] },
              "cursor": "accent",
              "tag": { "fg": "#7A4FC9", "bg": { "alpha": ["#7A4FC9", 0] } },
              "date": { "fg": "#1A5BC4", "bg": "#E8F0FE" },
              "badge": { "fg": "text", "bg": { "mix": ["background", "#000000", 0.08] } },
              "highlight": { "bg": "#FFF3B0", "fg": "#5C4400", "bold": true },
              "code": { "bg": { "mix": ["background", "#000000", 0.04] } },
              "quote": { "bar": { "mix": ["background", "text", 0.55] } },
              "gutter": { "fg": { "mix": ["background", "text", 0.5] }, "current": { "mix": ["background", "text", 0.75] } },
              "syntax": {
                "marker": "#9AA1AD",
                "emphasis": "text",
                "strong": "text",
                "strikethrough": "#8A919C",
                "code": "#B3121F",
                "codeLanguage": "textMuted",
                "link": "#1A5BC4",
                "linkTarget": "textMuted",
                "quote": "textMuted",
                "callout": "accent",
                "math": "#7B3FD0",
                "comment": "textMuted",
                "frontmatter": "#6B7280",
                "frontmatterKey": "#7A4FC9",
                "priority": "#C2410C",
                "blockId": "textMuted",
                "keyword": "#9A2F8F",
                "operator": "#A34700",
                "string": "#116329",
                "number": "#0A6B8A"
              }
            },
            "dark": {
              "accent": "#3B82F6",
              "background": "#0D1117",
              "chrome": { "mix": ["background", "#FFFFFF", 0.05] },
              "text": "#E6EDF3",
              "textMuted": "#8B949E",
              "heading": "accent",
              "border": { "mix": ["background", "#FFFFFF", 0.15] },
              "selection": { "alpha": ["accent", 0.35] },
              "cursor": "accent",
              "tag": { "fg": "#B79CF2", "bg": { "alpha": ["#B79CF2", 0] } },
              "date": { "fg": "#8DB6FF", "bg": { "alpha": ["accent", 0.2] } },
              "badge": { "fg": "text", "bg": { "mix": ["background", "#FFFFFF", 0.1] } },
              "highlight": { "bg": "#5C4400", "fg": "#FFF3B0", "bold": true },
              "code": { "bg": { "mix": ["background", "#FFFFFF", 0.06] } },
              "quote": { "bar": { "mix": ["background", "text", 0.45] } },
              "gutter": { "fg": { "mix": ["background", "text", 0.5] }, "current": { "mix": ["background", "text", 0.75] } },
              "syntax": {
                "marker": "#6E7681",
                "emphasis": "text",
                "strong": "text",
                "strikethrough": "#6E7681",
                "code": "#FF7B72",
                "codeLanguage": "textMuted",
                "link": "#79A8FF",
                "linkTarget": "textMuted",
                "quote": "textMuted",
                "callout": "accent",
                "math": "#D2A8FF",
                "comment": "textMuted",
                "frontmatter": "#8B949E",
                "frontmatterKey": "#B79CF2",
                "priority": "#FB923C",
                "blockId": "textMuted",
                "keyword": "#FF7EC8",
                "operator": "#F0A35E",
                "string": "#7EE787",
                "number": "#79C0FF"
              }
            }
          },
          "fonts": { "ui": "system", "editor": "system-mono", "preview": "system" },
          "options": [
            { "id": "tintedChrome", "label": "theme.option.tintedChrome", "type": "toggle", "default": false },
            { "id": "chromeAmount", "label": "theme.option.chromeAmount", "type": "slider", "min": 0, "max": 0.3, "default": 0.1 },
            { "id": "boldFolders", "label": "theme.option.boldFolders", "type": "toggle", "default": false },
            { "id": "dimFolders", "label": "theme.option.dimFolders", "type": "folders", "default": [] },
            { "id": "headingRule", "label": "theme.option.headingRule", "type": "toggle", "default": true }
          ]
        }
        """#

    static let paper = #"""
        {
          "id": "paper",
          "name": "Paper",
          "version": "1.0.0",
          "author": "Note62",
          "appearances": ["light", "dark"],
          "tokens": {
            "light": {
              "accent": "#9A4A1B",
              "background": "#FBF5E9",
              "text": "#2B2620",
              "textMuted": "#6B5F4E",
              "highlight": { "bg": "#F5E08A", "fg": "#4A3600" },
              "tag": { "fg": { "mix": ["accent", "#000000", 0.25] }, "bg": { "alpha": ["accent", 0.15] } },
              "date": { "fg": "#116329", "bg": { "alpha": ["#1A7F37", 0.15] } },
              "syntax": {
                "marker": "textMuted",
                "strikethrough": "textMuted",
                "frontmatter": "textMuted",
                "link": "accent",
                "code": "#9B1C1C",
                "math": "#6B3FA0",
                "frontmatterKey": "#5B4A8A",
                "priority": "#A04000",
                "keyword": "#8A2E6B",
                "operator": "#8A4B00",
                "string": "#2E6B1F",
                "number": "#1F5F7A"
              }
            },
            "dark": {
              "accent": "#E0A06A",
              "background": "#1E1A16",
              "text": "#E8DFD0",
              "textMuted": "#A89C88",
              "highlight": { "bg": "#5A4410", "fg": "#F5E6B0" },
              "tag": { "fg": { "mix": ["accent", "#FFFFFF", 0.3] }, "bg": { "alpha": ["accent", 0.2] } },
              "date": { "fg": "#56D364", "bg": { "alpha": ["#2EA043", 0.2] } },
              "syntax": {
                "marker": "textMuted",
                "strikethrough": "textMuted",
                "frontmatter": "textMuted",
                "link": "accent",
                "code": "#F0928A",
                "math": "#C9A8F0",
                "frontmatterKey": "#B8A8E0",
                "priority": "#F0B070",
                "keyword": "#E59BC8",
                "operator": "#E0A06A",
                "string": "#A8D08D",
                "number": "#8FC1D8"
              }
            }
          },
          "fonts": { "editor": "system-serif", "preview": "system-serif" },
          "options": [
            { "id": "boldFolders", "label": "theme.option.boldFolders", "type": "toggle", "default": false },
            { "id": "dimFolders", "label": "theme.option.dimFolders", "type": "folders", "default": [] },
            { "id": "headingRule", "label": "theme.option.headingRule", "type": "toggle", "default": false }
          ]
        }
        """#

    static let highContrast = #"""
        {
          "id": "high-contrast",
          "name": "High contrast",
          "version": "1.0.0",
          "author": "Note62",
          "appearances": ["light", "dark"],
          "tokens": {
            "light": {
              "accent": "#0033CC",
              "background": "#FFFFFF",
              "chrome": "#F0F0F0",
              "text": "#000000",
              "textMuted": "#333333",
              "border": "#000000",
              "selection": { "alpha": ["accent", 0.25] },
              "cursor": "#000000",
              "tag": { "fg": "#00227A", "bg": { "alpha": ["accent", 0.12] } },
              "date": { "fg": "#00400F", "bg": { "alpha": ["#00400F", 0.12] } },
              "badge": { "fg": "#000000", "bg": "#E0E0E0" },
              "highlight": { "bg": "#FFE600", "fg": "#000000", "bold": true },
              "code": { "bg": "#EDEDED" },
              "quote": { "bar": "#000000" },
              "gutter": { "fg": "textMuted", "current": "text" },
              "syntax": {
                "marker": "textMuted",
                "strikethrough": "textMuted",
                "frontmatter": "textMuted",
                "link": "accent",
                "code": "#8A0000",
                "math": "#4B0099",
                "frontmatterKey": "#00227A",
                "priority": "#7A2E00",
                "keyword": "#7A0070",
                "operator": "#7A2E00",
                "string": "#00400F",
                "number": "#00507A"
              }
            },
            "dark": {
              "accent": "#7CB7FF",
              "background": "#000000",
              "chrome": "#1A1A1A",
              "text": "#FFFFFF",
              "textMuted": "#D0D0D0",
              "border": "#FFFFFF",
              "selection": { "alpha": ["accent", 0.35] },
              "cursor": "#FFFFFF",
              "tag": { "fg": "#B8DAFF", "bg": { "alpha": ["accent", 0.25] } },
              "date": { "fg": "#8CF0A0", "bg": { "alpha": ["#8CF0A0", 0.2] } },
              "badge": { "fg": "#FFFFFF", "bg": "#333333" },
              "highlight": { "bg": "#FFE600", "fg": "#000000", "bold": true },
              "code": { "bg": "#1A1A1A" },
              "quote": { "bar": "#FFFFFF" },
              "gutter": { "fg": "textMuted", "current": "text" },
              "syntax": {
                "marker": "textMuted",
                "strikethrough": "textMuted",
                "frontmatter": "textMuted",
                "link": "accent",
                "code": "#FF9E96",
                "math": "#E0C4FF",
                "frontmatterKey": "#B8DAFF",
                "priority": "#FFC27A",
                "keyword": "#FFA0E8",
                "operator": "#FFC27A",
                "string": "#8CF0A0",
                "number": "#9AD7FF"
              }
            }
          },
          "options": [
            { "id": "boldFolders", "label": "theme.option.boldFolders", "type": "toggle", "default": true },
            { "id": "dimFolders", "label": "theme.option.dimFolders", "type": "folders", "default": [] }
          ]
        }
        """#

    static let studio = #"""
        {
          "id": "studio",
          "name": "Studio",
          "version": "1.0.0",
          "author": "Note62",
          "appearances": ["light", "dark"],
          "tokens": {
            "light": {
              "accent": "#2452B8",
              "background": "#F5F7FB",
              "chrome": "#E9EEF6",
              "text": "#141C2E",
              "textMuted": "#55627A",
              "heading": "text",
              "border": "#D3DBE8",
              "tag": { "fg": "accent", "bg": { "alpha": ["accent", 0] } },
              "date": { "fg": "#1D4496", "bg": { "alpha": ["accent", 0.12] } },
              "highlight": { "bg": "#FFE9A6", "fg": "#4A3600" },
              "syntax": {
                "marker": "textMuted",
                "strikethrough": "textMuted",
                "frontmatter": "textMuted",
                "link": "accent",
                "code": "#A3212B",
                "math": "#6A3BB5",
                "frontmatterKey": "accent",
                "priority": "#A8430A",
                "keyword": "#7A2E9E",
                "operator": "#A8430A",
                "string": "#1B6B3A",
                "number": "#0B6280"
              }
            },
            "dark": {
              "accent": "#7AA7FF",
              "background": "#0F1626",
              "chrome": "#131C30",
              "text": "#E6ECF8",
              "textMuted": "#93A1B8",
              "heading": "#FFFFFF",
              "border": "#243049",
              "tag": { "fg": "#8FB4FF", "bg": { "alpha": ["accent", 0] } },
              "date": { "fg": "#8FB4FF", "bg": { "alpha": ["accent", 0.2] } },
              "highlight": { "bg": "#4A3F10", "fg": "#FFE9A6" },
              "syntax": {
                "marker": "textMuted",
                "strikethrough": "textMuted",
                "frontmatter": "textMuted",
                "link": "#8FB4FF",
                "code": "#FF9D8A",
                "math": "#C8B0FF",
                "frontmatterKey": "#8FB4FF",
                "priority": "#FFB070",
                "keyword": "#D6A8FF",
                "operator": "#FFB070",
                "string": "#8EE0A0",
                "number": "#8FD0FF"
              }
            }
          },
          "options": [
            { "id": "boldFolders", "label": "theme.option.boldFolders", "type": "toggle", "default": false },
            { "id": "dimFolders", "label": "theme.option.dimFolders", "type": "folders", "default": [] },
            { "id": "headingRule", "label": "theme.option.headingRule", "type": "toggle", "default": false }
          ]
        }
        """#
}
