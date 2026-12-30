import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// Attaching files other than images to the composer: what the panel attaches, refuses and sends. The agent is
/// scripted (`ScriptedACPAgent`); no process starts and no model is asked anything.
@MainActor
@Suite struct AgentPanelFileTests {
    struct Setup {
        let folder: TempFolder
        let session: VaultSession
        let agent: ScriptedACPAgent
        let panel: AgentPanelModel
    }

    private func setup() async throws -> Setup {
        let folder = try TempFolder()
        try folder.write("Garden.md", "# Garden\n")
        try folder.write("Data/table.csv", "a,b\n1,2\n")
        try folder.write("Data/secret.txt.n62lock", "N62LOCK 1\n{}\nAAAA\n")
        try folder.write("Data/report.pdf", "%PDF-1.7 report")
        try folder.write("Data/sheet.xlsx", "\u{0}\u{1}\u{2}")
        let session = try await makeIndexedSession(folder)
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        settings.addACPAgent(preset: ACPAgentCommand(id: "fake", name: "Fake Agent", executable: "fake-acp"))
        let agent = ScriptedACPAgent([[.text("Seen.")]])
        let panel = AgentPanelModel(
            session: session, settings: settings,
            acpLauncher: { command, directory in try await agent.launcher(command, directory) },
            mcpServers: { _ in [] })
        return Setup(folder: folder, session: session, agent: agent, panel: panel)
    }

    private func finish(_ setup: Setup) {
        setup.panel.shutdown()
        setup.session.stop()
        withExtendedLifetime(setup.folder) {}
    }

    @Test func aFileIsAttachedAndCanBeTakenOff() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        await setup.panel.attachFiles([setup.folder.url.appendingPathComponent("Data/table.csv")])
        #expect(setup.panel.fileAttachments.map(\.name) == ["table.csv"])
        #expect(setup.panel.imageNotice == nil)
        #expect(setup.panel.attachedContext.files == setup.panel.fileAttachments)
        setup.panel.removeFile(setup.panel.fileAttachments[0].id)
        #expect(setup.panel.fileAttachments.isEmpty)
    }

    @Test func aFolderAndAProtectedFileAreRefusedWithAReason() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        await setup.panel.attachFiles([setup.folder.url.appendingPathComponent("Data")])
        #expect(setup.panel.fileAttachments.isEmpty)
        #expect(setup.panel.imageNotice == AgentFileRejection.folder(name: "Data").message)
        await setup.panel.attachFiles([setup.folder.url.appendingPathComponent("Data/secret.txt.n62lock")])
        #expect(setup.panel.fileAttachments.isEmpty)
        #expect(setup.panel.imageNotice == AgentFileRejection.problem(.locked(name: "secret.txt.n62lock")).message)
    }

    @Test func aMessageHoldsAtMostFourFiles() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        let table = setup.folder.url.appendingPathComponent("Data/table.csv")
        await setup.panel.attachFiles(Array(repeating: table, count: AgentFile.maxCount + 1))
        #expect(setup.panel.fileAttachments.count == AgentFile.maxCount)
        #expect(setup.panel.imageNotice == AgentAttachmentText.message(.tooMany))
    }

    @Test func anImageIsCheckedAgainstTheFilesAlreadyAttached() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        // Three PDF files of 3.5 MiB are 10.5 MiB, over the limit of all the attachments together.
        let big = Data("%PDF-".utf8) + Data(count: 3_670_016)
        setup.panel.fileAttachments = (0..<3).map { AgentFile(name: "f\($0).pdf", data: big) }
        await setup.panel.attachImages([.data(makeTestImage(width: 32, height: 24), name: "Pasted image")])
        #expect(setup.panel.imageAttachments.isEmpty)
        #expect(setup.panel.imageNotice == AgentAttachmentText.message(.totalTooLarge))
    }

    @Test func theDirectAPITakesTextAndPDFFromClaudeAndRefusesTheRest() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        setup.panel.selectProvider(.anthropic)
        let data = setup.folder.url.appendingPathComponent("Data")
        await setup.panel.attachFiles([data.appendingPathComponent("report.pdf")])
        #expect(setup.panel.fileAttachments.map(\.name) == ["report.pdf"])
        await setup.panel.attachFiles([data.appendingPathComponent("sheet.xlsx")])
        #expect(setup.panel.fileAttachments.count == 1)
        #expect(setup.panel.imageNotice == AgentAttachmentText.message(.typeUnsupported(name: "sheet.xlsx")))
        // A provider that takes no PDF files refuses the PDF.
        setup.panel.selectProvider(.openAI)
        #expect(setup.panel.firstRefusedFile == .pdfUnsupported(name: "report.pdf"))
    }

    @Test func theFileGoesToTheAgentAndOnlyItsDescriptionStaysWithTheMessage() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        await setup.panel.attachFiles([setup.folder.url.appendingPathComponent("Data/table.csv")])
        setup.panel.draft = "Sum it"
        setup.panel.send()
        #expect(await eventually { !setup.panel.isRunning })
        #expect(setup.panel.fileAttachments.isEmpty)
        let prompt = setup.agent.messages.filter { $0["method"]?.stringValue == "session/prompt" }.flatMap {
            $0["params"]?["prompt"]?.arrayValue ?? []
        }
        #expect(
            prompt.contains { $0["type"]?.stringValue == "resource_link" && $0["name"]?.stringValue == "table.csv" })
        let user = try #require(setup.panel.entries.first { if case .user = $0.kind { true } else { false } })
        #expect(user.attachments.map(\.name) == ["table.csv"])
        #expect(user.isAttachmentAvailable)
    }

    @Test func aRefusedAttachmentIsWordedForThePerson() {
        let failure = AgentFailure(AgentError.attachment(.tooLarge(name: "big.pdf")))
        #expect(failure == .attachment(AgentAttachmentText.message(.tooLarge(name: "big.pdf"))))
        #expect(!failure.allowsRetry)
    }

    /// The texts are in the catalogs of the apps, not the English descriptions of `AgentError` (#1562).
    @Test func anErrorOfTheProviderIsWordedForThePerson() {
        #expect(AgentFailure(AgentError.malformedResponse("cut")) == .other("Unexpected response: cut"))
        #expect(AgentFailure(AgentError.secretStore("denied")) == .other("The Keychain is not available: denied"))
        #expect(AgentFailure(AgentError.turnInProgress) == .other("The previous request is still running."))
        #expect(AgentFailure(AgentError.insecureEndpoint) == .other("The endpoint must use HTTPS."))
    }

    @Test func anSVGImageIsAttachedAsATextFileNotRefused() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        try setup.folder.write("Data/logo.svg", "<svg xmlns=\"http://www.w3.org/2000/svg\"/>\n")
        await setup.panel.attachFiles([setup.folder.url.appendingPathComponent("Data/logo.svg")])
        #expect(setup.panel.imageAttachments.isEmpty)
        #expect(setup.panel.fileAttachments.map(\.name) == ["logo.svg"])
        #expect(setup.panel.fileAttachments.first?.kind == .text)
        #expect(setup.panel.imageNotice == nil)
    }

    @Test func aDamagedPictureIsAttachedAsAFileNotRefused() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        try setup.folder.write("Data/broken.png", "not a picture\n")
        await setup.panel.attachFiles([setup.folder.url.appendingPathComponent("Data/broken.png")])
        #expect(setup.panel.imageAttachments.isEmpty)
        #expect(setup.panel.fileAttachments.map(\.name) == ["broken.png"])
        #expect(setup.panel.imageNotice == nil)
    }

    @Test func aProtectedSVGIsStillRefused() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        try setup.folder.write("Data/logo.svg.n62lock", "N62LOCK 1\n{}\nAAAA\n")
        await setup.panel.attachFiles([setup.folder.url.appendingPathComponent("Data/logo.svg.n62lock")])
        #expect(setup.panel.fileAttachments.isEmpty)
        #expect(setup.panel.imageNotice != nil)
    }
}
