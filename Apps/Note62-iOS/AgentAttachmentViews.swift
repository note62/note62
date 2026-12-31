import AgentKit
import PhotosUI
import SharedUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The button of the composer that attaches to the message (docs/08): the photo library, the camera, a file and the
/// image on the clipboard. What is offered and what is refused is decided by the model (`SharedUI`); this only asks
/// and loads. There is no button when nothing can be attached.
struct AgentAttachButton: View {
    let model: AgentPanelModel

    @State private var hasPastedImage = false
    @State private var choosingPhotos = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var takingPhoto = false
    @State private var importing = false

    var body: some View {
        let sources = model.attachmentSources(
            .iOS, hasCamera: CameraPicker.isAvailable, hasPastedImage: hasPastedImage)
        Group {
            if !sources.isEmpty {
                Menu {
                    ForEach(sources, id: \.self) { source in
                        button(source)
                    }
                } label: {
                    AppIconView(.attachment, size: 22).frame(minWidth: 44, minHeight: 36)
                }
                .disabled(model.isRunning)
                .accessibilityLabel(Text("Attach a file…"))
            }
        }
        .task {
            // Asking whether the clipboard holds an image shows no prompt; only reading it does.
            while !Task.isCancelled {
                hasPastedImage = UIPasteboard.general.hasImages
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .photosPicker(
            isPresented: $choosingPhotos, selection: $photos, maxSelectionCount: AgentImage.maxCount,
            matching: .images
        )
        .onChange(of: photos) { _, items in
            guard !items.isEmpty else { return }
            photos = []
            let loads = items.map { item -> @Sendable () async -> Data? in
                { try? await item.loadTransferable(type: Data.self) }
            }
            Task { await model.attachPhotos(loads, name: String(localized: "Photo")) }
        }
        .fullScreenCover(isPresented: $takingPhoto) {
            CameraPicker(
                onImage: { image in
                    Task {
                        await model.attachPhotos(
                            [{ await JPEG.encode([image], quality: 0.9)?.first }], name: String(localized: "Photo"))
                    }
                },
                onFailure: { _ in model.reportUnreadableImage() },
                onClose: { takingPhoto = false }
            )
            .ignoresSafeArea()
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            Task { await model.attachChosenFiles(result) }
        }
    }

    @ViewBuilder private func button(_ source: AgentAttachmentSource) -> some View {
        switch source {
        case .library: Button("Choose from Library", icon: .photos) { choosingPhotos = true }
        case .camera: Button("Take Photo", icon: .camera) { takingPhoto = true }
        case .file: Button("Choose File…", icon: .file) { importing = true }
        case .paste: Button("Paste Image", icon: .photo) { paste() }
        }
    }

    private func paste() {
        let loads = UIPasteboard.general.itemProviders.compactMap { provider -> (@Sendable () async -> Data?)? in
            guard
                let type = provider.registeredTypeIdentifiers.first(where: {
                    UTType($0)?.conforms(to: .image) == true
                })
            else { return nil }
            let item = PastedItem(provider: provider)
            return {
                await withCheckedContinuation { continuation in
                    _ = item.provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                        continuation.resume(returning: data)
                    }
                }
            }
        }
        guard !loads.isEmpty else { return model.reportUnreadableImage() }
        Task { await model.attachPhotos(loads, name: String(localized: "Pasted image")) }
    }
}

/// Carries an item of the pasteboard into the load that reads it later: the provider is safe to use from any thread,
/// which its type does not say.
private struct PastedItem: @unchecked Sendable {
    let provider: NSItemProvider
}

private func sizeText(_ bytes: Int) -> String {
    Int64(bytes).formatted(.byteCount(style: .file))
}

/// The attachments of the message being written, each with its size and a button to take it off.
struct AgentAttachmentChips: View {
    let model: AgentPanelModel

    var body: some View {
        if !model.imageAttachments.isEmpty || !model.fileAttachments.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(model.imageAttachments) { image in
                        AgentAttachmentChip(
                            name: image.name, byteCount: image.data.count, preview: image.data,
                            removeLabel: "Remove the image"
                        ) { model.removeImage(image.id) }
                    }
                    ForEach(model.fileAttachments) { file in
                        AgentAttachmentChip(
                            name: file.name, byteCount: file.data.count, preview: nil,
                            removeLabel: "Remove the file"
                        ) { model.removeFile(file.id) }
                    }
                }
            }
        }
        if let notice = model.imageNotice {
            Text(notice).font(.footnote).foregroundStyle(.stateDanger)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct AgentAttachmentChip: View {
    let name: String
    let byteCount: Int
    /// The bytes of an image, drawn small; a file has an icon.
    let preview: Data?
    let removeLabel: LocalizedStringKey
    let remove: () -> Void
    @Environment(\.themePalette) private var palette

    @State private var picture: UIImage?

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if let picture {
                    Image(uiImage: picture).resizable().scaledToFill()
                } else {
                    AppIconView(preview == nil ? .file : .photo, size: 20)
                }
            }
            .frame(width: 40, height: 40)
            .clipShape(palette.rect(8))
            .accessibilityHidden(true)
            VStack(alignment: .leading) {
                Text(name).font(.caption.weight(.semibold)).lineLimitForTextSize().truncationMode(.middle)
                Text(sizeText(byteCount)).font(.caption2).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            Button(action: remove) { AppIconView(.close, size: 15).frame(minWidth: 32, minHeight: 40) }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(removeLabel))
        }
        .padding(.leading, 4)
        .frame(maxWidth: 260)
        .background(.tint.opacity(0.12), in: palette.rect(10))
        .task {
            // A small picture is made once: the composer is redrawn often and the image can be megabytes.
            guard let preview, picture == nil else { return }
            picture = await UIImage(data: preview)?.byPreparingThumbnail(ofSize: CGSize(width: 120, height: 120))
        }
    }
}

/// The attachments of a sent message in the transcript. Only the name, the type and the size are kept, so a message
/// restored from the history shows them as unavailable.
struct AgentSentAttachments: View {
    let attachments: [AgentAttachmentInfo]
    let isAvailable: Bool

    var body: some View {
        ForEach(Array(attachments.enumerated()), id: \.offset) { _, info in
            HStack(spacing: 4) {
                AppIconView(.file, size: 12).accessibilityHidden(true)
                Text("\(info.name) · \(sizeText(info.byteCount))").lineLimitForTextSize().truncationMode(.middle)
                if !isAvailable { Text("Unavailable attachment").italic() }
            }
            .font(.caption2).foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
        }
    }
}

/// The quick actions of the open note and the selection, as the Mac lists them (docs/08). The result comes to the
/// conversation as a proposal; a suggested title opens the rename dialog, which asks first.
struct AgentQuickActionsMenu: View {
    let model: AgentPanelModel
    let onTitle: @MainActor (_ path: String, _ name: String) -> Bool

    var body: some View {
        let offered = model.offeredQuickActions(.iOS)
        if !offered.isEmpty {
            Menu {
                ForEach(QuickActionTarget.allCases, id: \.self) { target in
                    let actions = offered.filter { $0.target == target }
                    if !actions.isEmpty {
                        Section {
                            ForEach(actions) { item in
                                Button(QuickActionText.title(item.action, target)) {
                                    model.runQuickAction(item.action, on: target, onTitle: onTitle)
                                }
                            }
                        }
                    }
                }
            } label: {
                AppIconView(.brain, size: 22).frame(minWidth: 44, minHeight: 36)
            }
            .accessibilityLabel(Text("AI Actions"))
        }
    }
}
