import MarkdownKit
import SwiftUI
import ThemeKit

/// The strip above the preview of a note that has images from the internet (#967, docs/04): they are blocked, and
/// the strip offers "Show" (this note, this time only) and "Download to Vault" (stores them as attachments and
/// rewrites the links). Nothing is fetched until a button is pressed.
struct RemoteImagesStrip: View {
    let session: VaultSession
    let note: OpenNote
    let host: PreviewHost
    let palette: ThemePalette

    /// How many different remote addresses the note has now (looked for a moment after the text stops changing).
    @State private var addresses = 0
    @State private var isShown = false
    @State private var isDownloading = false
    /// What the last download did; the strip keeps saying it while images remain.
    @State private var report: RemoteImageDownloadResult?

    private var canDownload: Bool {
        !session.isLockedPath(note.path)
            // an external file is shown under its bare name: that is not a path of the vault
            && session.externalFile == nil
    }

    var body: some View {
        // A stack and not a group: the handlers below stay on a view that is there while there is no remote image.
        VStack(spacing: 0) {
            if addresses != 0 || isDownloading {
                NoticeStrip(
                    tone: .info, message: message, detail: detail, actions: isDownloading ? [] : actions,
                    palette: palette)
            }
        }
        .task(id: note.text) {
            let text = note.text
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            addresses = await Task.detached(priority: .utility) {
                Set(RemoteImages.find(in: text).map(\.url)).count
            }.value
            isShown = host.isShowingRemoteImages(ofNote: note.path)
        }
        .onChange(of: note.path) {
            report = nil
            isShown = host.isShowingRemoteImages(ofNote: note.path)
        }
    }

    private var message: LocalizedStringKey {
        if isDownloading { return "Downloading the images…" }
        if isShown { return "The images from the internet are shown, this time only" }
        return "This note has images from the internet"
    }

    private var detail: Text? {
        guard let report, !isDownloading, report.downloaded < report.total else { return nil }
        return Text("\(report.downloaded) of \(report.total) images downloaded")
    }

    private var actions: [NoticeStrip.Action] {
        var result: [NoticeStrip.Action] = []
        if !isShown {
            result.append(
                NoticeStrip.Action(title: "Show") {
                    host.showRemoteImages(ofNote: note.path)
                    isShown = true
                })
        }
        if canDownload {
            result.append(NoticeStrip.Action(title: "Download to Vault") { download() })
        }
        return result
    }

    private func download() {
        isDownloading = true
        let path = note.path
        Task {
            let result = await session.downloadRemoteImages(inNote: path)
            isDownloading = false
            report = result
            addresses = Set(RemoteImages.find(in: note.text).map(\.url)).count
        }
    }
}
