import IconKit
import SwiftUI
import ThemeKit

/// The strip at a file or a folder whose readable files are in a protected folder (#1393, docs/16): it says so and
/// offers to encrypt them. Empty when there are none.
public struct ReadableFilesStrip: View {
    let session: VaultSession
    let path: String
    let palette: ThemePalette?

    @Environment(\.themePalette) private var environmentPalette
    @State private var isProtecting = false
    /// Why some files stayed readable after "Protect".
    @State private var kept: String?

    public init(session: VaultSession, path: String, palette: ThemePalette? = nil) {
        self.session = session
        self.path = path
        self.palette = palette
    }

    public var body: some View {
        let count = session.readableInProtected(path).count
        if count > 0 {
            NoticeStrip(
                tone: .warning, message: "Not encrypted in a protected folder",
                detail: kept.map { Text(verbatim: $0) } ?? Text("Readable files: \(count)"),
                actions: isProtecting ? [] : [NoticeStrip.Action(title: "Protect") { protect() }],
                palette: palette ?? environmentPalette)
        }
    }

    private func protect() {
        isProtecting = true
        Task {
            kept = await session.protectReadable(path)
            isProtecting = false
        }
    }
}

/// The strip of the folder that is selected in the tree of the Mac.
public struct SelectedFolderReadableStrip: View {
    let session: VaultSession

    public init(session: VaultSession) { self.session = session }

    public var body: some View {
        if let path = session.selection, session.root.item(at: path)?.isFolder == true {
            ReadableFilesStrip(session: session, path: path).id(path)
        }
    }
}

/// The menu item that does what the button of the strip does; `report` gets the sentence about the files that stay
/// readable.
public struct ProtectReadableButton: View {
    let session: VaultSession
    let path: String
    let report: (String) -> Void

    public init(session: VaultSession, path: String, report: @escaping (String) -> Void = { _ in }) {
        self.session = session
        self.path = path
        self.report = report
    }

    public var body: some View {
        if !session.readableInProtected(path).isEmpty {
            Button {
                Task {
                    if let message = await session.protectReadable(path) { report(message) }
                }
            } label: {
                Label("Protect Readable Files", icon: .lock)
            }
        }
    }
}
