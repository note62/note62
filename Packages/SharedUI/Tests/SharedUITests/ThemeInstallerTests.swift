import Foundation
import Testing
import ThemeKit
import VaultKit

@testable import SharedUI

private func themeJSON(
    id: String = "night", appearances: String = "[\"dark\"]", tokens: String = "{\"dark\": {\"accent\": \"#FF8800\"}}"
) -> String {
    """
    {"id": "\(id)", "name": "Theme \(id)", "version": "1.2.0", "author": "Ada", "appearances": \(appearances),
     "tokens": \(tokens)}
    """
}

/// A temporary folder with the themes folder of the app and a place for `.note62theme` files.
@MainActor
private struct Sandbox {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("theme-installer-\(UUID().uuidString)")
    var themes: URL { root.appendingPathComponent("Themes") }
    var inbox: URL { root.appendingPathComponent("Inbox") }

    init() throws {
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }

    /// A `.note62theme` file of a theme with `json` (its `id` names the folder).
    func package(_ json: String, id: String = "night") throws -> URL {
        let folder = root.appendingPathComponent("source-" + UUID().uuidString).appendingPathComponent(id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: folder.appendingPathComponent("theme.json"))
        let file = inbox.appendingPathComponent(id + "-" + UUID().uuidString + ".note62theme")
        try ThemePackage.export(themeFolder: folder, to: file)
        return file
    }

    func model() -> AppearanceModel {
        let model = AppearanceModel(store: MemoryAppearanceStore())
        model.reloadUserThemes(applicationSupport: themes)
        return model
    }
}

@MainActor
@Suite struct ThemeInstallerTests {
    @Test func previewShowsTheFactsAndInstallsNothing() throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let model = box.model()
        let file = try box.package(themeJSON())
        let preview = try model.previewTheme(archive: AppearanceModel.readThemeFile(file))
        #expect(preview.name == "Theme night")
        #expect(preview.author == "Ada")
        #expect(preview.version == "1.2.0")
        #expect(!preview.supportsLight && preview.supportsDark)
        #expect(!preview.replacesInstalled)
        #expect(preview.lowContrastCount == 0)
        #expect(model.userThemes.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: box.themes.appendingPathComponent("night").path))
    }

    @Test func previewReportsLowContrast() throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let json = themeJSON(tokens: "{\"dark\": {\"text\": \"#222222\", \"background\": \"#232323\"}}")
        let preview = try box.model().previewTheme(archive: AppearanceModel.readThemeFile(box.package(json)))
        #expect((preview.lowContrastPairs[.dark] ?? 0) > 0)
        #expect(preview.lowContrastPairs[.light] == nil)
        #expect(preview.lowContrastCount == preview.lowContrastPairs[.dark])
    }

    @Test func installsAValidPackageIntoTheThemesFolder() throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let model = box.model()
        let archive = try AppearanceModel.readThemeFile(box.package(themeJSON()))
        let loaded = try model.installTheme(archive: archive, replacing: false)
        #expect(loaded.theme.id == "night")
        #expect(model.userThemes.map(\.theme.id) == ["night"])
        #expect(model.themes(for: .dark).map(\.id).contains("night"))
        #expect(FileManager.default.fileExists(atPath: box.themes.appendingPathComponent("night/theme.json").path))
    }

    @Test func aSecondInstallOfTheSameIdAsksFirst() throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let model = box.model()
        let archive = try AppearanceModel.readThemeFile(box.package(themeJSON()))
        try model.installTheme(archive: archive, replacing: false)
        #expect(throws: ThemePackageError.idCollision("night")) {
            try model.installTheme(archive: archive, replacing: false)
        }
        let preview = try model.previewTheme(archive: archive)
        #expect(preview.replacesInstalled)
        let newer = themeJSON().replacingOccurrences(of: "1.2.0", with: "2.0.0")
        let replaced = try model.installTheme(
            archive: AppearanceModel.readThemeFile(box.package(newer)), replacing: true)
        #expect(replaced.theme.version == "2.0.0")
        #expect(model.userThemes.map(\.theme.version) == ["2.0.0"])
    }

    @Test func anInstalledThemeWhoseCSSLeavesThePackageIsUsedWithoutItAndSaysSo() throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let folder = box.themes.appendingPathComponent("night")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(themeJSON().utf8).write(to: folder.appendingPathComponent("theme.json"))
        let css = folder.appendingPathComponent("preview.css")
        try Data("p { background: url(https://example.invalid/a.png) }".utf8).write(to: css)
        let model = box.model()
        model.selectForBothModes(theme: "night")
        #expect(model.active(system: .dark).theme.id == "night" && model.active(system: .dark).previewCSS == nil)
        let problem = try #require(model.problems.first)
        #expect(model.problems.count == 1 && problem.folder == "night" && problem.notice != nil)
        #expect(problem.issues.first?.contains("example.invalid") == true)
        try Data("p { color: red }".utf8).write(to: css)
        model.reloadUserThemes()
        #expect(model.problems.isEmpty && model.active(system: .dark).previewCSS == "p { color: red }")
    }

    @Test func aBrokenInstalledThemeIsReplacedByAValidPackage() throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let broken = box.themes.appendingPathComponent("night")
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: broken.appendingPathComponent("theme.json"))
        let model = box.model()
        #expect(model.userThemes.isEmpty && model.problems.count == 1)
        let importer = ThemeImportModel()
        importer.begin(file: try box.package(themeJSON()), appearance: model)
        guard case .confirm(let preview)? = importer.stage else { Issue.record("expected the confirmation"); return }
        #expect(preview.replacesInstalled)
        importer.confirm(preview, appearance: model)
        guard case .offerUse? = importer.stage else { Issue.record("expected the offer"); return }
        #expect(model.userThemes.map(\.theme.id) == ["night"])
        #expect(model.problems.isEmpty)
    }

    @Test func aBuiltInIdIsRefused() throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let model = box.model()
        let json = themeJSON(id: "paper", appearances: "[\"light\"]", tokens: "{\"light\": {\"accent\": \"#FF8800\"}}")
        let archive = try AppearanceModel.readThemeFile(box.package(json, id: "paper"))
        #expect(throws: ThemePackageError.reservedID("paper")) { try model.previewTheme(archive: archive) }
        #expect(throws: ThemePackageError.reservedID("paper")) {
            try model.installTheme(archive: archive, replacing: true)
        }
        #expect(model.userThemes.isEmpty)
    }

    @Test func aFileThatIsNoPackageIsRejectedWithAMessage() throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let model = box.model()
        let file = box.inbox.appendingPathComponent("broken.note62theme")
        try Data("not a zip".utf8).write(to: file)
        let importer = ThemeImportModel()
        importer.begin(file: file, appearance: model)
        guard case .failed(let message)? = importer.stage else { Issue.record("expected a failure"); return }
        #expect(!message.isEmpty)
        #expect(model.userThemes.isEmpty)
        importer.dismiss()
        #expect(importer.stage == nil)
    }

    @Test func aMissingFileIsRejected() throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let importer = ThemeImportModel()
        importer.begin(file: box.inbox.appendingPathComponent("missing.note62theme"), appearance: box.model())
        guard case .failed? = importer.stage else { Issue.record("expected a failure"); return }
    }

    @Test func theFlowConfirmsInstallsAndUsesTheTheme() throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let model = box.model()
        let importer = ThemeImportModel()
        importer.begin(file: try box.package(themeJSON()), appearance: model)
        guard case .confirm(let preview)? = importer.stage else { Issue.record("expected the confirmation"); return }
        #expect(preview.name == "Theme night")
        importer.confirm(preview, appearance: model)
        guard case .offerUse(let theme)? = importer.stage else { Issue.record("expected the offer"); return }
        #expect(theme.id == "night")
        #expect(model.settings.darkTheme == "note62")
        importer.useNow(theme, appearance: model)
        #expect(importer.stage == nil)
        // A dark-only theme is chosen for the dark appearance only.
        #expect(model.settings.darkTheme == "night")
        #expect(model.settings.lightTheme == "note62")
    }

    /// The alert closes (and the stage is cleared) before its button action runs; the action gets what was shown.
    @Test func theButtonsWorkAfterTheAlertHasClosedTheStage() throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let model = box.model()
        let importer = ThemeImportModel()
        importer.begin(file: try box.package(themeJSON()), appearance: model)
        guard case .confirm(let preview)? = importer.stage else { Issue.record("expected the confirmation"); return }
        importer.dismiss()
        importer.confirm(preview, appearance: model)
        guard case .offerUse(let theme)? = importer.stage else { Issue.record("expected the offer"); return }
        #expect(model.userThemes.map(\.theme.id) == ["night"])
        importer.dismiss()
        importer.useNow(theme, appearance: model)
        #expect(model.settings.darkTheme == "night")
    }

    @Test func cancellingTheConfirmationInstallsNothing() throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let model = box.model()
        let importer = ThemeImportModel()
        importer.begin(file: try box.package(themeJSON()), appearance: model)
        importer.dismiss()
        #expect(importer.stage == nil)
        #expect(model.userThemes.isEmpty)
    }

    @Test func aThemeForBothAppearancesIsUsedForBoth() throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let model = box.model()
        let json = themeJSON(
            id: "duo", appearances: "[\"light\", \"dark\"]",
            tokens: "{\"light\": {\"accent\": \"#0044AA\"}, \"dark\": {\"accent\": \"#FF8800\"}}")
        let importer = ThemeImportModel()
        importer.begin(file: try box.package(json, id: "duo"), appearance: model)
        guard case .confirm(let preview)? = importer.stage else { Issue.record("expected the confirmation"); return }
        importer.confirm(preview, appearance: model)
        guard case .offerUse(let theme)? = importer.stage else { Issue.record("expected the offer"); return }
        importer.useNow(theme, appearance: model)
        #expect(model.settings.lightTheme == "duo" && model.settings.darkTheme == "duo")
    }

    @Test func removingATheme() throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let model = box.model()
        try model.installTheme(archive: AppearanceModel.readThemeFile(box.package(themeJSON())), replacing: false)
        model.select(theme: "night", for: .dark)
        #expect(model.canRemoveTheme(id: "night"))
        #expect(model.removeTheme(id: "night"))
        #expect(model.userThemes.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: box.themes.appendingPathComponent("night").path))
        #expect(model.settings.darkTheme == "note62")
        #expect(model.active(system: .dark).theme.id == "note62")
    }

    @Test func aBuiltInOrUnknownThemeCannotBeRemoved() throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let model = box.model()
        #expect(!model.canRemoveTheme(id: "paper"))
        #expect(!model.removeTheme(id: "paper"))
        #expect(!model.removeTheme(id: "../escape"))
    }

    @Test func aThemeInTheVaultFolderIsNotLoaded() throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let vault = box.root.appendingPathComponent("Vault/.note62/themes/night")
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        try Data(themeJSON().utf8).write(to: vault.appendingPathComponent("theme.json"))
        let model = box.model()
        #expect(model.userThemes.isEmpty)
        #expect(model.problems.isEmpty)
    }
}

@MainActor
@Suite struct ThemeFileRoutingTests {
    private func makeModel() -> AppModel {
        AppModel(
            store: InMemoryVaultStore(), bookmarks: FakeBookmarks().service,
            welcomeNote: { WelcomeNote(fileName: "Welcome.md", text: "# Welcome\n") },
            watcherBackend: .polling(interval: 0.1))
    }

    @Test func aThemePackageIsATheme_aNoteIsNot() {
        let theme = URL(fileURLWithPath: "/tmp/Night.NOTE62THEME")
        let note = URL(fileURLWithPath: "/tmp/Note.md")
        #expect(ExternalFileTypes.isTheme(theme))
        #expect(!ExternalFileTypes.isSupported(theme))
        #expect(!ExternalFileTypes.isTheme(note))
        #expect(ExternalFileTypes.isSupported(note))
        #expect(!ExternalFileTypes.isTheme(URL(string: "https://example.com/a.note62theme")!))
    }

    @Test func aThemeFromFinderGoesToTheWindowNotToTheNotes() async throws {
        let model = makeModel()
        let opener = NoteLinkOpener()
        opener.register(model)
        let theme = URL(fileURLWithPath: "/tmp/Night.note62theme")
        opener.handle([theme])
        #expect(await eventually { model.pendingThemeFiles == [theme] })
        #expect(opener.fileQueue.isEmpty)
        #expect(model.fileFailure == nil)
    }

    @Test func aNoteFromFinderIsNotTakenAsATheme() async throws {
        let model = makeModel()
        let opener = NoteLinkOpener()
        opener.register(model)
        opener.handle([URL(fileURLWithPath: "/tmp/Note.md")])
        _ = await eventually { opener.fileQueue.isEmpty }
        #expect(model.pendingThemeFiles.isEmpty)
    }

    @Test func aThemeWaitsForAWindow() {
        let opener = NoteLinkOpener()
        opener.handle([URL(fileURLWithPath: "/tmp/Night.note62theme")])
        #expect(opener.themeQueue.count == 1)
    }
}
