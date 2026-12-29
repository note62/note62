import PhotosUI
import SharedUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Putting an image or a file into the open note (docs/05): the choice behind the image button of the keyboard bar
/// and the command "Attachment…", paste and drop. This only asks and loads; storing and inserting is
/// `VaultSession.insertAttachments`. The note is remembered when the picker opens.
private struct AttachmentInsertionModifier: ViewModifier {
    let session: VaultSession

    @State private var target = ""
    @State private var drawing: DrawingRequest?
    @State private var choosing = false
    @State private var choosingPhotos = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var takingPhoto = false
    @State private var scanning = false
    @State private var importing = false
    /// Picked files that wait for the answer "page or link".
    @State private var waiting: WaitingFiles?

    func body(content: Content) -> some View {
        content
            .onChange(of: session.openNote.map(ObjectIdentifier.init), initial: true) { connect() }
            .onAppear { connect() }
            .modifier(DrawingCanvasModifier(session: session, request: $drawing))
            .confirmationDialog("Add Attachment", isPresented: $choosing) {
                Button("Choose from Library") { choosingPhotos = true }
                if CameraPicker.isAvailable {
                    Button("Take Photo") { takingPhoto = true }
                }
                if DocumentScanner.isAvailable {
                    Button("Scan Document") { scanning = true }
                }
                Button("Choose File…") { importing = true }
                Button("New Drawing") { drawing = .new(target: target) }
            }
            .photosPicker(isPresented: $choosingPhotos, selection: $photos, matching: .images)
            .onChange(of: photos) { _, items in
                guard !items.isEmpty else { return }
                photos = []
                let target = target
                Task { await insert(items, into: target) }
            }
            .fullScreenCover(isPresented: $takingPhoto) {
                CameraPicker(
                    onImage: { image in
                        let target = target
                        Task { await insert(image, into: target) }
                    },
                    onFailure: { _ in session.reportUnreadableAttachment(name: nil) },
                    onClose: { takingPhoto = false }
                )
                .ignoresSafeArea()
            }
            .fullScreenCover(isPresented: $scanning) {
                DocumentScanner(
                    onPages: { pages in
                        let target = target
                        Task { await insert(pages: pages, into: target) }
                    },
                    onFailure: { _ in session.reportUnreadableAttachment(name: nil) },
                    onClose: { scanning = false }
                )
                .ignoresSafeArea()
            }
            .fileImporter(
                isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true,
                onCompletion: picked
            )
            // The dialog may close before the action of its button runs. The buttons take the files from
            // `presenting`, and closing only lets go of them; their copies are deleted with the last holder.
            .confirmationDialog(
                "How should the files be inserted?",
                isPresented: Binding(get: { waiting != nil }, set: { if !$0 { waiting = nil } }),
                titleVisibility: .visible, presenting: waiting
            ) { pending in
                Button("Insert into page") { insert(pending, mode: .embed) }
                Button("As link") { insert(pending, mode: .link) }
            } message: { _ in
                Text("Images and PDFs can be shown in the page or linked. Other files are always linked.")
            }
    }

    // MARK: The editor

    /// The editor of the open note asks this view for the picker and hands it what was pasted and dropped. The
    /// session and its editor keep these closures: they hold the session weakly and only the state of this view,
    /// never the view with its strong reference.
    private func connect() {
        let target = $target
        let choosing = $choosing
        let picker: @MainActor (String) -> Void = { [weak session] _ in
            guard let path = session?.attachmentTarget() else { return }
            target.wrappedValue = path
            choosing.wrappedValue = true
        }
        session.attachmentPicker = picker
        guard let note = session.openNote, !note.isPlainText else { return }
        note.editor.attachmentItemHandler = { [weak session] items, dropped in
            guard let session, let path = session.attachmentTarget() else { return }
            Task { await Self.insert(items, dropped: dropped, into: path, of: session) }
        }
        let path = note.path
        session.connectPickedAttachments(of: note) { picker(path) }
    }

    // MARK: Loading

    private func picked(_ result: Result<[URL], any Error>) {
        guard case .success(let urls) = result else { return }
        let target = target
        Task { await insert(files: urls, into: target) }
    }

    private func insert(_ items: [PhotosPickerItem], into target: String) async {
        var sources: [AttachmentSource] = []
        var unreadable = false
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self),
                let source = await ImageAttachment.source(data, type: item.supportedContentTypes.first)
            else {
                unreadable = true
                continue
            }
            sources.append(source)
        }
        session.insertAttachments(sources, into: target)
        if unreadable { session.reportUnreadableAttachment(name: nil) }
    }

    private func insert(_ image: UIImage, into target: String) async {
        guard let data = await JPEG.encode([image], quality: 0.9)?.first else {
            session.reportUnreadableAttachment(name: nil)
            return
        }
        await session.insertCapture(
            data, fileExtension: "jpg", into: target, title: String(localized: "Photo"), keptIn: .ofDevice(session))
    }

    private func insert(pages: [UIImage], into target: String) async {
        guard let data = await JPEG.encode(pages, quality: 0.85),
            let scan = await VaultSession.scannedAttachment(pages: data)
        else {
            session.reportUnreadableAttachment(name: nil)
            return
        }
        guard case .image(let pdf, let fileExtension) = scan else { return }
        await session.insertCapture(
            pdf, fileExtension: fileExtension, into: target, title: String(localized: "Scan"),
            keptIn: .ofDevice(session))
    }

    private func insert(files urls: [URL], into target: String) async {
        let files = LoadedFiles(inMemory: session.isProtectedNote(target))
        for url in urls {
            await files.add(url)
        }
        files.report(to: session)
        guard !files.sources.isEmpty else { return files.remove() }
        switch AttachmentInsertPreference.current().decision(forFileNames: files.names) {
        case .use(let mode): finish(files, into: target, mode: mode)
        case .ask: waiting = WaitingFiles(files: files, target: target)
        }
    }

    private static func insert(
        _ items: [NSItemProvider], dropped: Bool, into target: String, of session: VaultSession
    ) async {
        let files = LoadedFiles(inMemory: session.isProtectedNote(target))
        defer { files.remove() }
        var sources: [AttachmentSource] = []
        var unreadable: String?
        for item in items {
            if let source = await files.load(item, dropped: dropped) {
                sources.append(source)
            } else {
                unreadable = item.suggestedName ?? ""
            }
        }
        session.insertAttachments(sources, into: target)
        if let unreadable { session.reportUnreadableAttachment(name: unreadable.isEmpty ? nil : unreadable) }
        // Last: what is over the limit says so, not only that it could not be read.
        files.report(to: session)
    }

    private func finish(_ files: LoadedFiles, into target: String, mode: AttachmentInsertMode) {
        session.insertAttachments(files.sources, into: target, mode: mode)
        files.remove()
    }

    private func insert(_ pending: WaitingFiles, mode: AttachmentInsertMode) {
        waiting = nil
        mode.remember()
        finish(pending.files, into: pending.target, mode: mode)
    }
}

/// Copies of picked files and the note they were picked for.
private struct WaitingFiles {
    let files: LoadedFiles
    let target: String
}

/// An image without a file (the library, the pasteboard) as an attachment: JPEG, PNG and GIF stay as they are,
/// anything else (HEIC) becomes JPEG (docs/05).
enum ImageAttachment {
    static func source(_ data: Data, type: UTType?) async -> AttachmentSource? {
        for kept in [UTType.jpeg, .png, .gif] where type?.conforms(to: kept) == true {
            return .image(data, fileExtension: kept == .jpeg ? "jpg" : kept.preferredFilenameExtension ?? "")
        }
        guard let image = UIImage(data: data), let jpeg = await JPEG.encode([image], quality: 0.9)?.first else {
            return nil
        }
        return .image(jpeg, fileExtension: "jpg")
    }
}

/// Picked and dropped files. A file of another app or of iCloud is only there while it is being handed over, so
/// it is copied to the temporary directory under its own name; ``remove()`` deletes the copies once they are stored,
/// and copies that were never stored go with the object. For a protected note nothing is copied: the files are read
/// into memory (``PickedFile``).
private final class LoadedFiles {
    private(set) var sources: [AttachmentSource] = []
    private(set) var names: [String] = []
    private var unreadable: String?
    private var oversized: String?
    private let inMemory: Bool
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("attachments-\(UUID().uuidString)", isDirectory: true)

    init(inMemory: Bool) { self.inMemory = inMemory }

    deinit { try? FileManager.default.removeItem(at: directory) }

    func remove() { try? FileManager.default.removeItem(at: directory) }

    /// Takes a file picked in the Files app; a file that is in iCloud only is downloaded first.
    @MainActor
    @discardableResult
    func add(_ url: URL) async -> AttachmentSource? {
        let name = url.lastPathComponent
        if inMemory {
            switch await Task.detached(priority: .userInitiated, operation: { PickedFile.inMemory(url) }).value {
            case .source(let source): return keep(source, name: name)
            case .tooLarge: oversized = name
            case .unreadable: unreadable = name
            }
            return nil
        }
        let destination = newFolder().appendingPathComponent(name)
        let copied = await Task.detached(priority: .userInitiated) {
            LoadedFiles.coordinatedCopy(url, to: destination)
        }.value
        guard copied else {
            unreadable = name
            return nil
        }
        return keep(.file(destination), name: name)
    }

    private func keep(_ source: AttachmentSource, name: String) -> AttachmentSource {
        sources.append(source)
        names.append(name)
        return source
    }

    /// Says what could not be taken, one of each kind.
    @MainActor
    func report(to session: VaultSession) {
        if let unreadable { session.reportUnreadableAttachment(name: unreadable) }
        if let oversized { session.reportOversizedAttachment(name: oversized) }
    }

    /// A pasted or dropped item. A pasted image is named after the note (docs/05); what was dropped, and every
    /// other file, keeps its name.
    @MainActor
    func load(_ item: NSItemProvider, dropped: Bool) async -> AttachmentSource? {
        // The original file goes before a preview or a text of it; those stay for a file that cannot be read.
        if item.registeredTypeIdentifiers.contains(UTType.fileURL.identifier), let file = await file(of: item) {
            return file
        }
        let types = item.registeredTypeIdentifiers.compactMap { UTType($0) }
        let content = types.first { !$0.conforms(to: .url) }
        if let content, content.conforms(to: .image), !dropped || item.suggestedName == nil {
            guard let data = await Self.data(of: item, type: content) else { return nil }
            return await ImageAttachment.source(data, type: content)
        }
        guard let content else { return nil }
        if inMemory { return await named(item, type: content) }
        let folder = newFolder()
        let copied: URL? = await withCheckedContinuation { continuation in
            _ = item.loadFileRepresentation(forTypeIdentifier: content.identifier) { url, _ in
                // The file is deleted when this returns; the system names it after the item.
                guard let url else { return continuation.resume(returning: nil) }
                let target = folder.appendingPathComponent(url.lastPathComponent)
                continuation.resume(returning: Self.copyItem(url, to: target) ? target : nil)
            }
        }
        guard let copied else { return nil }
        return keep(.file(copied), name: copied.lastPathComponent)
    }

    /// An item without a file URL, as bytes: a file of it would be a readable copy.
    @MainActor
    private func named(_ item: NSItemProvider, type: UTType) async -> AttachmentSource? {
        let name = item.suggestedName ?? String(localized: "File")
        switch await PickedFile.inMemory(item, type: type, fallbackName: name) {
        case .source(let source): return keep(source, name: name)
        case .tooLarge: oversized = name
        case .unreadable: unreadable = name
        }
        return nil
    }

    /// The file behind the address the item carries, copied like a picked one.
    @MainActor
    private func file(of item: NSItemProvider) async -> AttachmentSource? {
        let url = await withCheckedContinuation { continuation in
            _ = item.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
        }
        guard let url, url.isFileURL else { return nil }
        return await add(url)
    }

    /// A directory of its own for every file, so two files of one name do not meet.
    private func newFolder() -> URL {
        let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Outside the closure of the task: the compiler of Xcode 26 cannot check the captured result there.
    private nonisolated static func coordinatedCopy(_ url: URL, to destination: URL) -> Bool {
        let didStart = url.startAccessingSecurityScopedResource()
        defer { if didStart { url.stopAccessingSecurityScopedResource() } }
        var coordination: NSError?
        var done = false
        NSFileCoordinator().coordinate(readingItemAt: url, error: &coordination) { readable in
            done = copyItem(readable, to: destination)
        }
        return done
    }

    private nonisolated static func copyItem(_ source: URL, to destination: URL) -> Bool {
        (try? FileManager.default.copyItem(at: source, to: destination)) != nil
    }

    @MainActor
    private static func data(of item: NSItemProvider, type: UTType) async -> Data? {
        await withCheckedContinuation { continuation in
            _ = item.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }
}

/// What went wrong with an attachment, and where a photo or a scan of a closed note went. On the whole vault view:
/// the note may not be on screen any more.
private struct AttachmentAlertsModifier: ViewModifier {
    let session: VaultSession

    func body(content: Content) -> some View {
        content
            .alert(
                "The attachment cannot be stored",
                isPresented: Binding(
                    get: { session.attachmentFailure != nil }, set: { if !$0 { session.attachmentFailure = nil } }),
                presenting: session.attachmentFailure
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { failure in
                if let name = failure.name {
                    Text("“\(name)”: \(failure.message)")
                } else {
                    Text(failure.message)
                }
            }
            .alert(
                "Nothing was written",
                isPresented: Binding(
                    get: { session.writeRefusal != nil }, set: { if !$0 { session.writeRefusal = nil } }),
                presenting: session.writeRefusal
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: {
                Text($0)
            }
            .alert(
                "The note was closed",
                isPresented: Binding(
                    get: { session.capturedElsewhere != nil }, set: { if !$0 { session.capturedElsewhere = nil } }),
                presenting: session.capturedElsewhere
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { path in
                Text("Saved to \(path)")
            }
    }
}

extension View {
    /// The alerts of attachments.
    func attachmentAlerts(session: VaultSession) -> some View {
        modifier(AttachmentAlertsModifier(session: session))
            .modifier(DrawingRecoveryModifier(session: session))
            .modifier(ScanRecoveryModifier(session: session))
    }

    /// Lets the editor of the open note take images and files.
    func attachmentInsertion(session: VaultSession) -> some View {
        modifier(AttachmentInsertionModifier(session: session))
    }
}
