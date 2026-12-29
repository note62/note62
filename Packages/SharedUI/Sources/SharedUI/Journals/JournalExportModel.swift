import Foundation
import LockKit
import Observation
import PreviewKit
import SwiftUI
import VaultKit

extension EnvironmentValues {
    /// Exports the journal at a vault path; the app puts it here with the dialogs that belong to it.
    @Entry public var exportJournal: EnvironmentAction<String>?
}

/// "Export as PDF…" in the menu of a journal, disabled while a protected one is closed.
public struct JournalExportButton: View {
    private let session: VaultSession
    private let journal: String
    @Environment(\.exportJournal) private var export

    public init(session: VaultSession, journal: String) {
        self.session = session
        self.journal = journal
    }

    public var body: some View {
        Button {
            export?(journal)
        } label: {
            #if os(macOS)
            Text("Export as PDF…")
            #else
            Label("Export as PDF…", icon: .file)
            #endif
        }
        .disabled(export == nil || !session.canExportJournal(journal))
    }
}

/// What to export: the journal at a vault path in the look of `theme`.
public struct JournalExportRequest {
    let journal: String
    let theme: ActiveTheme
    let confirmed: Bool

    /// - Parameter confirmed: the person agreed that everybody who gets the PDF can read it. Without it nothing
    ///   protected is opened.
    public init(journal: String, theme: ActiveTheme, confirmed: Bool) {
        self.journal = journal
        self.theme = theme
        self.confirmed = confirmed
    }
}

/// One export of a journal of a window at a time (ADR 0015, J9). The dialogs belong to the apps.
@MainActor
@Observable
public final class JournalExportModel {
    public private(set) var isBusy = false
    /// Why the last export gave no file.
    public var failure: String?

    public init() {}

    /// Writes the entries of the journal to `url`; `false` leaves what was there and says why in ``failure``.
    public func export(
        _ request: JournalExportRequest, of session: VaultSession, host: PreviewHost, to url: URL
    ) async -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        defer { isBusy = false }
        do {
            try await host.writeJournal(
                request.journal, of: session, theme: request.theme, opensProtected: request.confirmed, to: url)
            return true
        } catch {
            failure = Self.message(error)
            return false
        }
    }

    /// The name of a folder may hold a dot, which ends no extension.
    public static func fileName(of journal: String) -> String {
        TemporaryExports.safeName(VaultPath.name(of: journal) + ".pdf")
    }

    /// The text of a failure, never with anything from an entry.
    public static func message(_ error: any Error) -> String {
        switch error {
        case JournalPDFError.noEntries: String(localized: "The journal has no entries.")
        case JournalPDFError.notAnEntry(let path), JournalPDFError.unreadable(let path):
            String(localized: "The file \(path) could not be read.")
        case JournalPDFError.protectedEntry(let path):
            String(
                localized:
                    "“\(path)” is protected on its own, so it cannot be exported. Remove its protection or protect the whole journal."
            )
        case JournalPDFError.journalClosed:
            String(localized: "The journal was locked, so the export stopped. No file was written.")
        case PreviewExportError.printFailed: String(localized: "The file could not be written.")
        case let error as JournalError: JournalText.message(error)
        default: error.localizedDescription
        }
    }
}

extension View {
    /// Shows that an export is running and why one gave no file.
    public func journalExportState(_ model: JournalExportModel) -> some View {
        overlay {
            if model.isBusy { ProgressView().accessibilityLabel(Text("Preparing the file")) }
        }
        .alert(
            "The journal could not be exported",
            isPresented: Binding(get: { model.failure != nil }, set: { if !$0 { model.failure = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.failure ?? "")
        }
    }
}

extension VaultSession {
    /// Whether the journal can be exported now: a protected one only while it is open. A view that asks follows it.
    public func canExportJournal(_ path: String) -> Bool { !isInLockedFolder(path) || canRead(path) }

    /// The PDF of a protected journal is readable by everybody who gets it, so the person is asked first (docs/16).
    public func journalExportNeedsConfirmation(_ path: String) -> Bool { isInLockedFolder(path) }

    /// The text of an entry for an export: what is typed in a window of the vault, else what is on the disk.
    func journalEntryText(_ path: String, opensProtected: Bool) async throws -> String {
        let isEncrypted = isLockedPath(path)
        let key = session(for: path)
        guard !vault.isInClosedJournal(path), !isEncrypted || (opensProtected && key != nil) else {
            throw JournalPDFError.journalClosed
        }
        // Also an editor kept after a failed save; the one with a change has the newest text.
        let editors = ([self] + siblingSessions()).compactMap { $0.editor(holding: path) }
        if let newest = editors.first(where: \.isDirty) ?? editors.first { return newest.text }
        let vault = vault
        let text = await OffMain.job { () -> String? in
            guard isEncrypted else { return try? vault.readNote(at: path) }
            return key.flatMap { AttachmentProtection.lockedText(vault, path, session: $0) }
        }.value
        guard let text else { throw JournalPDFError.unreadable(path) }
        return text
    }
}

/// Whether an export may go on. Once its journal was seen closed it never may again, also when the journal is opened
/// a moment later.
final class JournalExportPermit: @unchecked Sendable {
    private let isOpen: @Sendable () -> Bool
    private let lock = NSLock()
    private var wasClosed = false

    init(isOpen: @escaping @Sendable () -> Bool) { self.isOpen = isOpen }

    func isValid() -> Bool {
        lock.withLock {
            if !wasClosed { wasClosed = !isOpen() }
            return !wasClosed
        }
    }
}

extension PreviewHost {
    /// Writes all entries of the journal as one PDF. When the journal closes before the file is in its place, the
    /// export stops: `url` is not touched and the temporary files go.
    func writeJournal(
        _ journal: String, of session: VaultSession, theme: ActiveTheme, opensProtected: Bool, to url: URL,
        temporary: TemporaryExports = TemporaryExports(), progress: @escaping (Int) -> Void = { _ in }
    ) async throws {
        let vault = session.vault
        let keys = session.locks.sessionHolder
        let permit = JournalExportPermit {
            (!opensProtected || keys.current != nil) && !vault.isInClosedJournal(journal)
        }
        guard permit.isValid() else { throw JournalPDFError.journalClosed }
        let content = JournalPDFContent(
            title: VaultPath.name(of: journal), paths: try await session.journalEntries(of: journal).map(\.path),
            opensProtected: opensProtected, mayExport: { permit.isValid() },
            read: { try await session.journalEntryText($0, opensProtected: opensProtected) })
        let export = Task {
            try await writeJournalPDF(
                content, to: url, session: session, theme: theme, temporary: temporary, progress: progress)
        }
        let stopObserving = session.locks.onLocked { if !permit.isValid() { export.cancel() } }
        defer { stopObserving() }
        do {
            try await withTaskCancellationHandler {
                try await export.value
            } onCancel: {
                export.cancel()
            }
        } catch is CancellationError where !permit.isValid() {
            throw JournalPDFError.journalClosed
        }
    }
}
