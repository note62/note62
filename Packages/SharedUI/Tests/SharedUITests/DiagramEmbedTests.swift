import Foundation
import LockKit
import PreviewKit
import Testing
import VaultKit

@testable import SharedUI

/// `![[flow.puml]]` in a note: the page gets the diagram of the file (docs/04, docs/05).
@MainActor
@Suite struct DiagramEmbedTests {
    private let flow = "flowchart TD\n  A --> B\n"
    private let sequence = "@startuml\nAlice -> Bob\n@enduml\n"

    private func vaultFolder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Docs/flow.mermaid", flow)
        try folder.write("Docs/seq.puml", sequence)
        try folder.write("N.md", "![[flow.mermaid]]\n\n![[seq.puml]]\n\n![[missing.puml]]\n")
        return folder
    }

    private func tree(_ vault: Vault) throws -> NoteLinkIndex {
        let scan = try vault.scan()
        let root = try #require(scan.root)
        return NoteLinkIndex(root: TreeItem(node: root))
    }

    @Test func theTextsAreTheCodeBlocksOfTheFiles() throws {
        let folder = try vaultFolder()
        let vault = try Vault.open(at: folder.url)
        let text = "![[flow.mermaid]] and ![[seq.puml]] and ![[flow.mermaid]] and ![[missing.puml]]"
        let texts = DiagramEmbeds.texts(in: text, from: "N.md", index: try tree(vault), vault: vault)
        #expect(
            texts == [
                "Docs/flow.mermaid.n62diagram.md": "```mermaid\n\(flow)```\n",
                "Docs/seq.puml.n62diagram.md": "```plantuml\n\(sequence)```\n",
            ])
    }

    @Test func anEmbedByTheExactPathReadsTheFile() throws {
        let folder = try vaultFolder()
        try folder.write("Other/Docs/flow.mermaid", "flowchart LR\n  X --> Y\n")
        let vault = try Vault.open(at: folder.url)
        let index = try tree(vault)
        for target in ["Docs/flow.mermaid", "docs/FLOW.mermaid", "/Docs/flow.mermaid"] {
            let texts = DiagramEmbeds.texts(in: "![[\(target)]]", from: "Deep/N.md", index: index, vault: vault)
            #expect(texts == ["Docs/flow.mermaid.n62diagram.md": "```mermaid\n\(flow)```\n"], "\(target)")
        }
        let suffix = DiagramEmbeds.texts(in: "![[Other/Docs/flow.mermaid]]", from: "N.md", index: index, vault: vault)
        #expect(suffix.keys.sorted() == ["Other/Docs/flow.mermaid.n62diagram.md"])
    }

    @Test func everyWrittenTargetOfAnEmbedGetsALinkEntry() throws {
        let folder = try TempFolder()
        try folder.write("Other/Docs/flow.puml", sequence)
        try folder.write("Other/Docs/old.mmd", flow)
        let vault = try Vault.open(at: folder.url)
        let index = try tree(vault)
        let text = """
            ![[/Docs/flow.puml]] ![[Docs/FLOW.plantuml]] ![[Docs/flow.puml|Flow]] ![[Docs/flow.puml#x]]
            ![[ /Docs/old.mmd ]] ![[Docs/old.MERMAID]]
            """
        let files = DiagramEmbeds.files(in: text, from: "N.md", index: index)
        #expect(
            files == [
                "/Docs/flow.puml": "Other/Docs/flow.puml", "Docs/flow.puml": "Other/Docs/flow.puml",
                "/Docs/old.mmd": "Other/Docs/old.mmd",
            ])
        let links = DiagramEmbeds.links(of: files)
        #expect(links["/Docs/flow.puml"]?.path == "Other/Docs/flow.puml.n62diagram.md")
        #expect(links["/Docs/old.mmd"]?.path == "Other/Docs/old.mmd.n62diagram.md")
        let texts = DiagramEmbeds.texts(of: files, vault: vault)
        #expect(Set(texts.keys) == ["Other/Docs/flow.puml.n62diagram.md", "Other/Docs/old.mmd.n62diagram.md"])
    }

    /// A diagram file embedded from a protected note is an attachment like any other (docs/16): protection encrypts it,
    /// and the preview draws it again from its decrypted text while the session is unlocked.
    @Test func aProtectedDiagramFileIsEncryptedWithTheNoteAndDrawnWhileUnlocked() async throws {
        let folder = try TempFolder()
        try folder.write("Docs/flow.mmd", flow)
        try folder.write("Secret.md", "# Secret\n\n![[flow.mmd]]\n")
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        let vault = session.vault
        let root = try #require(try vault.scan().root)
        let plan = AttachmentProtection.planProtection(vault: vault, tree: TreeItem(node: root), notes: ["Secret.md"])
        #expect(plan.exclusive == ["Docs/flow.mmd"], "the diagram file is protected with the note")
        let key = try session.locks.publicKey()
        let unlocked = try #require(session.locks.currentSession)
        _ = try AttachmentProtection.encryptInPlace(
            vault: vault, path: "Docs/flow.mmd", key: key, session: unlocked
        ).get()
        #expect(folder.exists("Docs/flow.mmd.n62lock") && !folder.exists("Docs/flow.mmd"))

        let index = try tree(vault)
        let files = DiagramEmbeds.files(in: "![[flow.mmd]]", from: "Secret.md.n62lock", index: index)
        #expect(files == ["flow.mmd": "Docs/flow.mmd.n62lock"])
        #expect(DiagramEmbeds.links(of: files)["flow.mmd"]?.path == "Docs/flow.mmd.n62diagram.md")
        let drawn = DiagramEmbeds.texts(of: files, vault: vault, session: unlocked)
        #expect(drawn == ["Docs/flow.mmd.n62diagram.md": "```mermaid\n\(flow)```\n"])
        #expect(DiagramEmbeds.texts(of: files, vault: vault).isEmpty, "a locked session shows the embed as missing")
    }

    @Test func aNoteWithoutDiagramsReadsNothing() throws {
        let folder = try vaultFolder()
        let vault = try Vault.open(at: folder.url)
        let index = try tree(vault)
        #expect(
            DiagramEmbeds.texts(
                in: "# T\n![[photo.png]] [[seq.puml]] ![[Other]]", from: "N.md", index: index, vault: vault
            ).isEmpty)
        #expect(!DiagramEmbeds.mightEmbed("[[seq.puml]]"))
        #expect(DiagramEmbeds.mightEmbed("![[seq.PUML]]"))
        #expect(DiagramEmbeds.targets(in: "```\n![[seq.puml]]\n```\n").isEmpty)
    }

    @Test func aFileThatIsTooBigOrNotTextIsAMissingEmbed() throws {
        let folder = try vaultFolder()
        try folder.write("big.puml", String(repeating: "A -> B\n", count: DiagramEmbeds.maxBytes / 7 + 10))
        try folder.writeBytes("bad.mmd", [0xFF, 0xFE, 0xFD])
        let vault = try Vault.open(at: folder.url)
        let texts = DiagramEmbeds.texts(
            in: "![[big.puml]] ![[bad.mmd]]", from: "N.md", index: try tree(vault), vault: vault)
        #expect(texts.isEmpty)
    }

    @Test func theLinksOfTheVaultNameDiagramsByTheirEmbedPath() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let host = PreviewHost()
        host.attach(session)
        host.updateLinks(root: session.root, note: "N.md")
        let links = host.controller.environment.links
        #expect(links["seq.puml"]?.path == "Docs/seq.puml.n62diagram.md")
        #expect(links["Docs/flow.mermaid"]?.path == "Docs/flow.mermaid.n62diagram.md")
        #expect(links["N"]?.path == "N.md")
        #expect(DiagramFile.filePath(fromEmbedPath: "Docs/seq.puml.n62diagram.md") == "Docs/seq.puml")
        #expect(DiagramFile.filePath(fromEmbedPath: "N.md") == nil)
        #expect(DiagramFile.filePath(fromEmbedPath: ".n62diagram.md") == nil)
    }

    @Test func theEmbedFollowsTheFileOnDisk() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let host = PreviewHost()
        host.attach(session)
        host.updateLinks(root: session.root, note: "N.md")
        host.show(text: "![[seq.puml]]\n", path: "N.md")
        let key = "Docs/seq.puml.n62diagram.md"
        #expect(await eventually { host.controller.environment.embeddedNotes[key] != nil })
        #expect(host.controller.environment.embeddedNotes[key]?.contains("Alice -> Bob") == true)
        let before = session.diagramRevision
        try folder.write("Docs/seq.puml", "@startuml\nCarol -> Dave\n@enduml\n")
        #expect(await eventually { session.diagramRevision > before })
        host.refreshDiagramEmbeds()
        #expect(await eventually { host.controller.environment.embeddedNotes[key]?.contains("Carol -> Dave") == true })
        // The note stops embedding it: the text goes away.
        host.show(text: "no diagram\n", path: "N.md")
        #expect(await eventually { host.controller.environment.embeddedNotes.isEmpty })
    }

    @Test func aChangeOfADiagramFileCountsAsARevision() {
        #expect(VaultSession.mayTouchDiagram(.changed("Docs/a.mmd")))
        #expect(VaultSession.mayTouchDiagram(.changed("a.PlantUML")))
        #expect(!VaultSession.mayTouchDiagram(.changed("a.md")))
        #expect(!VaultSession.mayTouchDiagram(.changed("a.png")))
        #expect(VaultSession.mayTouchDiagram(.subtreeChanged("Docs")))
        #expect(VaultSession.mayTouchDiagram(.rescan))
    }
}
