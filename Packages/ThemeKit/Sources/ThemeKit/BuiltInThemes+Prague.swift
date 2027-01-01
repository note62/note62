/// Prague (docs/14, #1701): the shapes of Copenhagen with
/// a dark burgundy ribbon beside pale rose-gray panels, with gold for the prominent things.
extension BuiltInThemeSources {
    static let prague = #"""
        {
          "schemaVersion": 2,
          "id": "prague",
          "name": "Prague",
          "version": "1.0.0",
          "author": "Note62",
          "appearances": ["light", "dark"],
          "tokens": {
            "light": {
              "accent": "#A62B26",
              "background": "#FFFEFE",
              "text": "#2B1A1C",
              "textMuted": "#6A5558",
              "heading": "text",
              "border": "#DECFD1",
              "chrome": "#F4EEEE",
              "tag": { "fg": "#7A2233", "bg": "#F5E0E2" },
              "date": { "fg": "tag.fg", "bg": "tag.bg" },
              "badge": { "fg": "tag.fg", "bg": "tag.bg" },
              "syntax": { "link": "accent", "priority": "#A83208" },
              "rail": { "bg": "#571222", "icon": "#F6E1E4", "iconActive": "prominent.fg", "activeBg": "prominent.bg" },
              "tabletRail": { "activeBg": "prominent.bg" },
              "sidebar": { "bg": "#EFE8E7", "fg": "#2F1C1F", "muted": "#665053" },
              "tree": { "icon": "#8A3346", "selection": { "bg": "#E8C6CA", "fg": "#431019", "stripe": "#A62B26" } },
              "tabBar": { "bg": "#E5D9DA", "fg": "sidebar.muted" },
              "tab": { "active": { "indicator": "tree.selection.stripe" } },
              "inspector": { "bg": "#F7F2F2", "fg": "sidebar.fg", "tabIcon": "sidebar.muted" },
              "agent": { "composerBg": "#FFFFFF" },
              "statusBar": { "bg": "sidebar.bg", "fg": "sidebar.muted" },
              "prominent": { "bg": "#EFC04F", "fg": "#331D05" },
              "overdue": { "bg": "prominent.bg", "fg": "prominent.fg" },
              "state": { "dangerText": "#A3261A" },
              "code": { "bg": "#F4EEEE" },
              "table": { "headBg": "#F4EEEE" },
              "checkbox": { "border": "#897376" },
              "calendar": { "todayFg": "background", "entryBg": "#F7ECED" },
              "control": { "bg": "#EEE6E7" },
              "field": { "bg": "agent.composerBg" },
              "bottomBar": { "bg": "rail.bg", "icon": "rail.icon", "iconActive": "prominent.fg", "activeBg": "prominent.bg" }
            },
            "dark": {
              "accent": "#FF9A8C",
              "background": "#1A1516",
              "text": "#F3E9EA",
              "textMuted": "#BDA9AC",
              "heading": "text",
              "border": "#463639",
              "chrome": "#261F20",
              "tag": { "fg": "#F8B9C0", "bg": "#4D232B" },
              "date": { "fg": "tag.fg", "bg": "tag.bg" },
              "badge": { "fg": "tag.fg", "bg": "tag.bg" },
              "syntax": { "link": "accent", "priority": "#FFB070", "marker": "#A68D91", "strikethrough": "syntax.marker" },
              "rail": { "bg": "#5C1524", "icon": "#F6DCE0", "iconActive": "prominent.fg", "activeBg": "prominent.bg" },
              "tabletRail": { "activeBg": "prominent.bg" },
              "sidebar": { "bg": "#251D1F", "fg": "#F3E7E8", "muted": "#C2ADB0" },
              "tree": { "icon": "#E59AA6", "selection": { "bg": "#5C2833", "fg": "#FFEDEF", "stripe": "#F47C6C" } },
              "tabBar": { "bg": "#1D1617", "fg": "sidebar.muted" },
              "tab": { "active": { "indicator": "tree.selection.stripe" } },
              "inspector": { "bg": "#282022", "fg": "sidebar.fg", "tabIcon": "sidebar.muted" },
              "agent": { "composerBg": "#130F10" },
              "statusBar": { "bg": "sidebar.bg", "fg": "sidebar.muted" },
              "prominent": { "bg": "#EABB50", "fg": "#331D05" },
              "overdue": { "bg": "prominent.bg", "fg": "prominent.fg" },
              "state": { "danger": "#FF8A7A", "dangerText": "#FFB3A3" },
              "code": { "bg": "#261F20" },
              "table": { "headBg": "#261F20" },
              "checkbox": { "border": "#A68D91" },
              "calendar": { "todayFg": "background", "entryBg": "#32262A" },
              "control": { "bg": "#33282A" },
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
