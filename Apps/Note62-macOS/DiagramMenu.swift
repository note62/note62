import SharedUI
import SwiftUI
import VaultKit

extension DiagramFile {
    /// The name of the language in the menus "New Diagram".
    var menuTitle: LocalizedStringKey {
        switch self {
        case .mermaid: "Mermaid Diagram"
        case .plantuml: "PlantUML Diagram"
        }
    }

    var paletteTitle: String {
        switch self {
        case .mermaid: String(localized: "New Mermaid Diagram")
        case .plantuml: String(localized: "New PlantUML Diagram")
        }
    }
}

/// The items of "New Diagram": one for each language. The dialog asks for the name (suggesting "Untitled"); the new
/// file gets a skeleton and opens in the editor (docs/05).
struct NewDiagramButtons: View {
    let session: VaultSession
    /// The dialog of the window the item belongs to.
    let newItem: Binding<NewItemModel?>?
    /// The folder of the new file, asked when an item is chosen.
    let folder: () -> String

    var body: some View {
        ForEach(DiagramFile.allCases, id: \.self) { language in
            Button(language.menuTitle) {
                newItem?.wrappedValue = session.newItemModel(.diagram(language), in: folder())
            }
        }
    }
}
