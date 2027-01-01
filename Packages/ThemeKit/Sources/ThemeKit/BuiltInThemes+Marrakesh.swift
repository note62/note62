/// Marrakesh (docs/14, #1701): the shapes of Copenhagen with
/// a burnt terracotta ribbon beside panels of warm sand, with Majorelle blue marks.
extension BuiltInThemeSources {
    static let marrakesh = #"""
        {
          "schemaVersion": 2,
          "id": "marrakesh",
          "name": "Marrakesh",
          "version": "1.0.0",
          "author": "Note62",
          "appearances": ["light", "dark"],
          "tokens": {
            "light": {
              "accent": "#A34300",
              "background": "#FFFCF5",
              "text": "#33200F",
              "textMuted": "#70573F",
              "heading": "text",
              "border": "#E8D3AE",
              "chrome": "#FAF0DD",
              "tag": { "fg": "#8A3B12", "bg": "#FBE6C8" },
              "date": { "fg": "tag.fg", "bg": "tag.bg" },
              "badge": { "fg": "tag.fg", "bg": "tag.bg" },
              "syntax": { "link": "accent", "priority": "#A83208" },
              "rail": { "bg": "#86351B", "icon": "#FFE9D2", "iconActive": "prominent.fg", "activeBg": "prominent.bg" },
              "tabletRail": { "activeBg": "prominent.bg" },
              "sidebar": { "bg": "#F8EBD2", "fg": "#38230F", "muted": "#6B5138" },
              "tree": { "icon": "#A34A1C", "selection": { "bg": "#F6D08F", "fg": "#3D2408", "stripe": "#4440CC" } },
              "tabBar": { "bg": "#F0DDBC", "fg": "sidebar.muted" },
              "tab": { "active": { "indicator": "tree.selection.stripe" } },
              "inspector": { "bg": "#FCF4E4", "fg": "sidebar.fg", "tabIcon": "sidebar.muted" },
              "agent": { "composerBg": "#FFFFFF" },
              "statusBar": { "bg": "sidebar.bg", "fg": "sidebar.muted" },
              "prominent": { "bg": "#FFDFA0", "fg": "#2A31B4" },
              "overdue": { "bg": "#FFC252", "fg": "#33200F" },
              "state": { "dangerText": "#A3261A" },
              "code": { "bg": "#FAF0DD" },
              "table": { "headBg": "#FAF0DD" },
              "checkbox": { "border": "#8D7355" },
              "calendar": { "todayFg": "background", "entryBg": "#FAEFDA" },
              "control": { "bg": "#F3E8D3" },
              "field": { "bg": "agent.composerBg" },
              "bottomBar": { "bg": "rail.bg", "icon": "rail.icon", "iconActive": "prominent.fg", "activeBg": "prominent.bg" }
            },
            "dark": {
              "accent": "#FFB05E",
              "background": "#1C1510",
              "text": "#F6EADB",
              "textMuted": "#C5AD93",
              "heading": "text",
              "border": "#4E3A29",
              "chrome": "#291F17",
              "tag": { "fg": "#FFC999", "bg": "#523018" },
              "date": { "fg": "tag.fg", "bg": "tag.bg" },
              "badge": { "fg": "tag.fg", "bg": "tag.bg" },
              "syntax": { "link": "accent", "priority": "#FFB070", "marker": "#AD9276", "strikethrough": "syntax.marker" },
              "rail": { "bg": "#6F2B15", "icon": "#FBDFC8", "iconActive": "prominent.fg", "activeBg": "prominent.bg" },
              "tabletRail": { "activeBg": "prominent.bg" },
              "sidebar": { "bg": "#281D15", "fg": "#F6E8D6", "muted": "#C9B196" },
              "tree": { "icon": "#E8A070", "selection": { "bg": "#5E3D1C", "fg": "#FFF2DD", "stripe": "#9DA2FF" } },
              "tabBar": { "bg": "#20170F", "fg": "sidebar.muted" },
              "tab": { "active": { "indicator": "tree.selection.stripe" } },
              "inspector": { "bg": "#2B2018", "fg": "sidebar.fg", "tabIcon": "sidebar.muted" },
              "agent": { "composerBg": "#150F0B" },
              "statusBar": { "bg": "sidebar.bg", "fg": "sidebar.muted" },
              "prominent": { "bg": "#FFD48C", "fg": "#2A31B4" },
              "overdue": { "bg": "#FFC252", "fg": "#33200F" },
              "state": { "danger": "#FF8A7A", "dangerText": "#FFB3A3" },
              "code": { "bg": "#291F17" },
              "table": { "headBg": "#291F17" },
              "checkbox": { "border": "#AD9276" },
              "calendar": { "todayFg": "background", "entryBg": "#35271B" },
              "control": { "bg": "#382B1F" },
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
