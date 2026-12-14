import AgentKit
import AppKit
import SharedUI
import SwiftUI
import ThemeKit
import UniformTypeIdentifiers

/// ⌘V with an image on the clipboard (the data of a screenshot, or an image file copied in the Finder) attaches it
/// to the message. What is not an image is pasted as text, as before. A clipboard that also holds text (a table
/// copied from a spreadsheet carries a picture of it) pastes the text.
@MainActor func pasteFromClipboard(into model: AgentPanelModel) {
    let board = NSPasteboard.general
    let text = board.string(forType: .string)
    let urls =
        (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    // A protected file is no image by its name, but it is refused with a message, not pasted as a path.
    let candidates = urls.filter {
        $0.pathExtension.lowercased() == "n62lock"
            || UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true
    }
    var sources: [AgentImageSource] = candidates.map { .file($0) }
    if sources.isEmpty, urls.isEmpty, text?.isEmpty ?? true {
        if let pictureData = imageData(on: board) {
            sources = [.data(pictureData, name: String(localized: "Pasted image"))]
        } else {
            // An image the system hands out in no form that can be read: said, not swallowed.
            model.reportUnreadableImage()
            return
        }
    }
    guard !sources.isEmpty else {
        insertAsText(text ?? urls.map(\.path).joined(separator: "\n"), into: model)
        return
    }
    Task { await model.attachImages(sources) }
}

/// The bytes of an image on the clipboard in any form: PNG and TIFF first (what screenshots carry), then JPEG, HEIC,
/// GIF and every other type that is an image. `AgentImageIntake` decides what it can make of them.
private func imageData(on board: NSPasteboard) -> Data? {
    let types = board.types ?? []
    let images = types.filter { UTType($0.rawValue)?.conforms(to: .image) == true }
    let preferred = [NSPasteboard.PasteboardType.png, .tiff].filter(images.contains)
    for type in preferred + images.filter({ !preferred.contains($0) }) {
        if let data = board.data(forType: type), !data.isEmpty { return data }
    }
    return nil
}

/// Puts the text where the person pastes it: at the caret or over the selection of the field being edited (its field
/// editor is the first responder). Without one the text goes to the end of the draft.
@MainActor private func insertAsText(_ text: String, into model: AgentPanelModel) {
    guard !text.isEmpty else { return }
    if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isEditable {
        editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    } else {
        model.draft += text
    }
}

/// An attached image: its thumbnail with a button to take it off.
struct ImageAttachmentChip: View {
    let image: AgentImage
    let remove: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let picture = NSImage(data: image.data) {
                    Image(nsImage: picture).resizable().scaledToFill()
                } else {
                    chrome.accentSoft
                }
            }
            .frame(width: 56, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(chrome.border))
            Button(action: remove) {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                    .foregroundStyle(chrome.accentText)
                    .frame(width: 16, height: 16)
                    .background(chrome.accentSoft, in: Circle())
            }
            .buttonStyle(.plain)
            .padding(3)
            .help(Text("Remove the image"))
            .accessibilityLabel(Text("Remove the image"))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(image.name))
    }
}
