import Foundation
import Testing

@testable import SharedUI

private final class FakeDisk: @unchecked Sendable {
    private let lock = NSLock()
    private var kinds: [String: NewVaultFileSystem.Kind] = [:]
    private var created: [String] = []
    var failing = false

    func set(_ path: String, _ kind: NewVaultFileSystem.Kind) {
        lock.withLock { kinds[path] = kind }
    }

    var createdPaths: [String] { lock.withLock { created } }

    var system: NewVaultFileSystem {
        NewVaultFileSystem(
            kind: { url in self.lock.withLock { self.kinds[url.path] ?? .missing } },
            createFolder: { url in
                if self.failing { throw CocoaError(.fileWriteNoPermission) }
                self.lock.withLock { self.created.append(url.path) }
            })
    }
}

@MainActor
struct NewVaultModelTests {
    private let place = URL(filePath: "/Notes", directoryHint: .isDirectory)

    private func model(_ disk: FakeDisk, name: String = "Work") -> NewVaultModel {
        let model = NewVaultModel(location: place, fileSystem: disk.system)
        model.name = name
        return model
    }

    @Test func nameChecks() {
        #expect(NewVaultNameIssue.check("") == .empty)
        #expect(NewVaultNameIssue.check("  \n ") == .empty)
        #expect(NewVaultNameIssue.check("a/b") == .invalidCharacter)
        #expect(NewVaultNameIssue.check("a:b") == .invalidCharacter)
        #expect(NewVaultNameIssue.check("a\u{0}b") == .invalidCharacter)
        #expect(NewVaultNameIssue.check(".hidden") == .leadingDot)
        #expect(NewVaultNameIssue.check("..") == .leadingDot)
        #expect(NewVaultNameIssue.check(String(repeating: "a", count: 256)) == .tooLong)
        #expect(NewVaultNameIssue.check(String(repeating: "a", count: 255)) == nil)
        #expect(NewVaultNameIssue.check(String(repeating: "č", count: 128)) == .tooLong)
        #expect(NewVaultNameIssue.check(" Moje poznámky ") == nil)
        #expect(NewVaultNameIssue.check("a.b") == nil)
    }

    @Test func untouchedFieldShowsNoHintButCannotCreate() {
        let model = model(FakeDisk(), name: "")
        #expect(model.hint == nil)
        #expect(!model.canCreate)
    }

    @Test func invalidNameDisablesCreateAndGivesReason() {
        let model = model(FakeDisk(), name: "a/b")
        #expect(!model.canCreate)
        #expect(model.hint != nil)
        #expect(model.submit() == nil)
    }

    @Test func createNeedsALocation() {
        let model = NewVaultModel(location: nil, fileSystem: FakeDisk().system)
        model.name = "Work"
        #expect(!model.canCreate)
    }

    @Test func missingFolderIsCreatedWithTrimmedName() {
        let disk = FakeDisk()
        let model = model(disk, name: "  Work ")
        model.createsPara = true
        let request = model.submit()
        #expect(request?.folder.path == "/Notes/Work")
        #expect(request?.isNew == true)
        #expect(request?.createsPara == true)
        #expect(disk.createdPaths == ["/Notes/Work"])
    }

    @Test func existingFolderAsksAndCreatesNothing() {
        let disk = FakeDisk()
        disk.set("/Notes/Work", .folder)
        let model = model(disk)
        model.createsPara = true
        #expect(model.submit() == nil)
        #expect(model.existing?.path == "/Notes/Work")
        #expect(disk.createdPaths.isEmpty)
        #expect(!model.canCreate)
    }

    @Test func openingAnExistingFolderNeverAddsPara() {
        let disk = FakeDisk()
        disk.set("/Notes/Work", .folder)
        let model = model(disk)
        model.createsPara = true
        _ = model.submit()
        let request = model.openExisting()
        #expect(request?.folder.path == "/Notes/Work")
        #expect(request?.isNew == false)
        #expect(request?.createsPara == false)
        #expect(disk.createdPaths.isEmpty)
    }

    @Test func choosingAnotherNameReturnsToTheForm() {
        let disk = FakeDisk()
        disk.set("/Notes/Work", .folder)
        let model = model(disk)
        _ = model.submit()
        model.chooseAnotherName()
        #expect(model.existing == nil)
        #expect(model.canCreate)
        #expect(model.openExisting() == nil)
    }

    @Test func editingTheNameDropsTheQuestion() {
        let disk = FakeDisk()
        disk.set("/Notes/Work", .folder)
        let model = model(disk)
        _ = model.submit()
        model.name = "Other"
        #expect(model.existing == nil)
        #expect(model.submit()?.folder.path == "/Notes/Other")
    }

    @Test func aFileOfTheSameNameIsAnError() {
        let disk = FakeDisk()
        disk.set("/Notes/Work", .other)
        let model = model(disk)
        #expect(model.submit() == nil)
        #expect(model.existing == nil)
        #expect(model.failure != nil)
        #expect(disk.createdPaths.isEmpty)
    }

    @Test func aFailedCreationIsReported() {
        let disk = FakeDisk()
        disk.failing = true
        let model = model(disk)
        #expect(model.submit() == nil)
        #expect(model.failure != nil)
    }

    @Test func changingTheLocationClearsTheQuestion() {
        let disk = FakeDisk()
        disk.set("/Notes/Work", .folder)
        let model = model(disk)
        _ = model.submit()
        model.location = URL(filePath: "/Elsewhere", directoryHint: .isDirectory)
        #expect(model.existing == nil)
    }
}
