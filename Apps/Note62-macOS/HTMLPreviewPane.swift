import PreviewKit
import SharedUI
import SwiftUI

/// What the preview of an HTML file shows (#832): its colored source, or the page drawn without script and without the
/// network (``HTMLRenderer``). The choice is one for the whole app and is remembered.
enum HTMLPreviewMode: String {
    case source
    case rendered

    static let storageKey = "htmlPreviewMode"
}

/// The preview of an HTML file: the switch "Source / Render" above the source preview or the drawn page.
struct HTMLPreviewPane: View {
    let session: VaultSession
    let note: OpenNote
    let source: PreviewView
    @AppStorage(HTMLPreviewMode.storageKey) private var mode = HTMLPreviewMode.source
    @Environment(\.windowPalettes) private var palettes

    private var chrome: ChromePalette { palettes.palette(for: .noteBar(session.columnContent)) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                AppSegmentedControl(
                    options: [(HTMLPreviewMode.source, Text("Source")), (.rendered, Text("Render"))],
                    selection: $mode
                )
                .controlSize(.small)
                Spacer()
            }
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(chrome.areaBackground)
            .environment(\.chrome, chrome)
            switch mode {
            case .source: source
            case .rendered:
                HTMLRenderView(
                    html: note.text, path: note.path, vaultRoot: session.vault.rootURL,
                    protectedResources: session.protectedResourceLoader,
                    protectedResourcesAreAvailable: session.locks.state == .unlocked
                )
                // A picture of a journal goes from the page when the journal closes.
                .id(session.locks.journalRevision)
            }
        }
    }
}
