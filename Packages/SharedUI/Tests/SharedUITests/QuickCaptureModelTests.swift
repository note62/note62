import Foundation
import Testing
import VaultKit

@testable import SharedUI

@MainActor @Suite struct QuickCaptureModelTests {
    private func make(_ folder: TempFolder) async throws -> (VaultSession, QuickCaptureModel) {
        let session = try await makeSession(folder)
        let titles = QuickCaptureModel.Titles(quickNote: "Quick note", photo: "Photo", scan: "Scan")
        return (session, QuickCaptureModel(session: session, titles: titles))
    }

    @Test func aSavedTextClosesTheSheetAndClearsTheDraft() async throws {
        let folder = try TempFolder()
        let (session, model) = try await make(folder)
        defer { session.stop() }
        model.beginText(.inbox)
        model.draft = "Idea"
        await model.submitText()
        #expect(model.textKind == nil)
        #expect(model.draft.isEmpty)
        #expect(model.failure == nil)
        #expect(model.saved == "Inbox")
        #expect(folder.exists("Inbox/Idea.md"))
    }

    @Test func aFailedTextKeepsTheSheetAndTheDraft() async throws {
        let folder = try TempFolder()
        // `Inbox` is a file, so nothing can be written into it.
        try folder.write("Inbox", "not a folder")
        let (session, model) = try await make(folder)
        defer { session.stop() }
        model.beginText(.inbox)
        model.draft = "Idea I must not lose"
        await model.submitText()
        #expect(model.textKind == .inbox)
        #expect(model.draft == "Idea I must not lose")
        #expect(model.failure != nil)
        #expect(model.saved == nil)
    }

    @Test func aFailedTaskKeepsTheDraftAndAFixedFolderLetsItBeSaved() async throws {
        let folder = try TempFolder()
        try folder.write("Inbox", "not a folder")
        let (session, model) = try await make(folder)
        defer { session.stop() }
        model.beginText(.task)
        model.draft = "Pay rent"
        await model.submitText()
        #expect(model.textKind == .task)
        #expect(model.draft == "Pay rent")
        #expect(model.failure != nil)
        try folder.remove("Inbox")
        await model.submitText()
        #expect(model.failure == nil)
        #expect(model.textKind == nil)
        #expect(folder.exists("Inbox/Tasks.md"))
    }

    @Test func anEmptyDraftChangesNothing() async throws {
        let folder = try TempFolder()
        let (session, model) = try await make(folder)
        defer { session.stop() }
        model.beginText(.task)
        model.draft = "  "
        await model.submitText()
        #expect(model.textKind == .task)
        #expect(model.failure == nil)
        #expect(!folder.exists("Inbox"))
    }

    @Test func cancellingDropsTheDraft() async throws {
        let folder = try TempFolder()
        let (session, model) = try await make(folder)
        defer { session.stop() }
        model.beginText(.inbox)
        model.draft = "x"
        model.cancelText()
        #expect(model.textKind == nil)
        #expect(model.draft.isEmpty)
    }

    @Test func photoAndScanFailuresAreReportedAndSuccessIsConfirmed() async throws {
        let folder = try TempFolder()
        let (session, model) = try await make(folder)
        defer { session.stop() }
        await model.saveScan([Data([1, 2, 3])])
        #expect(model.failure != nil)
        #expect(model.saved == nil)
        await model.savePhoto(Data([1]), fileExtension: "jpg")
        #expect(model.failure == nil)
        #expect(model.saved == "Inbox")
    }

    @Test func pickerAndNewNoteFailuresAreFailures() async throws {
        let folder = try TempFolder()
        let (session, model) = try await make(folder)
        defer { session.stop() }
        model.report("The scanner failed.")
        #expect(model.failure == .failed(message: "The scanner failed."))
        await model.newNote { true }
        #expect(model.failure == nil)
        await model.newNote { false }
        #expect(model.failure == .failed(message: ""))
        model.dismissFailure()
        #expect(model.failure == nil)
    }

    @Test func textTypedDuringTheWriteIsKeptAndTheSheetStaysOpen() async throws {
        let folder = try TempFolder()
        let (session, model) = try await make(folder)
        defer { session.stop() }
        model.beginText(.inbox)
        model.draft = "First"
        model.afterSnapshot = { model.draft += "\nSecond" }
        await model.submitText()
        #expect(folder.exists("Inbox/First.md"))
        #expect(model.textKind == .inbox)
        #expect(model.draft == "Second")
        #expect(model.saved == "Inbox")
        #expect(model.failure == nil)
        model.afterSnapshot = nil
        await model.submitText()
        #expect(model.textKind == nil)
        #expect(folder.exists("Inbox/Second.md"))
    }

    @Test func aDraftThatNoLongerStartsWithWhatWasSentIsKeptWhole() {
        #expect(QuickCaptureModel.remainder(of: "Other", after: "First") == "Other")
        #expect(QuickCaptureModel.remainder(of: "First more", after: "First") == " more")
        #expect(QuickCaptureModel.remainder(of: "First\n\nmore", after: "First") == "more")
    }

    @Test func aDraftChangedDuringAFailedWriteStaysAsItIs() async throws {
        let folder = try TempFolder()
        try folder.write("Inbox", "not a folder")
        let (session, model) = try await make(folder)
        defer { session.stop() }
        model.beginText(.task)
        model.draft = "Pay"
        model.afterSnapshot = { model.draft = "Pay rent" }
        await model.submitText()
        #expect(model.draft == "Pay rent")
        #expect(model.textKind == .task)
        #expect(model.failure != nil)
    }
}
