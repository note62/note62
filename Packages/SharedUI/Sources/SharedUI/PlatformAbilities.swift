import Foundation
import VaultKit

/// What the app on this platform can show, so that no action leads nowhere. The Mac has views, tabs and an
/// editor for the data files; the iPhone and iPad have views but no tabs and no such editor (#1043), there a file is
/// looked at in Quick Look. A property of the
/// session, so that the tests (which run on the Mac) can play the other platform.
public struct PlatformAbilities: Sendable, Equatable {
    /// Saved views, boards and tables have a view of their own.
    public var showsViews: Bool
    /// An attachment or a data file opened by the session goes to ``VaultSession/attachmentOpener``.
    public var previewsFiles: Bool
    /// The window has tabs. Without them a view takes the place of the note in the history, so that Back returns.
    public var showsTabs: Bool

    public init(showsViews: Bool, previewsFiles: Bool, showsTabs: Bool = true) {
        self.showsViews = showsViews
        self.previewsFiles = previewsFiles
        self.showsTabs = showsTabs
    }

    public static var current: PlatformAbilities {
        #if os(macOS)
        PlatformAbilities(showsViews: true, previewsFiles: false)
        #else
        PlatformAbilities(showsViews: true, previewsFiles: true, showsTabs: false)
        #endif
    }
}

extension TreeItem {
    /// A file of source text: a diagram, a CSV or a data file.
    var isSourceFile: Bool { isDiagram || isCSV || isDataFile }
}

extension VaultSession {
    /// The CSS of the theme for the preview of the window. Where no view can be shown, the button "Open as a view"
    /// of a view block is not there.
    func previewCustomCSS(_ theme: String?) -> String? {
        guard !abilities.showsViews else { return theme }
        return (theme.map { $0 + "\n" } ?? "") + ".view-open { display: none !important; }"
    }

    /// Whether opening `path` shows a file in Quick Look and leaves the open note as it is: nothing has to come
    /// forward for it in the window.
    public func opensInViewer(_ path: String) -> Bool {
        abilities.previewsFiles && root.item(at: path)?.isAttachment == true
    }

    /// Hands the file at `path` to the app, when this platform looks at files that way; says whether it did. A job of
    /// a tab of the phone that is not on screen any more shows nothing.
    func openInViewer(_ path: String) -> Bool {
        guard opensInViewer(path), let item = root.item(at: path) else { return false }
        if OpenOwner.current?.isActive() ?? true { attachmentOpener?(item.id) }
        return true
    }
}
