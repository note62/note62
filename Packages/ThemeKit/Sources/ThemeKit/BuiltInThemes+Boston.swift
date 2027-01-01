/// Boston (docs/14, #1701): the shapes of Copenhagen with
/// a deep navy ribbon beside icy blue panels, with sky blue for the prominent things;
/// the active item of the ribbon runs from edge to edge (#1716).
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
              "accent": "#1A5FC4",
              "background": "#FFFFFF",
              "text": "#16243A",
              "textMuted": "#50617A",
              "heading": "text",
              "border": "#C6D6E8",
              "chrome": "#EAF1F9",
              "tag": { "fg": "#17498A", "bg": "#DCEAFA" },
              "date": { "fg": "tag.fg", "bg": "tag.bg" },
              "badge": { "fg": "tag.fg", "bg": "tag.bg" },
              "syntax": { "link": "accent", "priority": "#A3202E" },
              "rail": { "bg": "#12284C", "icon": "#DCE8F7", "iconActive": "prominent.fg", "activeBg": "prominent.bg" },
              "tabletRail": { "activeBg": "prominent.bg" },
              "sidebar": { "bg": "#E6EFF9", "fg": "#14233B", "muted": "#4A5D78" },
              "tree": { "icon": "#2A5FA5", "selection": { "bg": "#C3DAF5", "fg": "#0F2A52", "stripe": "#2272DE" } },
              "tabBar": { "bg": "#D6E3F2", "fg": "sidebar.muted" },
              "tab": { "active": { "indicator": "tree.selection.stripe" } },
              "inspector": { "bg": "#F0F6FC", "fg": "sidebar.fg", "tabIcon": "sidebar.muted" },
              "agent": { "composerBg": "#FFFFFF" },
              "statusBar": { "bg": "sidebar.bg", "fg": "sidebar.muted" },
              "prominent": { "bg": "#8FCBFF", "fg": "#0B2347" },
              "overdue": { "bg": "#F8D3D6", "fg": "#96192A" },
              "state": { "dangerText": "#A3202E" },
              "code": { "bg": "#EAF1F9" },
              "table": { "headBg": "#EAF1F9" },
              "checkbox": { "border": "#62758F" },
              "calendar": { "todayFg": "background", "entryBg": "#E8F0FA" },
              "control": { "bg": "#E4EBF4" },
              "field": { "bg": "agent.composerBg" },
              "bottomBar": { "bg": "rail.bg", "icon": "rail.icon", "iconActive": "prominent.fg", "activeBg": "prominent.bg" }
            },
            "dark": {
              "accent": "#8EC2FF",
              "background": "#111825",
              "text": "#E6EDF7",
              "textMuted": "#9FB0C8",
              "heading": "text",
              "border": "#2A3C58",
              "chrome": "#1A2536",
              "tag": { "fg": "#A9CDFB", "bg": "#1C3A63" },
              "date": { "fg": "tag.fg", "bg": "tag.bg" },
              "badge": { "fg": "tag.fg", "bg": "tag.bg" },
              "syntax": { "link": "accent", "priority": "#FFA3A9", "marker": "#8DA0BC", "strikethrough": "syntax.marker" },
              "rail": { "bg": "#17366B", "icon": "#D3E2F7", "iconActive": "prominent.fg", "activeBg": "prominent.bg" },
              "tabletRail": { "activeBg": "prominent.bg" },
              "sidebar": { "bg": "#15223A", "fg": "#E4EDFA", "muted": "#A3B6D2" },
              "tree": { "icon": "#86B4F0", "selection": { "bg": "#26477A", "fg": "#F2F7FF", "stripe": "#7CBBFF" } },
              "tabBar": { "bg": "#0F192B", "fg": "sidebar.muted" },
              "tab": { "active": { "indicator": "tree.selection.stripe" } },
              "inspector": { "bg": "#172338", "fg": "sidebar.fg", "tabIcon": "sidebar.muted" },
              "agent": { "composerBg": "#0D131E" },
              "statusBar": { "bg": "sidebar.bg", "fg": "sidebar.muted" },
              "prominent": { "bg": "#8FCBFF", "fg": "#0B2347" },
              "overdue": { "bg": "#64263A", "fg": "#FFC9CE" },
              "state": { "danger": "#FF8A93", "dangerText": "#FFB5BA" },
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
            "ribbon": { "width": 90, "labelSize": 11, "iconSize": 18, "item": "full" },
            "toolbar": { "from": "sidebar" },
            "statusBar": "panels",
            "selection": "stripe",
            "newButton": "filled"
          }
        }
        """#
}
