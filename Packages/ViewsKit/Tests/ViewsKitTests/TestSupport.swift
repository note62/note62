import Foundation
import IndexKit
import TasksKit
import VaultKit

@testable import ViewsKit

/// The reference day of the fixtures (`Fixtures/ViewsVault/README.md`).
let referenceToday = TaskDate(year: 2026, month: 12, day: 10)!
let utc = TimeZone(secondsFromGMT: 0)!
let testContext = ViewContext(today: referenceToday, timeZone: utc)

func day(_ year: Int, _ month: Int, _ day: Int) -> TaskDate { TaskDate(year: year, month: month, day: day)! }

/// A temporary copy of `Fixtures/ViewsVault` (or an empty vault) with an index next to it.
final class TestVault {
    let root: URL
    let indexDirectory: URL
    private let base: URL
    let vault: Vault

    init(copyingFixture: Bool = true) throws {
        base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("viewskit-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent("vault", isDirectory: true)
        indexDirectory = base.appendingPathComponent("support/index", isDirectory: true)
        if copyingFixture {
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: Self.fixture, to: root)
        } else {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        vault = try Vault.open(at: root)
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    /// `Fixtures/ViewsVault` of the repository.
    static var fixture: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/ViewsVault", isDirectory: true)
    }

    /// The directory of the golden files of the editor tests.
    static var goldenDirectory: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden", isDirectory: true)
    }

    func url(_ relative: String) -> URL { root.appendingPathComponent(relative) }

    func read(_ relative: String) throws -> String { try String(contentsOf: url(relative), encoding: .utf8) }

    func readData(_ relative: String) throws -> Data { try Data(contentsOf: url(relative)) }

    func write(_ relative: String, _ text: String) throws {
        try writeData(relative, Data(text.utf8))
    }

    func writeData(_ relative: String, _ data: Data) throws {
        let target = url(relative)
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: target)
    }

    /// The index of the vault, up to date.
    func indexed() async throws -> (index: VaultIndex, indexer: VaultIndexer) {
        let index = try VaultIndex.open(vault: vault, directory: indexDirectory)
        let indexer = VaultIndexer(vault: vault, index: index)
        _ = try await indexer.sync()
        return (index, indexer)
    }

    func engine() async throws -> ViewEngine {
        ViewEngine(index: try await indexed().index, context: testContext)
    }
}

func parseDefinition(_ block: String) throws -> ViewDefinition {
    try ViewDefinition.parse(block: block).get()
}
