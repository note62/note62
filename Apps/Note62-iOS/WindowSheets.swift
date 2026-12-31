import SharedUI
import SwiftUI

/// The sheets of the settings and of the synchronization, which the toolbars and menus of the columns open. The window
/// presents them: work goes on in them (the conversion of a vault), and a column that is rebuilt, or a toolbar that
/// goes away when a narrow window shows another column, must not take it along.
@MainActor @Observable
final class WindowSheets {
    enum Sheet: Hashable, Identifiable {
        case sync
        case settings(start: SettingsSheet.Page?)

        var id: Self { self }
    }

    var shown: Sheet?
}

extension View {
    /// Presents what `sheets` asks for.
    func windowSheets(_ sheets: WindowSheets, session: VaultSession) -> some View {
        sheet(item: Bindable(sheets).shown) { sheet in
            Group {
                switch sheet {
                case .sync: SyncSheet(session: session)
                case .settings(let start): SettingsSheet(session: session, start: start)
                }
            }
            .onDialogPalette()
        }
        .environment(sheets)
    }
}
