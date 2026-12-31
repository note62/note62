/// Copenhagen (docs/14): the first built-in theme of schema 2, with the shapes of a `style`.
extension BuiltInThemeSources {
    static let copenhagen = #"""
        {
          "schemaVersion": 2,
          "id": "copenhagen",
          "name": "Copenhagen",
          "version": "1.0.0",
          "author": "Note62",
          "appearances": ["light", "dark"],
          "tokens": {
            "light": {
              "accent": "#087A72",
              "background": "#FFFFFF",
              "text": "#1A2B2A",
              "textMuted": "#526C69",
              "heading": "text",
              "border": "#BFE0DB",
              "chrome": "#EAF6F4",
              "tag": { "fg": "#075E57", "bg": "#D2F7F2" },
              "date": { "fg": "tag.fg", "bg": "tag.bg" },
              "badge": { "fg": "tag.fg", "bg": "tag.bg" },
              "syntax": { "link": "accent", "priority": "#A83B08" },
              "rail": { "bg": "#014E48", "icon": "#DDF6F2", "iconActive": "prominent.fg", "activeBg": "prominent.bg" },
              "tabletRail": { "activeBg": "prominent.bg" },
              "sidebar": { "bg": "#DFFAF6", "fg": "#12302D", "muted": "#3F625E" },
              "tree": { "icon": "#0B7A72", "selection": { "bg": "#9FF1E8", "fg": "#073F3A", "stripe": "#07837A" } },
              "tabBar": { "bg": "#D3F1ED", "fg": "sidebar.muted" },
              "tab": { "active": { "indicator": "tree.selection.stripe" } },
              "inspector": { "bg": "#EAFCF9", "fg": "sidebar.fg", "tabIcon": "sidebar.muted" },
              "agent": { "composerBg": "#FFFFFF" },
              "statusBar": { "bg": "sidebar.bg", "fg": "sidebar.muted" },
              "prominent": { "bg": "#FFC98F", "fg": "#12302D" },
              "overdue": { "bg": "prominent.bg", "fg": "prominent.fg" },
              "state": { "dangerText": "#A82C1B" },
              "table": { "headBg": "#EAF6F4" },
              "checkbox": { "border": "#5F7C78" },
              "calendar": { "todayFg": "background", "entryBg": "#DDF3EF" },
              "control": { "bg": "#E3EFED" },
              "field": { "bg": "agent.composerBg" },
              "bottomBar": { "bg": "rail.bg", "icon": "rail.icon", "iconActive": "prominent.fg", "activeBg": "prominent.bg" }
            },
            "dark": {
              "accent": "#5FD6CB",
              "background": "#131B1A",
              "text": "#E4EEEC",
              "textMuted": "#9DB4B1",
              "heading": "text",
              "border": "#2B4643",
              "chrome": "#1C2A28",
              "tag": { "fg": "#A5F2E9", "bg": "#1B4843" },
              "date": { "fg": "tag.fg", "bg": "tag.bg" },
              "badge": { "fg": "tag.fg", "bg": "tag.bg" },
              "syntax": { "link": "accent", "priority": "#FFB070", "marker": "#8BA3A0", "strikethrough": "syntax.marker" },
              "rail": { "bg": "#01403B", "icon": "#CDEAE5", "iconActive": "prominent.fg", "activeBg": "prominent.bg" },
              "tabletRail": { "activeBg": "prominent.bg" },
              "sidebar": { "bg": "#132826", "fg": "#E2F1EE", "muted": "#A2BDB9" },
              "tree": { "icon": "#6FD9CE", "selection": { "bg": "#1D5750", "fg": "#E9FFFC", "stripe": "#5FD6CB" } },
              "tabBar": { "bg": "#0F211F", "fg": "sidebar.muted" },
              "tab": { "active": { "indicator": "tree.selection.stripe" } },
              "inspector": { "bg": "#152624", "fg": "sidebar.fg", "tabIcon": "sidebar.muted" },
              "agent": { "composerBg": "#0F1817" },
              "statusBar": { "bg": "sidebar.bg", "fg": "sidebar.muted" },
              "prominent": { "bg": "#FFBE82", "fg": "#12302D" },
              "overdue": { "bg": "prominent.bg", "fg": "prominent.fg" },
              "state": { "danger": "#FF8A7A", "dangerText": "#FFB3A3" },
              "table": { "headBg": "#1C2A28" },
              "checkbox": { "border": "#8FA9A5" },
              "calendar": { "todayFg": "background", "entryBg": "#1D3632" },
              "control": { "bg": "#223533" },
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
