import Foundation
import Testing

@testable import SharedUI

/// #1540: the choice for attachments that other notes use too is the same on the Mac, the iPhone and the iPad.
@MainActor
@Suite struct LockFlowSharedChoiceTests {
    private static let picture: [UInt8] = [0x89, 0x50, 0x4E, 0x47]

    private func vault() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Private/Secret.md", "# Secret\n\n![[chart.png]]\n")
        try folder.write("Public.md", "# Public\n\n![[chart.png]]\n")
        try folder.writeBytes("attachments/chart.png", Self.picture)
        return folder
    }

    /// Protects through the dialog with `choice`, `nil` for the one it starts with. Returns the encrypted attachments.
    private func protect(
        _ flow: LockFlow, _ choice: SharedAttachmentChoice?, in folder: TempFolder
    ) async throws -> [String] {
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        let dialog = LockFlowModel(session: session, flow: flow)
        await dialog.loadPlan()
        #expect(dialog.plan.shared.map(\.path) == ["attachments/chart.png"])
        if let choice { dialog.sharedChoice = choice }
        #expect(await dialog.perform())
        #expect(folder.exists("Private/Secret.md.n62lock") && !folder.exists("Private/Secret.md"))
        #expect(try fileBytes(folder, "attachments/chart.png") == Data(Self.picture), "the other note keeps its file")
        let all = FileManager.default.enumerator(atPath: folder.url.path)?.allObjects as? [String] ?? []
        return all.filter { $0.contains(".png") && $0.hasSuffix(".n62lock") }
    }

    @Test(arguments: [
        LockFlow.lock(path: "Private/Secret.md", isFolder: false), .lock(path: "Private", isFolder: true),
    ])
    func theChoiceOfTheDialogDecides(_ flow: LockFlow) async throws {
        #expect(try await protect(flow, nil, in: try vault()).count == 1, "a copy is encrypted unless asked otherwise")
        #expect(try await protect(flow, .copy, in: try vault()).count == 1)
        #expect(try await protect(flow, .keepReadable, in: try vault()).isEmpty)
    }

    /// Both dialogs show the part of SharedUI, with a control for the same options.
    @Test(arguments: ["Apps/Note62-iOS/LockViews.swift", "Packages/SharedUI/Sources/SharedUI/LockFlowForm.swift"])
    func bothDialogsShowTheSamePart(_ path: String) throws {
        let root = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let source = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        #expect(source.contains("LockFlowAttachments(model: model)"))
    }
}
