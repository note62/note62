import AgentKit
import AppKit
import IconKitUI
import SharedUI
import SwiftUI
import ThemeKit
import UniformTypeIdentifiers

/// ⌘V in the field of the message. Files on the clipboard (copied in the Finder or by a screenshot tool, which also
/// leaves their path as text) and image data are attached; anything else is pasted as text, as before. What to take
/// from the clipboard is decided by `ClipboardPasteDecision` (SharedUI).
@MainActor func pasteFromClipboard(into model: AgentPanelModel) {
    let board = NSPasteboard.general
    let urls =
        (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    let hasImageType = (board.types ?? []).contains { UTType($0.rawValue)?.conforms(to: .image) == true }
    let contents = ClipboardContents(
        fileURLs: urls, text: board.string(forType: .string), imageData: imageData(on: board),
        hasImageType: hasImageType)
    switch ClipboardPasteDecision.decide(contents) {
    case .attachFiles(let files): Task { await model.attachFiles(files) }
    case .attachImageData(let data):
        Task { await model.attachImages([.data(data, name: String(localized: "Pasted image"))]) }
    case .pasteText(let text): insertAsText(text, into: model)
    case .reportUnreadableImage: model.reportUnreadableImage()
    case .nothing: break
    }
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
                AppIconView(.close, size: 9)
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
