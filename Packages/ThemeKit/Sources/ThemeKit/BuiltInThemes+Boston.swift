/// Boston (docs/14, #1701): the shapes of Copenhagen with
/// a deep navy ribbon beside icy blue panels, with coral for the prominent things.
extension BuiltInThemeSources {
    static let boston = #"""
        {
          "schemaVersion": 2,
          "id": "boston",
          "name": "Boston",
          "version": "1.0.0",
          "author": "Note62",
          "appearances": ["light", "dark"],
          "tokens": {
            "light": {
              "accent": "#C0392B",
              "background": "#FFFFFF",
              "text": "#16243A",
              "textMuted": "#50617A",
              "heading": "text",
              "border": "#C6D6E8",
              "chrome": "#EAF1F9",
              "tag": { "fg": "#17498A", "bg": "#DCEAFA" },
              "date": { "fg": "tag.fg", "bg": "tag.bg" },
              "badge": { "fg": "tag.fg", "bg": "tag.bg" },
              "syntax": { "link": "accent", "priority": "#A83208" },
              "rail": { "bg": "#12284C", "icon": "#DCE8F7", "iconActive": "prominent.fg", "activeBg": "prominent.bg" },
              "tabletRail": { "activeBg": "prominent.bg" },
              "sidebar": { "bg": "#E6EFF9", "fg": "#14233B", "muted": "#4A5D78" },
              "tree": { "icon": "#2A5FA5", "selection": { "bg": "#C3DAF5", "fg": "#0F2A52", "stripe": "#D8412F" } },
              "tabBar": { "bg": "#D6E3F2", "fg": "sidebar.muted" },
              "tab": { "active": { "indicator": "tree.selection.stripe" } },
              "inspector": { "bg": "#F0F6FC", "fg": "sidebar.fg", "tabIcon": "sidebar.muted" },
              "agent": { "composerBg": "#FFFFFF" },
              "statusBar": { "bg": "sidebar.bg", "fg": "sidebar.muted" },
              "prominent": { "bg": "#FF9180", "fg": "#2A0D0A" },
              "overdue": { "bg": "prominent.bg", "fg": "prominent.fg" },
              "state": { "dangerText": "#A82C1B" },
              "code": { "bg": "#EAF1F9" },
              "table": { "headBg": "#EAF1F9" },
              "checkbox": { "border": "#62758F" },
              "calendar": { "todayFg": "background", "entryBg": "#E8F0FA" },
              "control": { "bg": "#E4EBF4" },
              "field": { "bg": "agent.composerBg" },
              "bottomBar": { "bg": "rail.bg", "icon": "rail.icon", "iconActive": "prominent.fg", "activeBg": "prominent.bg" }
            },
            "dark": {
              "accent": "#FF9C8F",
              "background": "#111825",
              "text": "#E6EDF7",
              "textMuted": "#9FB0C8",
              "heading": "text",
              "border": "#2A3C58",
              "chrome": "#1A2536",
              "tag": { "fg": "#A9CDFB", "bg": "#1C3A63" },
              "date": { "fg": "tag.fg", "bg": "tag.bg" },
              "badge": { "fg": "tag.fg", "bg": "tag.bg" },
              "syntax": { "link": "accent", "priority": "#FFB070", "marker": "#8DA0BC", "strikethrough": "syntax.marker" },
              "rail": { "bg": "#17366B", "icon": "#D3E2F7", "iconActive": "prominent.fg", "activeBg": "prominent.bg" },
              "tabletRail": { "activeBg": "prominent.bg" },
              "sidebar": { "bg": "#15223A", "fg": "#E4EDFA", "muted": "#A3B6D2" },
              "tree": { "icon": "#86B4F0", "selection": { "bg": "#26477A", "fg": "#F2F7FF", "stripe": "#FF8D7D" } },
              "tabBar": { "bg": "#0F192B", "fg": "sidebar.muted" },
              "tab": { "active": { "indicator": "tree.selection.stripe" } },
              "inspector": { "bg": "#172338", "fg": "sidebar.fg", "tabIcon": "sidebar.muted" },
              "agent": { "composerBg": "#0D131E" },
              "statusBar": { "bg": "sidebar.bg", "fg": "sidebar.muted" },
              "prominent": { "bg": "#FF9180", "fg": "#2A0D0A" },
              "overdue": { "bg": "prominent.bg", "fg": "prominent.fg" },
              "state": { "danger": "#FF8A7A", "dangerText": "#FFB3A3" },
              "code": { "bg": "#1A2536" },
              "table": { "headBg": "#1A2536" },
              "checkbox": { "border": "#8DA0BC" },
              "calendar": { "todayFg": "background", "entryBg": "#1B2C47" },
              "control": { "bg": "#202D42" },
              "field": { "bg": "agent.composerBg" },
              "bottomBar": { "bg": "rail.bg", "icon": "rail.icon", "iconActive": "prominent.fg", "activeBg": "prominent.bg" }
            }
          },
          "style": {
            "ribbon": { "width": 90, "labelSize": 11, "iconSize": 18, "item": "tile" },
            "toolbar": { "from": "sidebar" },
            "statusBar": "panels",
            "selection": "stripe",
            "newButton": "filled"
          }
        }
        """#
}
