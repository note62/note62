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
    let pictureData = board.data(forType: .png) ?? board.data(forType: .tiff)
    if sources.isEmpty, urls.isEmpty, text?.isEmpty ?? true, let pictureData {
        sources = [.data(pictureData, name: String(localized: "Pasted image"))]
    }
    guard !sources.isEmpty else {
        if let text { model.draft += text }
        return
    }
    Task { await model.attachImages(sources) }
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
