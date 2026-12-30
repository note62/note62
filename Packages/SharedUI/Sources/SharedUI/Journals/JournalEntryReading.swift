import MarkdownKit
import SwiftUI
import ThemeKit
import VaultKit

// An entry opened from the timeline of the Mac is shown for reading (docs/09): the date and the place over the preview
// of the note, which leaves the properties out. The tab remembers that, so the mode of the window for other notes stays.

/// What the preview shows of an entry that is read.
struct JournalEntryReading: Equatable {
    let date: JournalDate
    let place: String
    /// The text without the properties. Empty lines stand for them, so every line of the preview is still the line of
    /// the note (a task that is ticked, a jump to the editor).
    let text: String

    /// `nil` when the note is no entry by its name.
    init?(path: String, text: String) {
        guard let name = JournalEntryName(fileName: VaultPath.name(of: path)) else { return nil }
        date = name.date
        let frontmatter = MarkdownDocument(text).frontmatter
        place = JournalEntryHeading.place(frontmatter)
        guard let end = frontmatter?.location.range.upperBound else {
            self.text = text
            return
        }
        let index = String.Index(utf16Offset: end, in: text)
        let lines = text[..<index].unicodeScalars.count { $0 == "\n" }
        self.text = String(repeating: "\n", count: lines) + text[index...]
    }
}

/// The date and the place over the text of an entry.
struct JournalEntryHeader: View {
    let reading: JournalEntryReading
    let palette: ThemePalette
    /// The side margin of the page of the preview (preview.css).
    private static let margin: CGFloat = 22

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: JournalText.heading(reading.date))
                .font(palette.font(18, .semibold))
                .foregroundStyle(palette.text)
                .accessibilityAddTraits(.isHeader)
            if !reading.place.isEmpty {
                Text(verbatim: reading.place).font(palette.font(13)).foregroundStyle(palette.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Self.margin)
        .padding(.top, ContentMetrics.topInset)
    }
}

extension VaultSession {
    /// Opens an entry of the timeline for reading, also one that a tab shows already.
    func openEntry(_ path: String, inNewTab: Bool = false) {
        open(path, inNewTab: inNewTab)
        guard tabShowing(path) == activeTabID else { return }
        setEntryMode(.preview)
    }

    /// The mode of the entry that was opened from the timeline; `nil` for every other note, which has the mode of the
    /// window.
    public var entryMode: ViewMode? {
        guard externalFile == nil, let current = activeTab?.history.current, current.view == nil,
            current.path == openNotePath
        else { return nil }
        return current.entryMode
    }

    /// The mode the window shows and its switch changes: `window` is the mode of all other notes.
    public func shownMode(_ window: Binding<ViewMode>) -> Binding<ViewMode> {
        Binding {
            self.entryMode ?? window.wrappedValue
        } set: { mode in
            if self.entryMode == nil { window.wrappedValue = mode } else { self.setEntryMode(mode) }
        }
    }

    private func setEntryMode(_ mode: ViewMode) {
        guard let index = activeTabIndex else { return }
        tabs[index].history.setEntryMode(mode)
        persistWorkspace()
    }
}
