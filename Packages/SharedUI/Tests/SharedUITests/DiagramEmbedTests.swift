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

    /// The limit of a diagram file is a limit of its content: the encrypted container is a third bigger (Base64).
    private struct LockedDiagram {
        let session: VaultSession
        let unlocked: LockSession
        let folder: TempFolder
    }

    private func lockedDiagram(_ content: String) async throws -> LockedDiagram {
        let folder = try TempFolder()
        try folder.write("Docs/big.puml", content)
        let session = try await makeLockSession(folder, services: lockServices())
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        let unlocked = try #require(session.locks.currentSession)
        _ = try AttachmentProtection.encryptInPlace(
            vault: session.vault, path: "Docs/big.puml", key: try session.locks.publicKey(), session: unlocked
        ).get()
        return LockedDiagram(session: session, unlocked: unlocked, folder: folder)
    }

    @Test func aLockedIncludeIsLimitedByItsContentNotByItsContainer() async throws {
        let limit = PlantUMLIncludeResolver.maxFileBytes
        for (size, tooLarge) in [(220_000, false), (limit, false), (limit + 1, true)] {
            let sessionBox = try await lockedDiagram(String(repeating: "a", count: size))
            let (session, unlocked, folder) = (sessionBox.session, sessionBox.unlocked, sessionBox.folder)
            defer { session.stop() }
            let vault = session.vault
            #expect(folder.exists("Docs/big.puml.n62lock"))
            let container = try #require(AttachmentProtection.size(of: "Docs/big.puml.n62lock", in: vault))
            #expect(container > size, "the container is bigger than the content")
            let answer = VaultSession.includedFile("Docs/big.puml", vault: vault, session: unlocked)
            #expect(answer == (tooLarge ? .tooLarge : .text(String(repeating: "a", count: size))), "\(size) bytes")
        }
    }

    @Test func anIncludeNeverReadsALockedNoteThroughTheProtectedFallback() async throws {
        let box = try await lockedDiagram("A -> B\n")
        let (session, unlocked, folder) = (box.session, box.unlocked, box.folder)
        defer { session.stop() }
        let container = try LockedFile.encrypt(Data("# Secret text\n".utf8), to: try session.locks.publicKey())
        try folder.writeBytes("Secret.md.n62lock", Array(container))
        // The protected attachment is still found under its plain name.
        let found = VaultSession.includedFile("Docs/big.puml", vault: session.vault, session: unlocked)
        #expect(found == .text("A -> B\n"))
        // A locked note is not an attachment: it is never decrypted and included as text.
        #expect(VaultSession.includedFile("Secret.md", vault: session.vault, session: unlocked) == .notFound)
    }

    @Test func aLockedEmbedIsLimitedByItsContentNotByItsContainer() async throws {
        let box = try await lockedDiagram("@startuml\n" + String(repeating: "a", count: 900_000))
        let (session, unlocked, folder) = (box.session, box.unlocked, box.folder)
        defer { session.stop() }
        let vault = session.vault
        #expect(folder.exists("Docs/big.puml.n62lock"))
        let container = try #require(AttachmentProtection.size(of: "Docs/big.puml.n62lock", in: vault))
        #expect(container > DiagramEmbeds.maxBytes, "the container is over the limit, the content is not")
        let files = ["big.puml": "Docs/big.puml.n62lock"]
        #expect(DiagramEmbeds.texts(of: files, vault: vault, session: unlocked).count == 1)

        let otherBox = try await lockedDiagram(String(repeating: "a", count: 1_000_001))
        let (other, otherUnlocked, otherFolder) = (otherBox.session, otherBox.unlocked, otherBox.folder)
        defer { other.stop() }
        #expect(otherFolder.exists("Docs/big.puml.n62lock"))
        let otherVault = other.vault
        #expect(DiagramEmbeds.texts(of: files, vault: otherVault, session: otherUnlocked).isEmpty, "content over limit")
    }

    @Test func theConflictLimitOfALockedNoteIsForItsContent() async throws {
        let sessionBox = try await lockedDiagram(String(repeating: "a", count: ConflictsModel.maxTextBytes))
        let (session, _, folder) = (sessionBox.session, sessionBox.unlocked, sessionBox.folder)
        defer { session.stop() }
        #expect(folder.exists("Docs/big.puml.n62lock"))
        let container = try #require(AttachmentProtection.size(of: "Docs/big.puml.n62lock", in: session.vault))
        #expect(container > ConflictsModel.maxTextBytes)
        #expect(container <= ConflictsModel.fileSizeLimit(locked: true))
        #expect(ConflictsModel.fileSizeLimit(locked: false) == ConflictsModel.maxTextBytes)
    }

    /// The page is shown again when the vault is locked, and it must not be given the decrypted diagram once more:
    /// the data is gone before the reload, not after the refresh that ends later.
    @Test func lockingTheVaultDropsTheDecryptedDiagramBeforeThePageIsReloaded() async throws {
        let folder = try TempFolder()
        try folder.write("Docs/flow.mmd", flow)
        try folder.write("Secret.md", "# Secret\n\n![[flow.mmd]]\n")
        let session = try await makeLockSession(folder, services: lockServices(), indexed: true)
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        let host = PreviewHost()
        host.attach(session)
        host.updateLinks(root: session.root, note: "Secret.md")
        host.show(text: "# Secret\n\n![[flow.mmd]]\n", path: "Secret.md")
        #expect(await eventually { !host.controller.environment.embeddedNotes.isEmpty })

        #expect(session.locks.lock())
        #expect(host.controller.environment.embeddedNotes.isEmpty, "gone at once, not after the refresh")
        #expect(host.controller.environment.diagramIncludes == nil)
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
        #expect(VaultSession.mayTouchDiagram(.changed("Docs/flow.puml.n62lock")), "a protected diagram")
        #expect(!VaultSession.mayTouchDiagram(.changed("Docs/pic.png.n62lock")))
        #expect(!VaultSession.mayTouchDiagram(.changed("a.png")))
        #expect(VaultSession.mayTouchDiagram(.subtreeChanged("Docs")))
        #expect(VaultSession.mayTouchDiagram(.rescan))
    }
}
