#if os(macOS)
import AppKit
import Foundation
import SwiftUI
import Testing
import ThemeKit
import VaultKit

@testable import SharedUI

/// #1534: the dialog of the protection was cut at the top and at the bottom when its content was taller than the
/// sheet. The content has to take the height the sheet gives it. The views are measured only, no window is made.
@MainActor
@Suite struct LockFlowFormTests {
    /// The lowest window of the app (`RootView`).
    private static let lowWindow: CGFloat = 440

    private func form(_ model: LockFlowModel) -> some View {
        LockFlowForm(model: model, palette: .fallback, onClose: {}, sharedChoice: { Button("Encrypt a copy") {} })
    }

    private func height(_ view: some View, in sheet: CGFloat) -> CGFloat {
        NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: 440, height: sheet)).height
    }

    /// The height the content asks for when nothing limits it: the size of the sheet.
    private func idealHeight(_ view: some View) -> CGFloat {
        NSHostingController(rootView: view.fixedSize(horizontal: false, vertical: true))
            .sizeThatFits(in: CGSize(width: 440, height: 10_000)).height
    }

    /// Keep the result until the end of the test: the folder is deleted with it.
    private func vault() throws -> TempFolder {
        let folder = try lockNotesFolder()
        try folder.write("Private/Chart.md", "# Chart\n\n![[chart.png]] ![[plan.png]]\n")
        try folder.write("Secret.md", "# Secret\n\n![[chart.png]]\n")
        try folder.write("Public.md", "# Public\n\n![[chart.png]]\n")
        try folder.writeBytes("attachments/chart.png", [0x89, 0x50, 0x4E, 0x47])
        try folder.writeBytes("attachments/plan.png", [0x89, 0x50, 0x4E, 0x47])
        return folder
    }

    @Test(arguments: [LockFlow.lock(path: "Private", isFolder: true), .lock(path: "Secret.md", isFolder: false)])
    func theFirstSetUpFitsALowSheet(_ flow: LockFlow) async throws {
        let folder = try vault()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { withExtendedLifetime(folder) { session.stop() } }
        let model = LockFlowModel(session: session, flow: flow)
        await model.loadPlan()
        #expect(model.needsSetUp)
        #expect(height(form(model), in: Self.lowWindow) <= Self.lowWindow)

        #expect(await model.perform() == false)
        #expect(model.error != nil, "no password was typed")
        #expect(height(form(model), in: Self.lowWindow) <= Self.lowWindow, "with an error")
    }

    /// The line of the counts has its place before they are known.
    @Test func theSheetOfAFolderOpensInItsFinalHeight() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { withExtendedLifetime(folder) { session.stop() } }
        let model = LockFlowModel(session: session, flow: .lock(path: "Private", isFolder: true))
        let first = idealHeight(form(model))
        await model.loadPlan()
        #expect(model.folderNotices == ["2 notes will be encrypted."])
        #expect(idealHeight(form(model)) == first)
    }

    /// The counts of a folder come after the dialog opened: a sheet that keeps its first height must not cut it.
    @Test func thePlanReadAfterTheDialogOpenedFitsTheFirstHeight() async throws {
        let folder = try vault()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { withExtendedLifetime(folder) { session.stop() } }
        let model = LockFlowModel(session: session, flow: .lock(path: "Private", isFolder: true))
        let first = idealHeight(form(model))
        await model.loadPlan()
        #expect(model.plan.shared.map(\.path) == ["attachments/chart.png"])
        #expect(idealHeight(form(model)) > first)
        #expect(height(form(model), in: first) <= first)
    }

    /// A folder is called a folder, and only what there is gets counted.
    @Test func theTextsFitWhatIsProtected() async throws {
        let folder = try vault()
        try folder.write("Files/list.csv", "a,b")
        let session = try await makeLockSession(folder, services: lockServices())
        defer { withExtendedLifetime(folder) { session.stop() } }
        func model(_ path: String, isFolder: Bool = true) async -> LockFlowModel {
            let model = LockFlowModel(session: session, flow: .lock(path: path, isFolder: isFolder))
            await model.loadPlan()
            return model
        }
        let mixed = await model("Private")
        #expect(mixed.message.hasPrefix("The notes and files in this folder"))
        #expect(mixed.folderNotices.first == "3 notes and 2 other files will be encrypted.")
        #expect(await model("Files").folderNotices == ["1 files will be encrypted."])
        let note = await model("Secret.md", isFolder: false)
        #expect(note.message.hasPrefix("The note will be encrypted.") && note.folderNotices.isEmpty)
    }

    /// Nothing is said when nothing is left to encrypt.
    @Test func aFolderWithNothingToEncryptHasNoCounts() async throws {
        let folder = try lockNotesFolder()
        try FileManager.default.createDirectory(
            at: folder.url.appendingPathComponent("Empty"), withIntermediateDirectories: true)
        let session = try await makeLockSession(folder, services: lockServices())
        defer { withExtendedLifetime(folder) { session.stop() } }
        let model = LockFlowModel(session: session, flow: .lock(path: "Empty", isFolder: true))
        await model.loadPlan()
        #expect(model.folderScope == FolderScope(notes: 0, files: 0))
        #expect(model.folderNotices.isEmpty)
    }

    @Test func theRecoveryKeyFitsALowSheet() async throws {
        let store = MemoryKeyStore()
        await store.setFailsToStore(true)
        let folder = try vault()
        let session = try await makeLockSession(folder, services: lockServices(store: store))
        defer { withExtendedLifetime(folder) { session.stop() } }
        let model = LockFlowModel(session: session, flow: .lock(path: "Secret.md", isFolder: false))
        await model.loadPlan()
        model.password = "pw"
        model.repeated = "pw"
        #expect(await model.perform() == false)
        #expect(model.recovery != nil && session.locks.deviceKeyStoreFailed)
        #expect(height(form(model), in: Self.lowWindow) <= Self.lowWindow)
    }

    /// Content that fits a low window keeps its height whatever the sheet offers: a sheet grows with it as before.
    @Test func lowContentIsNeitherShrunkNorStretched() {
        func sheet(_ rows: Int) -> some View {
            SheetLayout(title: Text(verbatim: "Title")) {
                ForEach(0..<rows, id: \.self) { Text(verbatim: "Row \($0)") }
            } controls: {
                Button("OK") {}
            }
        }
        let low = idealHeight(sheet(5))
        #expect(low < 420 && idealHeight(sheet(8)) > low)
        #expect(height(sheet(5), in: 100) == low && height(sheet(5), in: 900) == low)
        let tall = idealHeight(sheet(20))
        #expect(tall > 500 && tall < 900)
        #expect(height(sheet(20), in: 500) == 500 && height(sheet(20), in: 900) == tall)
    }
}
#endif
