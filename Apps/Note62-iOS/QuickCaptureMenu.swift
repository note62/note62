import PhotosUI
import SharedUI
import SwiftUI
import UIKit
import VaultKit

/// The "+" of the quick capture (docs/09): a menu in the bar of a tab with New Note, To Inbox, Task, Photo and Scan.
/// The logic is `VaultSession.captureToInbox`, `captureTask`, `capturePhoto` and `captureScan`; this only asks for
/// the input and shows the result.
private struct QuickCaptureModifier: ViewModifier {
    let session: VaultSession
    /// Makes a new note in the folder of the tab and shows it (the tab knows how); says whether it did.
    let newNote: () async -> Bool

    @State private var model: QuickCaptureModel
    @State private var voice: VoiceNoteModel
    @State private var choosingPhoto = false
    @State private var photo: PhotosPickerItem?
    @State private var takingPhoto = false
    @State private var scanning = false
    @Environment(\.themePalette) private var palette
    @Environment(\.scenePhase) private var scenePhase

    init(session: VaultSession, newNote: @escaping () async -> Bool) {
        self.session = session
        self.newNote = newNote
        let titles = QuickCaptureModel.Titles(
            quickNote: String(localized: "Quick note"), photo: String(localized: "Photo"),
            scan: String(localized: "Scan"))
        _model = State(initialValue: QuickCaptureModel(session: session, titles: titles))
        _voice = State(initialValue: Self.makeVoiceModel(session: session))
    }

    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { menu }
            }
            .sheet(item: $model.textKind) { kind in
                CaptureTextSheet(model: model, kind: kind)
            }
            .sheet(
                isPresented: Binding(get: { voice.state != .idle }, set: { if !$0 { voice.close() } })
            ) {
                VoiceNoteSheet(model: voice)
            }
            // A recording that the app leaves (a call, the lock of the device, another app) is finished as it is.
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { Task { await voice.interrupt() } }
            }
            .task { await VoiceRecovery.recoverOnce(for: session, with: voice) }
            .photosPicker(isPresented: $choosingPhoto, selection: $photo, matching: .images)
            .onChange(of: photo) { _, item in
                guard let item else { return }
                photo = nil
                Task { await store(item) }
            }
            .fullScreenCover(isPresented: $takingPhoto) {
                CameraPicker(
                    onImage: { image in Task { await savePhoto(image) } },
                    onFailure: { model.report($0) },
                    onClose: { takingPhoto = false }
                )
                .ignoresSafeArea()
            }
            .fullScreenCover(isPresented: $scanning) {
                DocumentScanner(
                    onPages: { pages in Task { await saveScan(pages) } },
                    onFailure: { model.report($0) },
                    onClose: { scanning = false }
                )
                .ignoresSafeArea()
            }
            .overlay(alignment: .bottom) { toast }
            .task(id: model.saved) {
                guard model.saved != nil else { return }
                try? await Task.sleep(for: .seconds(2.5))
                if !Task.isCancelled { model.dismissSaved() }
            }
            // The failure of a text is shown in its sheet, which stays open with the text.
            .alert(
                "Could not save the capture",
                isPresented: Binding(
                    get: { model.failure != nil && model.textKind == nil },
                    set: { if !$0 { model.dismissFailure() } }),
                presenting: model.failure
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { failure in
                Text(QuickCaptureText.message(for: failure))
            }
    }

    private static func makeVoiceModel(session: VaultSession) -> VoiceNoteModel {
        let support =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        // One directory per vault: a recording that was left is stored only into the vault it was made in.
        let directory = VaultSupportFolder.root(applicationSupport: support, vaultID: session.vault.id)
        return VoiceNoteModel(
            session: session, recorder: AVVoiceRecorder(), transcriber: DeviceSpeechTranscriber(),
            pendingDirectory: directory.appendingPathComponent("VoiceNotes", isDirectory: true),
            title: String(localized: "Voice note"),
            locale: VoiceNote.locale(preferredLanguages: Locale.preferredLanguages))
    }

    private var menu: some View {
        Menu {
            Button("New Note", systemImage: "square.and.pencil") { Task { await model.newNote(newNote) } }
            Button("To Inbox", systemImage: "tray.and.arrow.down") { model.beginText(.inbox) }
            Button("Task", systemImage: "checkmark.circle") { model.beginText(.task) }
            Menu("Photo", systemImage: "camera") {
                Button("Choose from Library", systemImage: "photo.on.rectangle") { choosingPhoto = true }
                if CameraPicker.isAvailable {
                    Button("Take Photo", systemImage: "camera") { takingPhoto = true }
                }
            }
            Button("Voice Note", systemImage: "mic") { voice.open() }
            if DocumentScanner.isAvailable {
                Button("Scan Document", systemImage: "doc.viewfinder") { scanning = true }
            }
        } label: {
            Label("Quick Capture", systemImage: "plus")
        }
    }

    @ViewBuilder private var toast: some View {
        if let saved = model.saved {
            Text("Saved to \(saved)")
                .font(.callout)
                .foregroundStyle(palette.text)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(palette.chrome, in: Capsule())
                .overlay(Capsule().stroke(palette.border))
                .padding(.bottom, 12)
                .transition(.opacity)
        }
    }

    // MARK: Actions

    /// The JPEG is made off the main thread: a photo from the camera is large.
    private func savePhoto(_ image: UIImage) async {
        guard let data = await JPEG.encode([image], quality: 0.9)?.first else {
            model.report(String(localized: "The photo could not be read."))
            return
        }
        await model.savePhoto(data, fileExtension: "jpg")
    }

    private func saveScan(_ pages: [UIImage]) async {
        guard let data = await JPEG.encode(pages, quality: 0.85) else {
            model.report(String(localized: "The scanned pages could not be read."))
            return
        }
        await model.saveScan(data)
    }

    private func store(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self) else {
            model.report(String(localized: "The photo could not be read."))
            return
        }
        let ext = item.supportedContentTypes.compactMap(\.preferredFilenameExtension).first ?? "jpg"
        await model.savePhoto(data, fileExtension: ext)
    }
}

/// Stores the recordings an earlier run left behind, once for a session (every tab has a model of its own).
@MainActor enum VoiceRecovery {
    private static var done = Set<ObjectIdentifier>()

    static func recoverOnce(for session: VaultSession, with model: VoiceNoteModel) async {
        guard done.insert(ObjectIdentifier(session)).inserted else { return }
        await model.recoverLeftovers()
    }
}

/// JPEG encoding of the images of a capture, off the main thread.
enum JPEG {
    /// The JPEG data of every image, or `nil` when one of them cannot be encoded.
    static func encode(_ images: [UIImage], quality: CGFloat) async -> [Data]? {
        await Task.detached(priority: .userInitiated) {
            let data = images.compactMap { $0.jpegData(compressionQuality: quality) }
            return data.count == images.count ? data : nil
        }.value
    }
}

/// The text of a failed capture.
enum QuickCaptureText {
    static func message(for failure: QuickCaptureError) -> String {
        switch failure {
        case .locked: String(localized: "The Inbox folder is protected, so nothing is written to it from here.")
        case .failed(let message) where !message.isEmpty: message
        case .failed, .empty: String(localized: "The capture could not be written to the vault.")
        }
    }
}

extension View {
    /// Adds the "+" of the quick capture to the bar of the view. `newNote` makes a new note in the folder of the tab.
    func quickCapture(session: VaultSession, newNote: @escaping () async -> Bool) -> some View {
        modifier(QuickCaptureModifier(session: session, newNote: newNote))
    }
}
