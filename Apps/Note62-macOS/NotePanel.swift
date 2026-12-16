import SharedUI
import SwiftUI

/// The Note tab (docs/09): the data of the note itself, in two sections: its properties (the frontmatter) and its
/// info (where the file is, when it was made and changed, how big it is, whether it is encrypted).
struct NotePanel: View {
    let session: VaultSession

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "Note")
            if session.openNote != nil, !session.showsNonNote {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        PropertiesPanel(session: session)
                        InfoPanel(session: session)
                    }
                    .padding(.bottom, 8)
                }
            } else {
                PanelNoNote(session: session).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
