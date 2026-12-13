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
    /// Makes a new note in the folder of the tab and shows it (the tab knows how).
    let newNote: () -> Void

    @State private var text: CaptureTextKind?
    @State private var choosingPhoto = false
    @State private var photo: PhotosPickerItem?
    @State private var takingPhoto = false
    @State private var scanning = false
    @State private var confirmation: String?
    @State private var failure: QuickCaptureError?
    @Environment(\.themePalette) private var palette

    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { menu }
            }
            .sheet(item: $text) { kind in
                CaptureTextSheet(kind: kind, save: { save($0, as: kind) }, cancel: { text = nil })
            }
            .photosPicker(isPresented: $choosingPhoto, selection: $photo, matching: .images)
            .onChange(of: photo) { _, item in
                guard let item else { return }
                photo = nil
                Task { await store(item) }
            }
            .fullScreenCover(isPresented: $takingPhoto) {
                CameraPicker(
                    onImage: { data in
                        capture { try await session.capturePhoto(data, fileExtension: "jpg", title: photoTitle) }
                    },
                    onClose: { takingPhoto = false }
                )
                .ignoresSafeArea()
            }
            .fullScreenCover(isPresented: $scanning) {
                DocumentScanner(
                    onPages: { pages in
                        capture { try await session.captureScan(pages: pages, title: scanTitle) }
                    },
                    onClose: { scanning = false }
                )
                .ignoresSafeArea()
            }
            .overlay(alignment: .bottom) { toast }
            .task(id: confirmation) {
                guard confirmation != nil else { return }
                try? await Task.sleep(for: .seconds(2.5))
                if !Task.isCancelled { confirmation = nil }
            }
            .alert(
                "Could not save the capture",
                isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }),
                presenting: failure
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { failure in
                Text(message(for: failure))
            }
    }

    private var photoTitle: String { String(localized: "Photo") }
    private var scanTitle: String { String(localized: "Scan") }

    private var menu: some View {
        Menu {
            Button("New Note", systemImage: "square.and.pencil", action: newNote)
            Button("To Inbox", systemImage: "tray.and.arrow.down") { text = .inbox }
            Button("Task", systemImage: "checkmark.circle") { text = .task }
            Menu("Photo", systemImage: "camera") {
                Button("Choose from Library", systemImage: "photo.on.rectangle") { choosingPhoto = true }
                if CameraPicker.isAvailable {
                    Button("Take Photo", systemImage: "camera") { takingPhoto = true }
                }
            }
            if DocumentScanner.isAvailable {
                Button("Scan Document", systemImage: "doc.viewfinder") { scanning = true }
            }
        } label: {
            Label("Quick Capture", systemImage: "plus")
        }
    }

    @ViewBuilder private var toast: some View {
        if let confirmation {
            Text(confirmation)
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

    private func save(_ input: String, as kind: CaptureTextKind) {
        text = nil
        switch kind {
        case .inbox:
            capture { try await session.captureToInbox(input, fallbackTitle: String(localized: "Quick note")) }
        case .task:
            capture { try await session.captureTask(input) }
        }
    }

    private func store(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self) else {
            failure = .failed(message: "")
            return
        }
        let ext = item.supportedContentTypes.compactMap(\.preferredFilenameExtension).first ?? "jpg"
        capture { try await session.capturePhoto(data, fileExtension: ext, title: photoTitle) }
    }

    /// Runs a capture and tells the user what came of it.
    private func capture<Result>(_ work: @escaping @MainActor () async throws -> Result) {
        Task {
            do {
                _ = try await work()
                confirmation = String(localized: "Saved to \(VaultPath.name(of: session.captureFolder))")
            } catch let error as QuickCaptureError {
                if error != .empty { failure = error }
            } catch {
                failure = .failed(message: error.localizedDescription)
            }
        }
    }

    private func message(for failure: QuickCaptureError) -> String {
        switch failure {
        case .locked: String(localized: "The Inbox folder is protected, so nothing is written to it from here.")
        case .failed(let message) where !message.isEmpty: message
        case .failed, .empty: String(localized: "The capture could not be written to the vault.")
        }
    }
}

extension View {
    /// Adds the "+" of the quick capture to the bar of the view. `newNote` makes a new note in the folder of the tab.
    func quickCapture(session: VaultSession, newNote: @escaping () -> Void) -> some View {
        modifier(QuickCaptureModifier(session: session, newNote: newNote))
    }
}
