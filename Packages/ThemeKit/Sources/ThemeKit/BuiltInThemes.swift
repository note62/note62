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

    /// Berlin (id `studio`): a gray frame around a prominent page, white headings, light blue links and tags without a
    /// chip, a blue status bar.
    public static let studio: Theme = builtIn(BuiltInThemeSources.studio)

    /// A calm neutral window with a sidebar that goes from turquoise at the top to blue at the bottom.
    public static let ocean: Theme = builtIn(BuiltInThemeSources.ocean)

    /// A dark green ribbon beside mint panels, with orange for the prominent things. The first theme with a `style`.
    public static let copenhagen: Theme = builtIn(BuiltInThemeSources.copenhagen)

    /// The colors of a carnival (violet, pink, yellow and turquoise) in the shapes of Copenhagen.
    public static let rio: Theme = builtIn(BuiltInThemeSources.rio)

    /// A deep navy ribbon beside icy blue panels, with sky blue for the prominent things.
    public static let boston: Theme = builtIn(BuiltInThemeSources.boston)

    /// A burnt terracotta ribbon beside panels of warm sand, with Majorelle blue marks.
    public static let marrakesh: Theme = builtIn(BuiltInThemeSources.marrakesh)

    /// A dark burgundy ribbon beside pale rose-gray panels, with gold for the prominent things.
    public static let prague: Theme = builtIn(BuiltInThemeSources.prague)

    /// A blue-black basalt ribbon beside misty gray-green panels, with the yellow of lichen for the prominent things.
    public static let reykjavik: Theme = builtIn(BuiltInThemeSources.reykjavik)

    /// The built-in themes: Default, High contrast, then the cities by the alphabet: Berlin (id `studio`), Boston,
    /// Copenhagen, Kyoto (id `paper`), Lisbon (id `ocean`), Marrakesh, Prague, Reykjavik, Rio.
    /// All but Default and High contrast have the name of a city, the same in every language (#1676). The ids stay,
    /// so the chosen theme stays chosen.
    public static let builtIn: [Theme] = [
        note62, highContrast, studio, boston, copenhagen, paper, ocean, marrakesh, prague, reykjavik, rio,
    ]

    static func builtIn(_ source: String) -> Theme {
        do {
            return try ThemeParser.parse(Data(source.utf8), base: note62)
                .localizingBuiltIn()
        } catch {
            fatalError("A built-in theme is invalid: \(error)")
        }
    }
}

extension Theme {
    /// A built-in theme whose name is translated through `localizedName` (by the key `theme.name.<id>`).
    fileprivate func localizingBuiltIn() -> Theme {
        Theme(
            id: id, name: name, version: version, author: author, appearances: appearances, fonts: fonts,
            options: options, tokens: tokens, resolved: resolvedTokens, style: style,
            nameKey: "theme.name." + id, fixedVariables: Self.builtInFixedVariables[id] ?? [],
            schemaVersion: schemaVersion)
    }

    /// What the built-in themes decide themselves (docs/14); the values the themes had as options before: the
    /// chrome is not tinted. No theme draws a rule under H1 and H2. The look of callouts: Berlin draws the stripe
    /// (`--n62-opt-callout-stripe: 1`), the others the frame (the variable is not set, the preview takes 0).
    private static let builtInFixedVariables: [String: [String]] = [
        "note62": ["--n62-opt-tinted-chrome: 0;", "--n62-opt-chrome-amount: 0.1;"],
        "studio": ["--n62-opt-callout-stripe: 1;"],
    ]
}

/// The `theme.json` of the built-in themes. (Their display names are localized by the app by `id`.)
enum BuiltInThemeSources {
    static let note62 = #"""
        {
          "schemaVersion": 1,
          "id": "note62",
          "name": "Default",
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
          "fonts": { "ui": "system", "editor": "system-mono", "preview": "system" }
        }
        """#

    static let paper = #"""
        {
          "id": "paper",
          "name": "Kyoto",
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
          "fonts": { "editor": "system-serif", "preview": "system-serif" }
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
          }
        }
        """#

    static let studio = #"""
        {
          "id": "studio",
          "name": "Berlin",
          "version": "1.0.0",
          "author": "Note62",
          "appearances": ["light", "dark"],
          "tokens": {
            "light": {
              "accent": "#2F5DA8",
              "background": "#FFFFFF",
              "chrome": "#E4E4E4",
              "text": "#2D2D2D",
              "textMuted": "#5E5E5E",
              "heading": "text",
              "border": "#D0D0D0",
              "tag": { "fg": "accent", "bg": { "alpha": ["accent", 0] } },
              "date": { "fg": "#1D4496", "bg": { "alpha": ["accent", 0.12] } },
              "highlight": { "bg": "#FFE9A6", "fg": "#4A3600" },
              "gutter": { "fg": "#A5A5A5" },
              "syntax": {
                "marker": "#A5A5A5",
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
              },
              "rail": { "icon": "#828282", "iconActive": "text", "activeBg": "#D8D8D8" },
              "tree": {
                "dimFolder": "#ACACAC",
                "icon": "accent",
                "selection": { "bg": "#D1D7E3", "fg": "#2A55A0" }
              },
              "hover": { "bg": "#D8D8D8" },
              "noteBar": { "fg": "#6F6F6F", "icon": "#828282" },
              "inspector": { "bg": "chrome", "tabIcon": "#828282" },
              "statusBar": { "bg": "accent", "fg": "#FFFFFF" },
              "tab": { "active": { "indicator": "accent" } }
            },
            "dark": {
              "accent": "#81A9E2",
              "background": "#252525",
              "chrome": "#3E3E3E",
              "text": "#E1E1E1",
              "textMuted": "#AAAAAA",
              "heading": "#FFFFFF",
              "border": "#505050",
              "tag": { "fg": "#8FB4FF", "bg": { "alpha": ["accent", 0] } },
              "date": { "fg": "#8FB4FF", "bg": { "alpha": ["accent", 0.2] } },
              "highlight": { "bg": "#4A3F10", "fg": "#FFE9A6" },
              "gutter": { "fg": "#797979" },
              "syntax": {
                "marker": "#797979",
                "strikethrough": "textMuted",
                "frontmatter": "textMuted",
                "link": "#81A9E2",
                "code": "#FF9D8A",
                "math": "#C8B0FF",
                "frontmatterKey": "#8FB4FF",
                "priority": "#FFB070",
                "keyword": "#D6A8FF",
                "operator": "#FFB070",
                "string": "#8EE0A0",
                "number": "#8FD0FF"
              },
              "rail": { "icon": "#AFAFAF", "iconActive": "text", "activeBg": "#4E4E4E" },
              "tree": {
                "dimFolder": "#7D7D7D",
                "icon": "accent",
                "selection": { "bg": "#434D5F", "fg": "#A6C4F2" }
              },
              "hover": { "bg": "#4E4E4E" },
              "noteBar": { "fg": "#C0C0C0", "icon": "#AFAFAF" },
              "inspector": { "bg": "chrome", "tabIcon": "#AFAFAF" },
              "statusBar": { "bg": { "mix": ["accent", "#000000", 0.45] }, "fg": "#FFFFFF" },
              "tab": { "active": { "indicator": "accent" } }
            }
          }
        }
        """#

    static let ocean = #"""
        {
          "id": "ocean",
          "name": "Lisbon",
          "version": "1.0.0",
          "author": "Note62",
          "appearances": ["light", "dark"],
          "tokens": {
            "light": {
              "accent": "#0A6C98",
              "background": "#FBFDFE",
              "chrome": "#EEF6F9",
              "text": "#1B2A33",
              "textMuted": "#566973",
              "heading": "text",
              "border": "#D3E1E8",
              "selection": { "alpha": ["accent", 0.2] },
              "cursor": "accent",
              "tag": { "fg": "#0B5F6B", "bg": "#DDF0F3" },
              "date": { "fg": "#0B5F6B", "bg": "#DDF0F3" },
              "code": { "bg": "#EAF3F6" },
              "syntax": { "link": "accent" },
              "sidebar": { "bg": "#D8F1F4", "bgEnd": "#CBDDF7", "fg": "#12303F", "muted": "#46606F" },
              "rail": { "icon": "#46606F" },
              "tree": { "icon": "#0B6E99", "selection": { "bg": "#AFDCEB", "fg": "#0A4460" } },
              "tab": { "active": { "indicator": "accent" } },
              "inspector": { "bg": "#F3F9FB" }
            },
            "dark": {
              "accent": "#62C0E2",
              "background": "#192529",
              "chrome": "#152127",
              "text": "#DCE7EB",
              "textMuted": "#95A9B2",
              "heading": "text",
              "border": "#2B3B42",
              "selection": { "alpha": ["accent", 0.35] },
              "cursor": "accent",
              "tag": { "fg": "#8ADCE0", "bg": "#1D4148" },
              "date": { "fg": "#8ADCE0", "bg": "#1D4148" },
              "code": { "bg": "#223238" },
              "syntax": { "link": "accent" },
              "sidebar": { "bg": "#1B4550", "bgEnd": "#182A4A", "fg": "#E3F1F5", "muted": "#A3BECA" },
              "rail": { "icon": "#A3BECA" },
              "tree": { "icon": "#6CC7E4", "selection": { "bg": "#2A6076", "fg": "#FFFFFF" } },
              "tab": { "active": { "indicator": "accent" } },
              "inspector": { "bg": "#16222A" }
            }
          }
        }
        """#
}
