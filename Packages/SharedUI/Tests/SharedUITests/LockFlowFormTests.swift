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
        let session = try await makeLockSession(try vault(), services: lockServices())
        defer { session.stop() }
        let model = LockFlowModel(session: session, flow: flow)
        await model.loadPlan()
        #expect(model.needsSetUp)
        #expect(height(form(model), in: Self.lowWindow) <= Self.lowWindow)

        #expect(await model.perform() == false)
        #expect(model.error != nil, "no password was typed")
        #expect(height(form(model), in: Self.lowWindow) <= Self.lowWindow, "with an error")
        #expect(idealHeight(form(model)) > Self.lowWindow, "a sheet that has the room shows everything")
    }

    /// The counts of a folder come after the dialog opened: a sheet that keeps its first height must not cut it.
    @Test func thePlanReadAfterTheDialogOpenedFitsTheFirstHeight() async throws {
        let session = try await makeLockSession(try vault(), services: lockServices())
        defer { session.stop() }
        let model = LockFlowModel(session: session, flow: .lock(path: "Private", isFolder: true))
        let first = idealHeight(form(model))
        await model.loadPlan()
        #expect(idealHeight(form(model)) > first)
        #expect(height(form(model), in: first) <= first)
    }

    /// Every vault has a password of its own: the first set-up names the vault. A folder is called a folder.
    @Test func theTextsNameTheVaultAndTheFolder() async throws {
        let session = try await makeLockSession(try vault(), services: lockServices())
        defer { session.stop() }
        let folder = LockFlowModel(session: session, flow: .lock(path: "Private", isFolder: true))
        let note = LockFlowModel(session: session, flow: .lock(path: "Secret.md", isFolder: false))
        #expect(!session.vault.name.isEmpty && folder.setUpMessage.contains("“\(session.vault.name)”"))
        #expect(folder.message.contains("this folder") && !folder.message.contains("this note"))
        #expect(note.message.contains("this note"))
    }

    @Test func theRecoveryKeyFitsALowSheet() async throws {
        let store = MemoryKeyStore()
        await store.setFailsToStore(true)
        let session = try await makeLockSession(try vault(), services: lockServices(store: store))
        defer { session.stop() }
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
