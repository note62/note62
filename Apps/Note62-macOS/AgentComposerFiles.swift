import AgentKit
import AppKit
import IconKitUI
import SharedUI
import SwiftUI
import ThemeKit

/// The button "Attach a file…": the system open panel, any number of files of any type.
@MainActor func chooseFilesToAttach(for model: AgentPanelModel) {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = false
    panel.canChooseFiles = true
    panel.message = String(localized: "Choose files to attach to the message")
    guard panel.runModal() == .OK else { return }
    let urls = panel.urls
    Task { await model.attachFiles(urls) }
}

/// Files dropped on the field of the message (from the Finder; a folder is refused with a message).
@MainActor func dropFiles(_ urls: [URL], into model: AgentPanelModel) -> Bool {
    let files = urls.filter(\.isFileURL)
    guard !files.isEmpty else { return false }
    Task { await model.attachFiles(files) }
    return true
}

private func sizeText(_ bytes: Int) -> String {
    Int64(bytes).formatted(.byteCount(style: .file))
}

/// An attached file: the icon of its type, the name and the size, with a button to take it off.
struct FileAttachmentChip: View {
    let file: AgentFile
    let remove: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(spacing: 6) {
            AppIconView(.file, size: 11).accessibilityHidden(true)
            Text(file.name).chromeFont(10.5, .semibold).lineLimit(1).truncationMode(.middle)
            Text(sizeText(file.data.count)).chromeFont(10).foregroundStyle(chrome.muted)
            Button(action: remove) { AppIconView(.close, size: 9) }
                .buttonStyle(.plain)
                .help(Text("Remove the file"))
                .accessibilityLabel(Text("Remove the file"))
        }
        .foregroundStyle(chrome.accentText)
        .padding(.horizontal, 8)
        .frame(height: 22)
        .frame(maxWidth: 220)
        .background(chrome.accentSoft, in: Capsule())
        .accessibilityElement(children: .contain)
    }
}

/// The attachments of a sent message in the transcript. Only the name, the type and the size are kept, so a message
/// restored from the history shows them as unavailable.
struct SentAttachmentsLine: View {
    let attachments: [AgentAttachmentInfo]
    let isAvailable: Bool
    @Environment(\.chrome) private var chrome

    var body: some View {
        if !attachments.isEmpty {
            VStack(alignment: .trailing, spacing: 2) {
                ForEach(Array(attachments.enumerated()), id: \.offset) { _, info in
                    HStack(spacing: 4) {
                        AppIconView(.file, size: 10).accessibilityHidden(true)
                        Text("\(info.name) · \(sizeText(info.byteCount))").lineLimit(1).truncationMode(.middle)
                        if !isAvailable { Text("Unavailable attachment").italic() }
                    }
                    .chromeFont(10.5).foregroundStyle(chrome.muted)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}
