import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// A JSON or YAML file (#832) is an attachment for the vault and opens in the editor as code.
@MainActor
@Suite struct DataFileTreeTests {
    @Test func aDataFileIsAnAttachmentThatOpensInTheEditor() {
        let json = TreeItem(id: "Docs/config.json", name: "config.json", kind: .attachment)
        #expect(json.isDataFile)
        #expect(json.dataFile == .json)
        #expect(json.opensInEditor)
        #expect(json.isAttachment)
        #expect(json.displayName == "config.json")
        #expect(TreeItem(id: "ci.yml", name: "ci.yml", kind: .attachment).dataFile == .yaml)
        let image = TreeItem(id: "a.png", name: "a.png", kind: .attachment)
        #expect(!image.isDataFile)
        #expect(!image.opensInEditor)
        // A note whose name looks like a data file is still a note.
        #expect(TreeItem(id: "x.json", name: "x.json", kind: .note).dataFile == nil)
    }

    @Test func theNameOfADataFileKeepsItsExtension() {
        #expect(LockedNoteName.stem("config.json") == "config.json")
        #expect(LockedNoteName.stem("Docs/ci.YML") == "Docs/ci.YML")
    }

    @Test func aDataFileCanBeAFavoriteAndIsOfferedByQuickOpen() {
        let json = TreeItem(id: "config.json", name: "config.json", kind: .attachment)
        #expect(VaultSession.canBeFavorite(json))
        let root = TreeItem(
            id: "", name: "Vault", kind: .folder,
            children: [json, TreeItem(id: "pic.png", name: "pic.png", kind: .attachment)])
        #expect(VaultSession.candidates(tree: root, indexed: []).map(\.path) == ["config.json"])
    }
}
