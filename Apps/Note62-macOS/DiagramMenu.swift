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

/// The items of "New Diagram": one for each language. A new file gets the name "Untitled", a skeleton and opens in
/// the editor (docs/05).
struct NewDiagramButtons: View {
    let session: VaultSession
    /// The folder of the new file, asked when an item is chosen.
    let folder: () -> String

    var body: some View {
        ForEach(DiagramFile.allCases, id: \.self) { language in
            Button(language.menuTitle) {
                let target = folder()
                Task { await session.createDiagram(language, named: String(localized: "Untitled"), in: target) }
            }
        }
    }
}
