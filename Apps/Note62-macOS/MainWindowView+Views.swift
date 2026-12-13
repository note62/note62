import SharedUI
import SwiftUI

extension MainWindowView {
    /// The board and the calendar of tasks of the Tasks section, a command for each kind of new view and one for each
    /// saved view (docs/18).
    var viewCommands: [PaletteCommand] {
        let fixed = [
            PaletteCommand(id: "taskBoard", title: String(localized: "Kanban Board of Tasks")) {
                session.openFixedView(.taskBoard)
            },
            PaletteCommand(id: "taskCalendar", title: String(localized: "Calendar of Tasks")) {
                session.openFixedView(.calendar)
            },
        ]
        let new = NewViewKind.allCases.map { kind in
            PaletteCommand(id: "newView." + kind.rawValue, title: ViewText.title(of: kind)) {
                session.openNewView(kind)
            }
        }
        let saved = session.savedViews.map { item in
            PaletteCommand(
                id: "view." + item.name, title: String(localized: "View: \(item.name)"), isEnabled: item.isReadable
            ) {
                session.openSavedView(item.name)
            }
        }
        return fixed + new + saved
    }
}
