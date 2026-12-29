import PencilKit
import SharedUI
import SwiftUI
import UIKit
import VaultKit

/// What the canvas was opened for.
enum DrawingRequest: Identifiable {
    /// A new drawing for the note `target`.
    case new(target: String)
    case edit(EditableDrawing)
    /// A new drawing that becomes a note of its own (New Drawing of the menu of New Note).
    case newNote(NewDrawingPlace)

    var id: String {
        switch self {
        case .new(let target): "new " + target
        case .edit(let drawing): "edit " + drawing.path
        case .newNote(let place): "new note " + place.folder
        }
    }
}

/// The canvas of drawings (docs/05): a new one for `request`, and the one behind a tapped picture of the preview.
struct DrawingCanvasModifier: ViewModifier {
    let session: VaultSession
    @Binding var request: DrawingRequest?

    func body(content: Content) -> some View {
        content
            .onAppear(perform: connect)
            .fullScreenCover(item: $request) { request in
                DrawingSheet(session: session, request: request) { self.request = nil }
            }
    }

    private func connect() {
        let request = $request
        session.drawingOpener = { [weak session] path, occurrence in
            Task {
                // A picture that is no drawing stays what it was: nothing happens.
                guard let drawing = await session?.drawingToEdit(at: path, occurrence: occurrence),
                    request.wrappedValue == nil,
                    (try? PKDrawing(data: drawing.drawing)) != nil
                else { return }
                request.wrappedValue = .edit(drawing)
            }
        }
        session.newDrawingOpener = { [weak session] place in
            guard request.wrappedValue == nil, session?.offersNewDrawing(in: place.folder) == true else { return }
            request.wrappedValue = .newNote(place)
        }
    }
}

extension DrawingDrafts {
    /// The drafts of the vault of `session`.
    @MainActor
    static func of(_ session: VaultSession) -> DrawingDrafts {
        let support =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return DrawingDrafts(applicationSupport: support, vaultID: session.vault.id)
    }
}

/// Saves what was left on a canvas, by an earlier run or when the window showed another vault, and says where.
struct DrawingRecoveryModifier: ViewModifier {
    let session: VaultSession
    @State private var recovered: String?

    private func recover() async {
        let notes = await DrawingDrafts.of(session).recover(into: session, name: String(localized: "Drawing"))
        guard !notes.isEmpty else { return }
        recovered = ((recovered.map { [$0] } ?? []) + notes).joined(separator: "\n")
    }

    func body(content: Content) -> some View {
        content
            .task(id: ObjectIdentifier(session)) { await recover() }
            .onReceive(NotificationCenter.default.publisher(for: DrawingDrafts.leftBehind)) { _ in
                Task { await recover() }
            }
            .alert(
                "An unfinished drawing was saved",
                isPresented: Binding(get: { recovered != nil }, set: { if !$0 { recovered = nil } }),
                presenting: recovered
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { notes in
                Text("Saved to \(notes)")
            }
    }
}

/// The picture of a drawing (docs/05): the strokes with a margin on a white background, in the light look, so that it
/// reads the same in both looks of the app and in other apps. The strokes are kept inside the file (`DrawingFile`).
private enum DrawingImage {
    /// The file of `drawing`, or `nil` when it cannot be encoded.
    @MainActor
    static func png(_ drawing: PKDrawing) -> Data? {
        let bounds = drawing.bounds.insetBy(dx: -16, dy: -16).integral
        // A very big drawing is drawn smaller: at most 4096 pixels on the longer side.
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(2, 4096 / max(bounds.width, bounds.height))
        format.opaque = true
        var picture: Data?
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            let strokes = drawing.image(from: bounds, scale: format.scale)
            picture = UIGraphicsImageRenderer(size: bounds.size, format: format).pngData { context in
                UIColor.white.setFill()
                context.fill(CGRect(origin: .zero, size: bounds.size))
                strokes.draw(at: .zero)
            }
        }
        return picture.flatMap { DrawingFile.embedding(drawing.dataRepresentation(), in: $0) }
    }
}

/// What the alert says after a drawing went to another place than asked.
private struct DrawingNotice {
    let title: String
    let message: String

    /// A new drawing whose note was closed.
    static func elsewhere(_ path: String) -> DrawingNotice {
        DrawingNotice(
            title: String(localized: "The drawing was saved elsewhere"), message: String(localized: "Saved to \(path)"))
    }

    /// The first version changed while it was edited.
    static func changed(savedAt path: String, link: DrawingLinkPlace) -> DrawingNotice {
        let message =
            switch link {
            case .note: String(localized: "Both versions of the drawing are in the note.")
            case .inbox(let note), .protectedNote(let note):
                String(localized: "The new drawing is linked in a new note: \(note)")
            case .nowhere: String(localized: "Saved to \(path)")
            }
        return DrawingNotice(title: String(localized: "The drawing changed meanwhile"), message: message)
    }
}

/// The canvas with the system tool picker, for the Pencil and the finger.
private struct DrawingSheet: View {
    let session: VaultSession
    let request: DrawingRequest
    let close: () -> Void

    @State private var canvas = PKCanvasView()
    @State private var initial: PKDrawing
    @State private var working = false
    @State private var asksToDiscard = false
    /// Why the drawing could not be stored; the canvas stays.
    @State private var failure: String?
    /// Where the drawing went instead; the canvas closes after it.
    @State private var notice: DrawingNotice?
    /// Keeps the draft of what is on the canvas.
    @State private var open: OpenDrawing?
    /// The canvas belongs to a note or a file: the journal it lies in stays open.
    @State private var showing: UUID?
    @Environment(\.scenePhase) private var scenePhase

    init(session: VaultSession, request: DrawingRequest, close: @escaping () -> Void) {
        self.session = session
        self.request = request
        self.close = close
        var drawing = PKDrawing()
        if case .edit(let edited) = request, let strokes = try? PKDrawing(data: edited.drawing) { drawing = strokes }
        _initial = State(initialValue: drawing)
    }

    var body: some View {
        NavigationStack {
            CanvasView(canvas: canvas, initial: initial)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Drawing")
                .flatBar()
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    FlatToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            if changed && !isEmpty { asksToDiscard = true } else { finish() }
                        }
                        .confirmationDialog(
                            "Discard the drawing?", isPresented: $asksToDiscard, titleVisibility: .visible
                        ) {
                            Button("Discard", role: .destructive) { finish() }
                        }
                    }
                    FlatToolbarItem(placement: .confirmationAction) {
                        Button("Done") { Task { await done() } }.disabled(working)
                    }
                }
        }
        .alert(
            "The drawing cannot be stored",
            isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }),
            presenting: failure
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: {
            Text($0)
        }
        .alert(
            notice?.title ?? "",
            isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } }),
            presenting: notice
        ) { _ in
            Button("OK", role: .cancel) { finish() }
        } message: {
            Text($0.message)
        }
        .onAppear(perform: follow)
        .onDisappear {
            open?.close()
            if let showing { session.endShowingFile(showing) }
            showing = nil
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { open?.keep() }
        }
    }

    private var changed: Bool { canvas.drawing != initial }

    private var isEmpty: Bool { canvas.drawing.strokes.isEmpty }

    private func finish() {
        open?.finish()
        close()
    }

    private func follow() {
        guard open == nil else { return }
        let picture = { @MainActor [canvas, initial] () -> Data? in
            let drawing = canvas.drawing
            return drawing != initial && !drawing.strokes.isEmpty ? DrawingImage.png(drawing) : nil
        }
        switch request {
        case .new(let target):
            showing = session.beginShowingFile(target)
            open = OpenDrawing(session: session, drafts: .of(session), target: target, picture: picture)
        case .edit(let drawing):
            showing = session.beginShowingFile(drawing.path)
            open = OpenDrawing(session: session, drafts: .of(session), target: drawing.path, picture: picture)
        case .newNote(let place):
            open = OpenDrawing(session: session, drafts: .of(session), newIn: place.folder, picture: picture)
        }
    }

    private func done() async {
        // An empty drawing is not stored, and an unchanged one is not written again.
        guard changed, !isEmpty else { return finish() }
        working = true
        defer { working = false }
        guard let png = DrawingImage.png(canvas.drawing) else {
            failure = String(localized: "The drawing could not be turned into a picture.")
            return
        }
        switch request {
        case .new(let target):
            let stored = await session.insertDrawing(png, into: target, name: String(localized: "Drawing"))
            guard stored else { return report() }
            if let path = session.capturedElsewhere {
                session.capturedElsewhere = nil
                notice = .elsewhere(path)
            } else {
                finish()
            }
        case .edit(let drawing):
            switch await session.saveDrawing(png, over: drawing, title: String(localized: "Drawing")) {
            case .overwritten: finish()
            case .savedAsNew(let path, let place): notice = .changed(savedAt: path, link: place)
            case .failed: report()
            }
        case .newNote(let place):
            let title = String(localized: "Drawing")
            let made = await place.show { await session.createDrawingNote(png, in: place.folder, title: title) }
            guard made else { return report() }
            finish()
        }
    }

    /// The alert of the vault view cannot come up over the canvas: it is shown here.
    private func report() {
        failure =
            session.attachmentFailure?.message ?? String(localized: "The capture could not be written to the vault.")
        session.attachmentFailure = nil
    }
}

private struct CanvasView: UIViewRepresentable {
    let canvas: PKCanvasView
    let initial: PKDrawing

    func makeCoordinator() -> PKToolPicker { PKToolPicker() }

    func makeUIView(context: Context) -> PKCanvasView {
        // Always the light look: the picture has a white background, and the inks are the ones it is saved with.
        canvas.overrideUserInterfaceStyle = .light
        canvas.backgroundColor = .white
        canvas.drawingPolicy = .anyInput
        canvas.drawing = initial
        // A drawing from a bigger screen can be scrolled to.
        if !initial.strokes.isEmpty {
            canvas.contentSize = CGSize(width: initial.bounds.maxX, height: initial.bounds.maxY)
        }
        context.coordinator.addObserver(canvas)
        context.coordinator.setVisible(true, forFirstResponder: canvas)
        DispatchQueue.main.async { canvas.becomeFirstResponder() }
        return canvas
    }

    func updateUIView(_ view: PKCanvasView, context: Context) {}
}
