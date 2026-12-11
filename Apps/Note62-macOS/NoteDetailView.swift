import AppKit
import SharedUI
import SwiftUI

/// Middle column: the open note as read-only text. The editor and the preview replace it in later tasks.
struct NoteDetailView: View {
    let session: VaultSession

    var body: some View {
        switch session.note {
        case .none:
            ContentUnavailableView(
                "No note selected",
                systemImage: "doc.text",
                description: Text("Pick a note in the sidebar."))
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loaded(let path, let text):
            ReadOnlyTextView(text: text)
                .id(path)
        case .failed(_, let failure):
            ContentUnavailableView(
                "The note cannot be shown",
                systemImage: "exclamationmark.triangle",
                description: Text(Self.message(failure)))
        }
    }

    private static func message(_ failure: NoteFailure) -> String {
        switch failure {
        case .notFound: String(localized: "The note no longer exists.")
        case .notUTF8: String(localized: "The file is not valid UTF-8 text.")
        case .symbolicLink: String(localized: "The note is a symbolic link, which Note62 does not follow.")
        case .other(let message): message
        }
    }
}

/// A selectable, non-editable text view (`NSTextView` copes with long notes far better than `Text`).
struct ReadOnlyTextView: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.textContainerInset = NSSize(width: 24, height: 20)
        textView.setAccessibilityLabel(String(localized: "Note text"))
        textView.string = text
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView, textView.string != text else { return }
        textView.string = text
    }
}
