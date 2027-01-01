/// Reykjavik (docs/14, #1701): the shapes of Copenhagen with
/// a blue-black basalt ribbon beside misty gray-green panels, with the yellow of lichen for the prominent things
/// and the selected row; the active item of the ribbon runs from edge to edge (#1716).
extension BuiltInThemeSources {
    static let reykjavik = #"""
        {
          "schemaVersion": 2,
          "id": "reykjavik",
          "name": "Reykjavik",
          "version": "1.0.0",
          "author": "Note62",
          "appearances": ["light", "dark"],
          "tokens": {
            "light": {
              "accent": "#0B6A80",
              "background": "#FDFEFE",
              "text": "#1B2729",
              "textMuted": "#53625F",
              "heading": "text",
              "border": "#CBD6CC",
              "chrome": "#EDF1EB",
              "tag": { "fg": "#0B5A6C", "bg": "#D5EFF4" },
              "date": { "fg": "tag.fg", "bg": "tag.bg" },
              "badge": { "fg": "tag.fg", "bg": "tag.bg" },
              "syntax": { "link": "accent", "priority": "#A83208" },
              "rail": { "bg": "#0E1B24", "icon": "#D9E5E6", "iconActive": "prominent.fg", "activeBg": "prominent.bg" },
              "tabletRail": { "activeBg": "prominent.bg" },
              "sidebar": { "bg": "#E5EBE2", "fg": "#1D2A28", "muted": "#4F5E59" },
              "tree": { "icon": "#4C6B60", "selection": { "bg": "prominent.bg", "fg": "prominent.fg", "stripe": "#5C6212" } },
              "tabBar": { "bg": "#D7DFD3", "fg": "sidebar.muted" },
              "tab": { "active": { "indicator": "#0B7F98" } },
              "inspector": { "bg": "#EFF3ED", "fg": "sidebar.fg", "tabIcon": "sidebar.muted" },
              "agent": { "composerBg": "#FFFFFF" },
              "statusBar": { "bg": "sidebar.bg", "fg": "sidebar.muted" },
              "prominent": { "bg": "#D5DB52", "fg": "#22260A" },
              "overdue": { "bg": "prominent.bg", "fg": "prominent.fg" },
              "state": { "dangerText": "#A82C1B" },
              "code": { "bg": "#EDF1EB" },
              "table": { "headBg": "#EDF1EB" },
              "checkbox": { "border": "#6B7B76" },
              "calendar": { "todayFg": "background", "entryBg": "#E6F2F2" },
              "control": { "bg": "#E6EBE4" },
              "field": { "bg": "agent.composerBg" },
              "bottomBar": { "bg": "rail.bg", "icon": "rail.icon", "iconActive": "prominent.fg", "activeBg": "prominent.bg" }
            },
            "dark": {
              "accent": "#7FDDEC",
              "background": "#10171A",
              "text": "#E5EDEC",
              "textMuted": "#9FB0AD",
              "heading": "text",
              "border": "#324240",
              "chrome": "#1B2524",
              "tag": { "fg": "#A5E7F2", "bg": "#17424D" },
              "date": { "fg": "tag.fg", "bg": "tag.bg" },
              "badge": { "fg": "tag.fg", "bg": "tag.bg" },
              "syntax": { "link": "accent", "priority": "#FFB070", "marker": "#8B9D98", "strikethrough": "syntax.marker" },
              "rail": { "bg": "#050B10", "icon": "#C9D8D9", "iconActive": "prominent.fg", "activeBg": "prominent.bg" },
              "tabletRail": { "activeBg": "prominent.bg" },
              "sidebar": { "bg": "#1D2825", "fg": "#E3ECE7", "muted": "#A7B8B0" },
              "tree": { "icon": "#9DC0B0", "selection": { "bg": "#4F4E0E", "fg": "#FAFBDF", "stripe": "prominent.bg" } },
              "tabBar": { "bg": "#141C1B", "fg": "sidebar.muted" },
              "tab": { "active": { "indicator": "#5FD0E3" } },
              "inspector": { "bg": "#1F2A28", "fg": "sidebar.fg", "tabIcon": "sidebar.muted" },
              "agent": { "composerBg": "#0B1113" },
              "statusBar": { "bg": "sidebar.bg", "fg": "sidebar.muted" },
              "prominent": { "bg": "#D0D75A", "fg": "#22260A" },
              "overdue": { "bg": "prominent.bg", "fg": "prominent.fg" },
              "state": { "danger": "#FF8A7A", "dangerText": "#FFB3A3" },
              "code": { "bg": "#1B2524" },
              "table": { "headBg": "#1B2524" },
              "checkbox": { "border": "#8B9D98" },
              "calendar": { "todayFg": "background", "entryBg": "#1C3034" },
              "control": { "bg": "#26332F" },
              "field": { "bg": "agent.composerBg" },
              "bottomBar": { "bg": "rail.bg", "icon": "rail.icon", "iconActive": "prominent.fg", "activeBg": "prominent.bg" }
            }
          },
          "style": {
            "ribbon": { "width": 90, "labelSize": 11, "iconSize": 18, "item": "full" },
            "toolbar": { "from": "sidebar" },
            "statusBar": "panels",
            "selection": "stripe",
            "newButton": "filled"
          }
        }
        """#
}
