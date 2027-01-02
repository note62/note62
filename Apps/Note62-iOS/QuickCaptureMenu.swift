import PhotosUI
import SharedUI
import SwiftUI
import UIKit
import VaultKit

/// Where the "+" of a tab makes a new note, and how the tab shows it.
struct NewNotePlace {
    /// The folder that is open (`""` is the top level of the vault).
    let folder: String
    /// Runs the job that writes the note and shows what it made; says whether it made one.
    let show: @MainActor (_ make: @MainActor () async -> String?) async -> Bool
    /// The last item of the menu, "New Folder…", where the list has no button of its own for it.
    var newFolder: (@MainActor () -> Void)?
    /// A note and a folder in the root of the vault, where the menu offers them (the narrow window).
    var inRoot: InRoot?

    struct InRoot {
        let note: @MainActor () -> Void
        let folder: @MainActor () -> Void
    }
}

/// Which button of the quick capture a bar has.
enum CaptureButton {
    /// The "+" with everything (the lists of the iPad).
    case all
    /// Notes of the iPhone: a tap makes a note, a long press offers the rest.
    case newNote
    /// Tasks of the iPhone: a tap adds a task, a long press offers New Habit….
    case newTask
}

/// The label of a button in the bar that adds something. A theme may fill it with its prominent color; the bar gives
/// the button the touch target either way.
struct NewBarLabel: View {
    let title: LocalizedStringKey
    let icon: AppIcon
    @Environment(\.themePalette) private var palette

    var body: some View {
        NewButtonIcon(palette.scoped(to: .toolbar), size: 32, radius: 8, icon: AppIconView(icon, size: 18)) {
            Label(title, icon: icon)
        }
        .accessibilityLabel(Text(title))
    }
}

/// The quick capture (docs/09): a button in the bar with New Note, To Inbox, Task, Photo and Scan.
/// It only starts a capture; what asks for the input is ``QuickCapturePresentation`` of the window, so a column that
/// is rebuilt takes nothing with it.
private struct QuickCaptureMenuModifier: ViewModifier {
    let session: VaultSession
    let newNote: NewNotePlace
    let button: CaptureButton

    @State private var templateNote: NewItemModel?
    @Environment(QuickCaptureHost.self) private var host
    @Environment(\.themePalette) private var palette

    func body(content: Content) -> some View {
        content
            .toolbar {
                FlatToolbarItem(placement: .topBarTrailing) { barButton }
            }
            .templateNoteSheet($templateNote, session: session, show: newNote.show)
            .overlay(alignment: .bottom) { toast.onPagePalette() }
    }

    @ViewBuilder private var barButton: some View {
        switch button {
        case .all:
            Menu {
                Button("New Note", icon: .newNote, action: startNote)
                captureItems
            } label: {
                NewBarLabel(title: "Quick Capture", icon: .add)
            }
        case .newNote:
            Menu {
                captureItems
            } label: {
                NewBarLabel(title: "New Note", icon: .newNote)
            } primaryAction: {
                startNote()
            }
            // The long press is not easy to find with VoiceOver: the same as actions of the button.
            .accessibilityActions { accessibilityItems }
        case .newTask:
            Menu {
                Button("New Habit…", icon: .recurrence) { makeHabit() }
            } label: {
                NewBarLabel(title: "New Task", icon: .add)
            } primaryAction: {
                host.station(for: session).text.beginText(.task)
            }
            .accessibilityActions { Button("New Habit…") { makeHabit() } }
        }
    }

    @ViewBuilder private var captureItems: some View {
        TemplateMenu(templates: session.templates) {
            templateNote = session.newItemModel(.template($0.path), in: newNote.folder)
        }
        Button("New Habit…", icon: .recurrence) { makeHabit() }
        Button("New Template…", icon: .noteAdd) { templateNote = session.newTemplateModel() }
        Menu("New Diagram", icon: .diagram) {
            ForEach(DiagramFile.allCases, id: \.self) { language in
                Button(language.menuTitle) { makeDiagram(language) }
            }
        }
        Button("New Drawing", icon: .editLine, action: startDrawing)
        Button("To Inbox", icon: .inbox) { host.station(for: session).text.beginText(.inbox) }
        Button("Task", icon: .tasks) { host.station(for: session).text.beginText(.task) }
        Menu("Photo", icon: .camera) {
            Button("Choose from Library", icon: .photos, action: choosePhoto)
            if CameraPicker.isAvailable {
                Button("Take Photo", icon: .camera, action: takePhoto)
            }
        }
        Button("Voice Note", icon: .microphone) { host.station(for: session).voice.open() }
        if DocumentScanner.isAvailable {
            Button("Scan Document", icon: .scanDocument, action: scan)
        }
        if let newFolder = newNote.newFolder {
            Divider()
            Button("New Folder…", icon: .newFolder) { newFolder() }
        }
        if let inRoot = newNote.inRoot {
            Divider()
            Button("New Note in Vault Root", icon: .newNote) { inRoot.note() }
            Button("New Folder in Vault Root…", icon: .newFolder) { inRoot.folder() }
        }
    }

    /// The items of the long press without submenus, which VoiceOver actions cannot have.
    @ViewBuilder private var accessibilityItems: some View {
        ForEach(session.templates) { template in
            Button("New Note from Template \(template.name)") {
                templateNote = session.newItemModel(.template(template.path), in: newNote.folder)
            }
        }
        Button("New Habit…") { makeHabit() }
        Button("New Template…") { templateNote = session.newTemplateModel() }
        ForEach(DiagramFile.allCases, id: \.self) { language in
            Button(language.menuTitle) { makeDiagram(language) }
        }
        Button("New Drawing", action: startDrawing)
        Button("To Inbox") { host.station(for: session).text.beginText(.inbox) }
        Button("Task") { host.station(for: session).text.beginText(.task) }
        Button("Choose from Library", action: choosePhoto)
        if CameraPicker.isAvailable { Button("Take Photo", action: takePhoto) }
        Button("Voice Note") { host.station(for: session).voice.open() }
        if DocumentScanner.isAvailable { Button("Scan Document", action: scan) }
        if let newFolder = newNote.newFolder { Button("New Folder…") { newFolder() } }
        if let inRoot = newNote.inRoot {
            Button("New Note in Vault Root") { inRoot.note() }
            Button("New Folder in Vault Root…") { inRoot.folder() }
        }
    }

    private func startNote() {
        Task { await host.station(for: session).text.newNote(makeNote) }
    }

    private func makeDiagram(_ language: DiagramFile) {
        templateNote = session.newItemModel(.diagram(language), in: newNote.folder)
    }

    private func makeHabit() {
        // Tasks has no folder of its own: the habit goes where New Habit… of Notes would put it.
        let folder = button == .newTask ? session.treeNewNoteFolder : newNote.folder
        templateNote = session.newItemModel(.habit, in: folder)
    }

    private func startDrawing() {
        session.newDrawingOpener?(NewDrawingPlace(folder: newNote.folder, show: newNote.show))
    }

    private func choosePhoto() {
        host.station(for: session)
        host.isChoosingPhoto = true
    }

    private func takePhoto() {
        host.station(for: session)
        host.isTakingPhoto = true
    }

    private func scan() {
        host.station(for: session)
        host.isScanning = true
    }

    private func makeNote() async -> Bool {
        let name = String(localized: "Untitled")
        return await newNote.show { await session.createNote(named: name, in: newNote.folder) }
    }

    /// Where a scan went, with the way to the note.
    private func scanConfirmation(_ stored: StoredScan, of model: QuickCaptureModel) -> some View {
        HStack(spacing: 12) {
            Text("Scan saved to \(stored.name)")
                .font(.callout)
                .foregroundStyle(page.text)
                .lineLimitForTextSize()
            ActionButton(title: "Open") {
                model.dismissStoredScan()
                Task {
                    _ = await newNote.show {
                        session.open(stored.path)
                        return stored.path
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .background(page.chrome, in: page.rect(10))
        .overlay(page.rect(10).strokeBorder(page.border))
        .padding(.horizontal, 10)
        .padding(.bottom, 12)
        .task(id: stored.path) {
            AccessibilityNotification.Announcement(String(localized: "Scan saved to \(stored.name)")).post()
            // VoiceOver needs the time to get to the button.
            try? await Task.sleep(for: .seconds(UIAccessibility.isVoiceOverRunning ? 60 : 6))
            if !Task.isCancelled { model.dismissStoredScan() }
        }
    }

    /// The confirmations float over the column: they are surfaces of their own, in the colors of the page.
    private var page: ThemePalette { palette.scoped(to: .page) }

    @ViewBuilder private var toast: some View {
        if let station = host.station, station.session === session, let stored = station.text.storedScan {
            scanConfirmation(stored, of: station.text)
        } else if let station = host.station, station.session === session, let saved = station.text.saved {
            Text("Saved to \(saved)")
                .font(.callout)
                .foregroundStyle(page.text)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(page.chrome, in: Capsule())
                .overlay(Capsule().stroke(page.border))
                .padding(.bottom, 12)
                .transition(.opacity)
        }
    }
}

extension View {
    /// The sheets and pickers of the quick capture, over the whole window (docs/09).
    func quickCapturePresentation(_ host: QuickCaptureHost) -> some View {
        background {
            if let station = host.station {
                Color.clear
                    .modifier(QuickCapturePresentation(host: host, station: station))
                    .id(ObjectIdentifier(station.session))
                    .accessibilityHidden(true)
            }
        }
    }
}

extension QuickCaptureHost {
    /// The quick capture of a window with the microphone and the recognizer of the device.
    static func ofDevice() -> QuickCaptureHost {
        QuickCaptureHost { session in
            let titles = QuickCaptureModel.Titles(
                quickNote: String(localized: "Quick note"), photo: String(localized: "Photo"),
                scan: String(localized: "Scan"))
            let support =
                FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            // One directory per vault: a recording that was left is stored only into the vault it was made in.
            let directory = VaultSupportFolder.root(applicationSupport: support, vaultID: session.vault.id)
            let voice = VoiceNoteModel(
                session: session, recorder: AVVoiceRecorder(), transcriber: DeviceSpeechTranscriber(),
                pendingDirectory: directory.appendingPathComponent("VoiceNotes", isDirectory: true),
                title: String(localized: "Voice note"),
                locale: VoiceNote.locale(preferredLanguages: Locale.preferredLanguages))
            let drafts = CaptureDraftStore(applicationSupport: support, vaultID: session.vault.id)
            let scans = ScanDrafts(applicationSupport: support, vaultID: session.vault.id)
            let model = QuickCaptureModel(
                session: session, titles: titles, drafts: drafts, scans: scans,
                photos: CaptureDrafts(applicationSupport: support, vaultID: session.vault.id))
            return (model, voice)
        }
    }
}

/// What the quick capture asks and shows: the sheets, the pickers, the camera, the scanner and the failures.
private struct QuickCapturePresentation: ViewModifier {
    @Bindable var host: QuickCaptureHost
    let station: QuickCaptureHost.Station

    @State private var photo: PhotosPickerItem?
    @Environment(\.scenePhase) private var scenePhase

    private var model: QuickCaptureModel { station.text }
    private var voice: VoiceNoteModel { station.voice }

    func body(content: Content) -> some View {
        @Bindable var model = station.text
        content
            .sheet(item: $model.textKind) { kind in
                CaptureTextSheet(model: station.text, kind: kind).onDialogPalette()
            }
            .sheet(
                isPresented: Binding(get: { voice.state != .idle }, set: { if !$0 { voice.close() } })
            ) {
                VoiceNoteSheet(model: voice).onDialogPalette()
            }
            // A recording that the app leaves (a call, the lock of the device, another app) is finished as it is.
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { Task { await voice.interrupt() } }
            }
            .task { await VoiceRecovery.recoverOnce(for: station.session, with: voice) }
            // The text the system ended the app with comes back in its sheet (docs/09).
            // Again after a run of the synchronization and a return to the app: the key of an encrypted vault may
            // have arrived.
            // And after a sheet of the capture closed: another draft may wait behind the one it showed.
            .task(
                id: DraftRecovery.Attempt(
                    run: station.session.sync?.lastCompletedRun, phase: scenePhase, isBusy: host.isInProgress)
            ) {
                await DraftRecovery.restoreOnce(for: station.session.vault.id, with: host)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { Task { await station.text.persistDraft() } }
            }
            .photosPicker(isPresented: $host.isChoosingPhoto, selection: $photo, matching: .images)
            .onChange(of: photo) { _, item in
                guard let item else { return }
                photo = nil
                Task { await store(item) }
            }
            .fullScreenCover(isPresented: $host.isTakingPhoto) {
                CameraPicker(
                    onImage: { image in Task { await savePhoto(image) } },
                    onFailure: { station.text.report($0) },
                    onClose: { host.isTakingPhoto = false }
                )
                .ignoresSafeArea()
            }
            .fullScreenCover(isPresented: $host.isScanning) {
                DocumentScanner(
                    onPages: { pages in Task { await saveScan(pages) } },
                    onFailure: { station.text.report($0) },
                    onClose: { host.isScanning = false }
                )
                .ignoresSafeArea()
            }
            .scanDestinationSheet(station.text, session: station.session)
            .task(id: station.text.saved) {
                guard station.text.saved != nil else { return }
                try? await Task.sleep(for: .seconds(2.5))
                if !Task.isCancelled { station.text.dismissSaved() }
            }
            // The failure of a text is shown in its sheet, which stays open with the text.
            .alert(
                "Could not save the capture",
                isPresented: Binding(
                    get: { station.text.failure != nil && station.text.textKind == nil },
                    set: { if !$0 { station.text.dismissFailure() } }),
                presenting: station.text.failure
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { failure in
                Text(QuickCaptureText.message(for: failure))
            }
    }

    // MARK: Actions

    /// The JPEG is made off the main thread: a photo from the camera is large.
    private func savePhoto(_ image: UIImage) async {
        guard let data = await JPEG.encode([image], quality: 0.9)?.first else {
            model.report(String(localized: "The photo could not be read."))
            return
        }
        await model.savePhoto(data, fileExtension: "jpg", isOnlyCopy: true)
    }

    private func saveScan(_ pages: [UIImage]) async {
        guard let data = await JPEG.encode(pages, quality: 0.85) else {
            model.report(String(localized: "The scanned pages could not be read."))
            return
        }
        await model.takeScan(data)
    }

    private func store(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self),
            case .image(let photo, let fileExtension)? = await ImageAttachment.source(
                data, type: item.supportedContentTypes.first)
        else {
            model.report(String(localized: "The photo could not be read."))
            return
        }
        await model.savePhoto(photo, fileExtension: fileExtension)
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

/// Restores the stored draft of a vault once in a run of the app (two windows of one vault must not both show it).
@MainActor enum DraftRecovery {
    /// What a new attempt follows.
    struct Attempt: Equatable {
        let run: Int?
        let phase: ScenePhase
        let isBusy: Bool
    }

    private static var done = Set<UUID>()

    static func restoreOnce(for vault: UUID, with host: QuickCaptureHost) async {
        guard done.insert(vault).inserted else { return }
        if await !host.restoreDraftWhenIdle() { done.remove(vault) }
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
    /// Adds the button of the quick capture to the bar of the view. `newNote` says where a new note goes.
    func quickCapture(session: VaultSession, newNote: NewNotePlace, button: CaptureButton = .all) -> some View {
        modifier(QuickCaptureMenuModifier(session: session, newNote: newNote, button: button))
    }
}

extension View {
    /// The button of the quick capture that the place of the phone has, if any (`AppPlace.capture`).
    @ViewBuilder func quickCapture(session: VaultSession, newNote: NewNotePlace, place: AppPlace) -> some View {
        switch place.capture {
        case .newNote: quickCapture(session: session, newNote: newNote, button: .newNote)
        case .newTask: quickCapture(session: session, newNote: newNote, button: .newTask)
        case nil: self
        }
    }
}

extension DiagramFile {
    /// The name of the language in the menu "New Diagram".
    var menuTitle: LocalizedStringKey {
        switch self {
        case .mermaid: "Mermaid Diagram"
        case .plantuml: "PlantUML Diagram"
        }
    }
}
