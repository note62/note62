import Foundation
import Testing

/// The bars of the iPhone and the iPad (docs/09, "Lišty"): flat and without the glass plates of the system. A new
/// screen or button cannot bring them back.
@Suite struct BarRulesSourceTests {
    /// The iOS sources with a bar, by their path from the root.
    private static func sources() throws -> [String: String] {
        let root = ControlRulesSourceTests.repositoryRoot
        var result: [String: String] = [:]
        for folder in ["Apps/Note62-iOS", "Packages/EditorKit/Sources/EditorKit/Platform"] {
            let base = root.appendingPathComponent(folder)
            let files = try #require(FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil))
            for case let url as URL in files where url.pathExtension == "swift" {
                guard folder.hasPrefix("Apps") || url.lastPathComponent.hasSuffix("+iOS.swift") else { continue }
                result[url.lastPathComponent] = try String(contentsOf: url, encoding: .utf8)
            }
        }
        return result
    }

    private static func count(_ pattern: String, in text: String) -> Int {
        text.matches(of: try! Regex(pattern)).count  // swiftlint:disable:this force_try
    }

    @Test func everyToolbarItemHasNoPlate() throws {
        for (name, text) in try Self.sources() where name != "FlatBars.swift" {
            let items = Self.count(#"\bToolbarItem(Group)?\("#, in: text)
            let flat = Self.count(#"\.sharedBackgroundVisibility\(\.hidden\)"#, in: text)
            #expect(items == flat, "\(name): use FlatToolbarItem, or hide the plate of the item (docs/09)")
        }
    }

    @Test func everyTitledScreenHasTheFlatBar() throws {
        for (name, text) in try Self.sources() where name.hasSuffix("+iOS.swift") == false {
            let titles = Self.count(#"\.navigationTitle\("#, in: text)
            let bars = Self.count(#"\.flatBar\(\)"#, in: text)
            #expect(bars >= titles, "\(name): a screen with a bar takes .flatBar() (docs/09)")
        }
    }

    /// Between two buttons a title has little room, and in some languages it is longer than in English. The panel of
    /// the agent has icons beside its one word.
    @Test func everyTitleBetweenTwoButtonsTakesTwoLines() throws {
        for (name, text) in try Self.sources()
        where !["FlatBars.swift", "AgentSheet.swift"].contains(name) && !name.hasSuffix("+iOS.swift") {
            guard text.contains("placement: .cancellationAction"), text.contains("placement: .confirmationAction")
            else { continue }
            #expect(Self.count(#"\.flatBar\(title: "#, in: text) > 0, "\(name): use .flatBar(title:) (docs/09)")
        }
    }

    /// Selecting notes replaces the whole screen, so the bar is set outside of it.
    @Test func theSelectionOfNotesKeepsTheFlatBar() throws {
        for (name, text) in try Self.sources() {
            guard let selecting = text.range(of: ".noteSelecting(session)") else { continue }
            #expect(text[selecting.upperBound...].contains(".flatBar()"), "\\(name): .flatBar() after .noteSelecting")
        }
    }

    /// A pushed screen takes the back button without the plate, and with it the swipe back.
    @Test func everyPushedScreenHasTheFlatBackButton() throws {
        for (name, text) in try Self.sources() where name != "FlatBars.swift" {
            let pushes = Self.count(#"\.navigationDestination\(|\bNavigationLink(\("[^"]*"\))? \{"#, in: text)
            let flat = Self.count(#"\.flatBack\(\)"#, in: text)
            #expect(flat >= pushes, "\\(name): the destination of a push takes .flatBack() (docs/09)")
        }
    }

    /// The field of `.searchable` is a glass plate that cannot be changed; screens take `FlatSearchField`.
    @Test func noScreenHasTheSearchFieldOfTheSystem() throws {
        for (name, text) in try Self.sources() {
            #expect(Self.count(#"\.searchable\("#, in: text) == 0, "\(name): use FlatSearchField (docs/09)")
        }
    }

    /// A sheet of less than the full height is glass unless it paints its background.
    @Test func everyPartialSheetIsOpaque() throws {
        for (name, text) in try Self.sources() where name != "FlatBars.swift" {
            let partial = Self.count(#"\.presentationDetents\("#, in: text)
            let flat = Self.count(#"\.flatSheet\(\)"#, in: text)
            #expect(flat >= partial, "\(name): a sheet of part of the height takes .flatSheet() (docs/09)")
        }
    }

    /// The path of the folder has a width of its own: the bar would squeeze it to a few letters otherwise.
    @Test func theFolderPathHasTheWidthOfItsRoom() throws {
        let column = try #require(try Self.sources()["NoteColumn.swift"])
        #expect(column.contains("NoteBarPath.width("))
        #expect(column.contains(".truncationMode(.middle)"))
    }

    /// Notes has Sort before New Note, the outermost button, on the iPhone and the iPad. A later modifier puts its item
    /// further left, so Sort comes after the capture button.
    @Test func theTreeHasSortBeforeNewNote() throws {
        let tree = try #require(try Self.sources()["NotesTree.swift"])
        let capture = try #require(tree.range(of: ".quickCapture(session: session, newNote: newNotePlace("))
        for sort in ["{ TreeSortMenu() }", "FavoritesSortPicker()", "{ TagSortMenu() }"] {
            #expect(tree[capture.upperBound...].contains(sort))
            #expect(!tree[..<capture.lowerBound].contains(sort))
        }
    }

    /// A tap on New Task adds a task; its long press, and its VoiceOver actions, offer New Habit… and nothing else.
    @Test func theLongPressOfNewTaskOffersOnlyNewHabit() throws {
        let menu = try #require(try Self.sources()["QuickCaptureMenu.swift"])
        let start = try #require(menu.range(of: "        case .newTask:\n            Menu {"))
        let rest = menu[start.upperBound...]
        let end = try #require(rest.range(of: "\n        }\n    }\n"))
        let button = String(rest[..<end.lowerBound])
        #expect(Self.count(#"\b(Button|Menu|Toggle|Picker|ForEach|TemplateMenu)\b"#, in: button) == 2)
        #expect(Self.count(#"Button\("New Habit…"[^{]*\{ makeHabit\(\) \}"#, in: button) == 2)
        let tap = try #require(button.range(of: "primaryAction: {"))
        #expect(button[tap.upperBound...].contains("beginText(.task)"))
        #expect(menu.contains("button == .newTask ? session.treeNewNoteFolder : newNote.folder"))
    }

    /// New Journal is a button of the bar that looks like New Note and New Task, not a row under the journals.
    @Test func newJournalIsInTheBar() throws {
        let column = try #require(try Self.sources()["JournalsColumn.swift"])
        #expect(Self.count(#"NewBarLabel\(title: "New Journal", icon: \.add\)"#, in: column) == 1)
        #expect(Self.count(#""New Journal""#, in: column) == 1)
        let screen = try #require(try Self.sources()["JournalScreen.swift"])
        #expect(screen.contains(#"Button("Journal Settings", icon: .settings, action: editSettings)"#))
    }

    /// More at the end of the bottom bar took over the menu at the top left of the iPhone (#1726).
    @Test func noScreenHasTheMenuAtTheTopLeft() throws {
        for (name, text) in try Self.sources() {
            #expect(Self.count(#"(AppIconView\(|icon: )\.menu\b"#, in: text) == 0, "\(name): use More (docs/09)")
        }
        let bar = try #require(try Self.sources()["PlaceBar.swift"])
        let places = try #require(bar.range(of: "ForEach(places"))
        #expect(bar[places.upperBound...].contains(#"button("More", icon: .more"#))
    }

    /// The form of the system has gray cards on a gray page in every theme (#1689).
    @Test func everyFormHasTheCardsOfTheTheme() throws {
        // The sheets of EditorKit have no theme of the app.
        for (name, text) in try Self.sources() where name != "CardForm.swift" && !name.hasSuffix("+iOS.swift") {
            #expect(Self.count(#"\bForm \{"#, in: text) == 0, "\(name): use CardForm (docs/09)")
            // A list that is not plain has cards.
            let lists = Self.count(#"\bList(\([^\n]*\))? \{"#, in: text)
            let plain = Self.count(#"\.listStyle\(\.plain\)"#, in: text)
            #expect(plain >= lists, "\(name): use CardList, or .listStyle(.plain) (docs/09)")
        }
    }
}
