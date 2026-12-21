import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// Whether `state` is the failure to open `path` because it no longer exists. A typed helper keeps the enum payload
/// comparison out of the `#expect` closures, which the compiler is slow to type-check on a slower machine.
@MainActor private func isFailedNotFound(_ state: NoteState, _ path: String) -> Bool {
    let expected: NoteState = .failed(path: path, .notFound)
    return state == expected
}

/// Runs `git` in `folder` (a vault that is a repository, as many are). The user's own configuration is not read.
private func git(_ arguments: [String], in folder: URL) async throws -> String {
    try await Task.detached {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = folder
        process.arguments =
            ["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false"]
            + ["-c", "core.autocrlf=false", "-c", "init.defaultBranch=main"] + arguments
        process.environment = gitEnvironment(home: folder.path)
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(bytes: data, encoding: .utf8) ?? ""
        guard process.terminationStatus == 0 else {
            throw NSError(
                domain: "git", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: text])
        }
        return text
    }.value
}

/// The environment of `git`: no configuration of the user, but `DEVELOPER_DIR` stays (`/usr/bin/git` of a Mac is a
/// shim that finds the real one through it).
private func gitEnvironment(home: String) -> [String: String] {
    var environment = [
        "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "HOME": home,
    ]
    if let developerDirectory = ProcessInfo.processInfo.environment["DEVELOPER_DIR"] {
        environment["DEVELOPER_DIR"] = developerDirectory
    }
    return environment
}

/// Whether `git` really runs here (a Mac without the command line tools has the shim but no git).
private let gitIsInstalled: Bool = {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["--version"]
    process.environment = gitEnvironment(home: NSTemporaryDirectory())
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return false }
    process.waitUntilExit()
    return process.terminationStatus == 0
}()

/// Several files change at once, as `git checkout` or a sync client does it, while a note is open (issue 182).
@MainActor
@Suite(.enabled(if: gitIsInstalled)) struct ExternalMultiFileScenarioTests {
    /// A repository with notes on `main`, and a branch `other` that changes the open note and another, removes one and
    /// adds one. The vault is on `main`.
    private func repository() async throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Open.md", "# Open\nmain version\n")
        try folder.write("Changed.md", "# Changed\nmain version\n")
        try folder.write("Removed.md", "# Removed\nonly on main\n")
        try folder.write("Kept/Kept.md", "# Kept\nsame on both\n")
        try await git(["init", "-q"], in: folder.url)
        try await git(["add", "-A"], in: folder.url)
        try await git(["commit", "-q", "-m", "main"], in: folder.url)
        try await git(["checkout", "-q", "-b", "other"], in: folder.url)
        try folder.write("Open.md", "# Open\nother version\n")
        try folder.write("Changed.md", "# Changed\nother version\n")
        try folder.remove("Removed.md")
        try folder.write("Added/Added.md", "# Added\nonly on other\n")
        try await git(["add", "-A"], in: folder.url)
        try await git(["commit", "-q", "-m", "other"], in: folder.url)
        try await git(["checkout", "-q", "main"], in: folder.url)
        return folder
    }

    @Test(.timeLimit(.minutes(2)))
    func aCheckoutWhileANoteIsOpenAndCleanLoadsEverythingAndWritesNothing() async throws {
        let folder = try await repository()
        let session = try await scenarioSession(folder, index: true)
        defer { session.stop() }
        let index = try #require(session.index)
        let (note, buffer) = try #require(await openForEditing(session, "Open.md"))
        #expect(buffer.text == withID("# Open\nmain version\n", path: "Open.md"))

        try await git(["checkout", "-q", "other"], in: folder.url)

        #expect(await eventually { buffer.text == withID("# Open\nother version\n", path: "Open.md") })
        #expect(await eventually { session.root.item(at: "Removed.md") == nil })
        #expect(await eventually { session.root.item(at: "Added/Added.md") != nil })
        #expect(await eventuallyQuery { (try? await index.search("only on other").count) == 1 })
        #expect(await eventuallyQuery { (try? await index.search("only on main").count) == 0 })
        #expect(await eventuallyQuery { (try? await index.search("other version").count) == 2 })
        #expect(note.conflict == nil)
        try await session.settle(folder)
        // The working tree is exactly the branch: the app wrote nothing into the repository.
        let status = try await git(["status", "--porcelain", "--", ".", ":!.note62"], in: folder.url)
        #expect(status.isEmpty, "unexpected changes: \(status)")

        // And back.
        try await git(["checkout", "-q", "main"], in: folder.url)
        #expect(await eventually { buffer.text == withID("# Open\nmain version\n", path: "Open.md") })
        #expect(await eventually { session.root.item(at: "Removed.md") != nil })
        #expect(await eventually { session.root.item(at: "Added") == nil })
        #expect(await eventuallyQuery { (try? await index.search("only on main").count) == 1 })
        #expect(await eventuallyQuery { (try? await index.search("only on other").count) == 0 })
        try await session.settle(folder)
        let after = try await git(["status", "--porcelain", "--", ".", ":!.note62"], in: folder.url)
        #expect(after.isEmpty, "unexpected changes: \(after)")
    }

    @Test(.timeLimit(.minutes(2)))
    func aCheckoutWhileTheOpenNoteHasTypedTextIsAConflictAndOverwritesNothing() async throws {
        let folder = try await repository()
        let session = try await scenarioSession(folder)
        defer { session.stop() }
        let (note, buffer) = try #require(await openForEditing(session, "Open.md"))
        buffer.type("typed on main", in: note)

        try await git(["checkout", "-q", "other"], in: folder.url)

        #expect(await eventually { note.conflict != nil })
        try await session.settle(folder)
        #expect(
            buffer.text == withID("# Open\nmain version\ntyped on main", path: "Open.md"),
            "the typed text is still in the editor")
        #expect(try folder.readText("Open.md") == "# Open\nother version\n", "the branch's file is not overwritten")
        note.saveNow()
        #expect(note.status != .saving, "an unsettled conflict starts no write")
        session.saveOpenNote()
        try await session.settle(folder)
        #expect(try folder.readText("Open.md") == "# Open\nother version\n")
        #expect(try folder.readText("Changed.md") == "# Changed\nother version\n")
        let status = try await git(["status", "--porcelain", "--", ".", ":!.note62"], in: folder.url)
        #expect(status.isEmpty, "unexpected changes: \(status)")
    }

    @Test(.timeLimit(.minutes(2)))
    func aCheckoutThatRemovesTheOpenNoteKeepsTheTypedTextAndLeavesTheRestAlone() async throws {
        let folder = try await repository()
        let session = try await scenarioSession(folder)
        defer { session.stop() }
        try await git(["checkout", "-q", "other"], in: folder.url)
        #expect(await eventually { session.root.item(at: "Added/Added.md") != nil })
        // `Removed.md` exists only on main: open it on main, then go back.
        try await git(["checkout", "-q", "main"], in: folder.url)
        #expect(await eventually { session.root.item(at: "Removed.md") != nil })
        let (note, buffer) = try #require(await openForEditing(session, "Removed.md"))
        buffer.type("typed", in: note)

        try await git(["checkout", "-q", "other"], in: folder.url)

        #expect(await eventually { isFailedNotFound(session.note, "Removed.md") })
        #expect(session.openNote === note)
        #expect(buffer.text == withID("# Removed\nonly on main\ntyped", path: "Removed.md"))
        try await session.settle(folder)
        // Nothing is written until the user saves; then the text is a file again and the branch is not touched.
        #expect(!folder.exists("Removed.md"))
        note.saveNow()
        #expect(await eventually { note.status == .saved })
        #expect(try folder.readText("Removed.md") == withID("# Removed\nonly on main\ntyped\n", path: "Removed.md"))
        #expect(try folder.readText("Open.md") == "# Open\nother version\n")
    }
}

/// What Finder does to files of a vault while the app has a note open (issue 182).
@MainActor
@Suite struct FinderScenarioTests {
    @Test(.timeLimit(.minutes(1)))
    func duplicatingTheOpenNoteLeavesTheEditorAndShowsTheCopy() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\ntext\n")
        let session = try await scenarioSession(folder, index: true)
        defer { session.stop() }
        let (note, buffer) = try #require(await openForEditing(session, "A.md"))
        buffer.type(" typed", in: note)

        try folder.copy("A.md", "A copy.md")

        #expect(await eventually { session.root.item(at: "A copy.md") != nil })
        try await session.settle(folder)
        #expect(session.openNote === note)
        #expect(note.conflict == nil)
        #expect(buffer.text == withID("# A\ntext\n typed"))
        #expect(try folder.readText("A copy.md") == "# A\ntext\n")
        // Two notes with the same title and content are two notes (the copy is not taken for the original moved).
        let index = try #require(session.index)
        #expect(await eventuallyQuery { (try? await index.notes().count) == 2 })
        let paths = try await index.notes().map(\.path).sorted()
        #expect(paths == ["A copy.md", "A.md"])
        #expect(Set(try await index.notes().map(\.id)).count == 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func movingTheNoteIntoAFolderAndBackIsFollowedByTheTree() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\ntext\n")
        try folder.makeFolder("Archive")
        let session = try await scenarioSession(folder)
        defer { session.stop() }
        _ = try #require(await openForEditing(session, "A.md"))

        try folder.move("A.md", "Archive/A.md")
        #expect(await eventually { session.tabs.isEmpty })
        #expect(await eventually { session.root.item(at: "Archive/A.md") != nil })

        try folder.move("Archive/A.md", "A.md")
        #expect(await eventually { session.root.item(at: "A.md") != nil })
        // Back at the old place: the note shows again when it is opened, with the content of the file.
        session.select("A.md")
        #expect(await eventually { session.openNote?.path == "A.md" })
        #expect(session.note == .loaded(path: "A.md", text: "# A\ntext\n"))
    }

    @Test(.timeLimit(.minutes(1)))
    func throwingTheNoteInTheTrashLeavesTheTypedTextInTheEditor() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\ntext\n")
        let trash = folder.url.deletingLastPathComponent().appendingPathComponent("trash-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: trash) }
        let session = try await scenarioSession(folder)
        defer { session.stop() }
        let (note, buffer) = try #require(await openForEditing(session, "A.md"))
        buffer.type("typed", in: note)

        try FileManager.default.moveItem(at: folder.absolute("A.md"), to: trash.appendingPathComponent("A.md"))

        #expect(await eventually { isFailedNotFound(session.note, "A.md") })
        #expect(session.openNote === note)
        #expect(buffer.text == withID("# A\ntext\ntyped"))
        // What is in the Trash is untouched: the app does not write into it, and does not write A.md by itself.
        try await session.settle(folder)
        #expect(!folder.exists("A.md"))
        #expect(try String(contentsOf: trash.appendingPathComponent("A.md"), encoding: .utf8) == "# A\ntext\n")
    }

    @Test(.timeLimit(.minutes(1)))
    func replacingTheNoteTheWayFinderDoesIsLoaded() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\nbefore\n")
        let session = try await scenarioSession(folder)
        defer { session.stop() }
        let (note, buffer) = try #require(await openForEditing(session, "A.md"))

        try folder.replaceLikeFinder("A.md", "# A\nreplaced in Finder\n")

        #expect(await eventually { buffer.text == withID("# A\nreplaced in Finder\n") })
        try await session.settle(folder)
        #expect(note.conflict == nil)
        #expect(try folder.readText("A.md") == "# A\nreplaced in Finder\n")
    }
}
