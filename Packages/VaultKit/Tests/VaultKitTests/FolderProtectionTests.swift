import Foundation
import Testing

@testable import VaultKit

/// What is known about the protected folders when their marks cannot be read (docs/16).
@Suite struct FolderProtectionTests {
    /// Files whose name is in `evicted` are without their content; downloads are only noted.
    private final class Cloud: CloudFileSource, @unchecked Sendable {
        private let lock = NSLock()
        private var evicted: Set<String> = []
        private var requests: [String] = []
        var requested: [String] { lock.withLock { requests } }
        func evict(_ name: String) { lock.withLock { _ = evicted.insert(name) } }
        func isDataless(path: String, flags: UInt32) -> Bool {
            lock.withLock { evicted.contains(URL(fileURLWithPath: path).lastPathComponent) }
        }
        func requestDownload(of url: URL) { lock.withLock { requests.append(url.lastPathComponent) } }
    }

    private final class Env {
        let root: URL
        let vault: Vault
        let cloud = Cloud()
        var marks: URL { root.appendingPathComponent(".note62/locked-folders") }
        var protection: FolderProtection { FolderProtection(vault: vault) }

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("protection-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            vault = try Vault.open(at: root, cloud: cloud)
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        func name(of folder: String) -> String { JournalStore.identifier(for: folder) + ".json" }

        func write(_ name: String, _ text: String) throws {
            try FileManager.default.createDirectory(at: marks, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: marks.appendingPathComponent(name))
        }

        func mark(_ folder: String) throws { try write(name(of: folder), #"{"version":1,"path":"\#(folder)"}"#) }
    }

    enum Loss: CaseIterable { case placeholder, dataless, damaged }

    private func lose(_ folder: String, _ loss: Loss, in env: Env) throws {
        let name = env.name(of: folder)
        switch loss {
        case .placeholder: try env.write(CloudPlaceholder.name(for: name), "")
        case .dataless:
            try env.mark(folder)
            env.cloud.evict(name)
        case .damaged: try env.write(name, "not json")
        }
    }

    @Test func marksThatCanBeReadAreComplete() throws {
        let env = try Env()
        #expect(env.protection.marks() == .init())
        try env.mark("Private")
        let marks = env.protection.marks()
        #expect(marks.folders == ["Private"])
        #expect(marks.isComplete)
        #expect(marks.resolved(among: []) == (["Private"], false))
    }

    @Test(arguments: Loss.allCases)
    func aMarkThatCannotBeReadIsRecognizedByItsFolder(loss: Loss) throws {
        let env = try Env()
        try env.mark("Private")
        try lose("Work/Diary", loss, in: env)
        let marks = env.protection.marks()
        #expect(!marks.isComplete)
        #expect(marks.folders == ["Private"])
        // The folder itself, one below it, and the folders of the vault without it.
        #expect(marks.resolved(among: ["Notes", "Work/Diary"]) == (["Private", "Work/Diary"], false))
        #expect(marks.resolved(among: ["Work/Diary/2026"]) == (["Private", "Work/Diary"], false))
        #expect(marks.resolved(among: ["Notes", "Work"]) == (["Private"], true))
        #expect(JournalAgentAccess(vault: env.vault).protectedFolders() == nil)
        #expect(env.cloud.requested.isEmpty)
        env.protection.requestDownload(of: marks)
        #expect(env.cloud.requested == [env.name(of: "Work/Diary")])
    }

    @Test func aFolderInTheOtherNormalizationIsRecognized() throws {
        let env = try Env()
        let folder = "De\u{301}ník"
        try env.write(env.name(of: folder.precomposedStringWithCanonicalMapping), "")
        let marks = env.protection.marks()
        #expect(!marks.resolved(among: [folder.decomposedStringWithCanonicalMapping]).isUnclear)
        // What is recognized can be removed, too.
        try env.protection.removeUnread(folder.decomposedStringWithCanonicalMapping)
        #expect(env.protection.marks() == .init())
    }

    @Test func aFileThatIsTheMarkOfNoFolderDoesNotHoldTheAppBack() throws {
        let env = try Env()
        try env.write("broken.json", "not json")
        let marks = env.protection.marks()
        #expect(marks.resolved(among: []) == ([], false))
        // Agents stay out, as before.
        #expect(JournalAgentAccess(vault: env.vault).protectedFolders() == nil)
    }

    @Test(.enabled(if: geteuid() != 0, "root ignores the permissions"))
    func marksThatCannotBeListedAreUnclear() throws {
        let env = try Env()
        try env.mark("Private")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: env.marks.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: env.marks.path) }
        #expect(env.protection.marks().resolved(among: ["Private"]) == ([], true))
    }

    @Test(arguments: Loss.allCases)
    func aMarkThatCannotBeReadCanBeRemoved(loss: Loss) throws {
        let env = try Env()
        try env.mark("Private")
        try lose("Work", loss, in: env)
        try env.protection.removeUnread("Work")
        #expect(env.protection.marks() == .init(folders: ["Private"]))
        try env.protection.removeUnread("Work")
    }

    @Test func noFolderIsNamedInTheSharedContainerWhileItIsUnclear() throws {
        let vault = UUID()
        let list = { (isUnclear: Bool) in
            SharePlaces.list(
                vault: vault, folders: ["Inbox", "Private", "Work"], locked: ["Private"], isUnclear: isUnclear,
                inbox: "Inbox", webClips: "WebClips")
        }
        #expect(list(false).folders == ["Work"])
        #expect(list(true).folders.isEmpty)
    }

    @Test func theListOfARemovedVaultGoes() throws {
        let env = try Env()
        let places = SharePlaces(vault: UUID(), folders: ["Work"])
        try places.save(to: env.root)
        SharePlaces.remove(ofVaults: [UUID()], in: env.root)
        #expect(SharePlaces.load(from: env.root) == places)
        SharePlaces.remove(ofVaults: [UUID(), places.vault], in: env.root)
        #expect(SharePlaces.load(from: env.root) == nil)
    }
}
