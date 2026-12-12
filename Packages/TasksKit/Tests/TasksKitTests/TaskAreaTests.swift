import Foundation
import Testing

@testable import TasksKit

private func entry(_ path: String, _ text: String = "t") -> TaskEntry {
    TaskEntry(notePath: path, task: TaskItem.parseAll(in: "- [ ] \(text)\n")[0])
}

private let resolver = TaskAreaResolver(
    areasFolder: "Areas", projectsFolder: "Projects", knownAreas: ["Health", "Work"])

private func keys(_ buckets: [TaskBucket]) -> [TaskBucketKey] { buckets.map(\.key) }

@Suite struct TaskPlacementTests {
    @Test func areaAndProjectFromFolders() {
        #expect(resolver.placement(ofNote: "Areas/Health/run.md", taskArea: nil).area?.name == "Health")
        #expect(resolver.placement(ofNote: "Projects/Website/plan.md", taskArea: nil).project == "Website")
        #expect(resolver.placement(ofNote: "Projects/Website/plan.md", taskArea: nil).area == nil)
    }

    @Test func nestedFoldersCountToTheFirstSubfolder() {
        let placement = resolver.placement(ofNote: "Areas/Health/Fitness/Running/a.md", taskArea: nil)
        #expect(placement.area == TaskAreaAssignment(name: "Health", fromProperty: false, hasFolder: true))
        #expect(placement.topLevelFolder == "Areas")
    }

    @Test func noteDirectlyInARoleFolderBelongsToNoAreaOrProject() {
        #expect(resolver.placement(ofNote: "Areas/loose.md", taskArea: nil).area == nil)
        #expect(resolver.placement(ofNote: "Projects/loose.md", taskArea: nil).project == nil)
    }

    @Test func siblingFolderWithTheSamePrefixIsNotTheRoleFolder() {
        #expect(resolver.placement(ofNote: "Areas2/Health/a.md", taskArea: nil).area == nil)
        #expect(resolver.placement(ofNote: "Area/Health/a.md", taskArea: nil).area == nil)
    }

    @Test func roleFolderMayBeNested() {
        let nested = TaskAreaResolver(areasFolder: "Para/Areas", projectsFolder: "Para/Projects")
        #expect(nested.placement(ofNote: "Para/Areas/Home/a.md", taskArea: nil).area?.name == "Home")
        #expect(nested.placement(ofNote: "Para/Projects/X/a.md", taskArea: nil).project == "X")
        #expect(nested.placement(ofNote: "Areas/Home/a.md", taskArea: nil).area == nil)
        #expect(nested.placement(ofNote: "Para/a.md", taskArea: nil).topLevelFolder == "Para")
    }

    @Test func taskAreaWinsOverTheFolder() {
        let placement = resolver.placement(ofNote: "Areas/Health/a.md", taskArea: "Work")
        #expect(placement.area == TaskAreaAssignment(name: "Work", fromProperty: true, hasFolder: true))
    }

    @Test func taskAreaWorksOutsideAnyAreaFolderAndWithoutRoles() {
        #expect(resolver.placement(ofNote: "Inbox/a.md", taskArea: "Health").area?.name == "Health")
        #expect(resolver.placement(ofNote: "a.md", taskArea: "Health").area?.name == "Health")
        let none = TaskAreaResolver()
        #expect(none.placement(ofNote: "a.md", taskArea: "Health").area?.fromProperty == true)
        #expect(none.placement(ofNote: "Areas/Health/a.md", taskArea: nil).area == nil)
    }

    @Test func taskAreaMatchesFolderWithoutRegardToCaseAndUnicodeForm() {
        #expect(resolver.placement(ofNote: "a.md", taskArea: "  health ").area?.name == "Health")
        let accents = TaskAreaResolver(areasFolder: "Oblasti", knownAreas: ["Zdraví"])
        // decomposed "i" + combining acute
        let decomposed = "Zdravi\u{301}"
        let area = accents.placement(ofNote: "a.md", taskArea: decomposed).area
        #expect(area?.hasFolder == true)
        #expect(area?.name == "Zdraví".precomposedStringWithCanonicalMapping)
    }

    @Test func taskAreaOfAnAreaThatDoesNotExistIsKeptAndMarked() {
        let area = resolver.placement(ofNote: "a.md", taskArea: "Helth").area
        #expect(area == TaskAreaAssignment(name: "Helth", fromProperty: true, hasFolder: false))
    }

    @Test func emptyTaskAreaFallsBackToTheFolder() {
        #expect(resolver.placement(ofNote: "Areas/Work/a.md", taskArea: "").area?.fromProperty == false)
        #expect(resolver.placement(ofNote: "Areas/Work/a.md", taskArea: " \n ").area?.name == "Work")
    }

    @Test func renamedAreaFolderIsJustTheNewName() {
        // The role follows the rename (VaultKit), so the resolver is simply built with the new path.
        let renamed = TaskAreaResolver(areasFolder: "Oblasti", knownAreas: ["Zdraví"])
        #expect(renamed.placement(ofNote: "Oblasti/Zdraví/a.md", taskArea: nil).area?.name == "Zdraví")
        #expect(renamed.placement(ofNote: "Areas/Zdraví/a.md", taskArea: nil).area == nil)
    }

    @Test func rootNoteHasNoTopLevelFolder() {
        #expect(resolver.placement(ofNote: "a.md", taskArea: nil).topLevelFolder == nil)
        #expect(resolver.placement(ofNote: "Notes/a.md", taskArea: nil).topLevelFolder == "Notes")
    }

    @Test func slashesAndEmptyComponentsAreTolerated() {
        #expect(resolver.placement(ofNote: "/Areas//Work/a.md", taskArea: nil).area?.name == "Work")
        let trailing = TaskAreaResolver(areasFolder: "Areas/")
        #expect(trailing.placement(ofNote: "Areas/Work/a.md", taskArea: nil).area?.name == "Work")
    }

    @Test func emptyRoleFolderIsNoRole() {
        let empty = TaskAreaResolver(areasFolder: "", projectsFolder: "")
        #expect(empty.placement(ofNote: "Work/a.md", taskArea: nil).area == nil)
        #expect(empty.placement(ofNote: "Work/a.md", taskArea: nil).project == nil)
    }
}

@Suite struct TaskGroupingTests {
    private let all = [
        entry("Areas/Work/a.md", "w1"),
        entry("Areas/health/b.md", "h1"),
        entry("Projects/Site/c.md", "s1"),
        entry("Inbox/d.md", "i1"),
        entry("root.md", "r1"),
        entry("Areas/Work/Projects/e.md", "w2"),
        entry("Areas/Work/f.md", "w3"),
    ]

    @Test func byTopLevelFolderNeedsNoSetup() {
        let buckets = TaskAreaResolver().group(all, by: .topLevelFolder)
        #expect(keys(buckets) == [.folder("Areas"), .folder("Inbox"), .folder("Projects"), .unassigned])
        #expect(buckets[0].entries.map(\.task.text) == ["w1", "h1", "w2", "w3"])  // keeps the input order
        #expect(buckets[3].entries.map(\.task.text) == ["r1"])
    }

    @Test func byAreaSeparatesNoAreaAndSortsIgnoringCase() {
        let buckets = resolver.group(all, by: .area)
        #expect(keys(buckets) == [.area("health"), .area("Work"), .unassigned])
        #expect(buckets[1].entries.map(\.task.text) == ["w1", "w2", "w3"])
        #expect(buckets[2].entries.map(\.task.text) == ["s1", "i1", "r1"])
    }

    @Test func byAreaWithoutRolesPutsEverythingInNoArea() {
        let buckets = TaskAreaResolver().group(all, by: .area)
        #expect(keys(buckets) == [.unassigned])
        #expect(buckets[0].entries.count == all.count)
    }

    @Test func byProject() {
        let buckets = resolver.group(all, by: .project)
        #expect(keys(buckets) == [.project("Site"), .unassigned])
        #expect(buckets[0].entries.map(\.task.text) == ["s1"])
        #expect(buckets[1].entries.count == 6)
    }

    @Test func taskAreaPropertyMovesTasksBetweenAreas() {
        let areas = ["Projects/Site/c.md": "Work", "Areas/Work/a.md": "Health"]
        let buckets = resolver.group(all, by: .area) { areas[$0] }
        let byKey = Dictionary(uniqueKeysWithValues: buckets.map { ($0.key, $0.entries.map(\.task.text)) })
        #expect(byKey[.area("Work")] == ["s1", "w2", "w3"])
        // "Health" (from the property, spelled like the folder) and the folder "health" are one group.
        #expect(byKey[.area("Health")] == ["w1", "h1"])
        #expect(byKey[.unassigned] == ["i1", "r1"])
    }

    @Test func unknownAreaFormsItsOwnMarkedGroupAndDifferentSpellingsMerge() {
        let notes = [entry("a.md", "1"), entry("b.md", "2"), entry("c.md", "3")]
        let areas = ["a.md": "Helth", "b.md": "helth", "c.md": "Work"]
        let buckets = resolver.group(notes, by: .area) { areas[$0] }
        #expect(keys(buckets) == [.area("Helth"), .area("Work")])
        #expect(buckets[0].hasFolder == false)
        #expect(buckets[0].entries.count == 2)
        #expect(buckets[1].hasFolder == true)
    }

    @Test func folderAvailabilityDoesNotDependOnTheOrderOfTasks() {
        let noKnown = TaskAreaResolver(areasFolder: "Areas")
        let areas = ["Inbox/a.md": "Work"]
        let first = noKnown.group([entry("Inbox/a.md"), entry("Areas/Work/b.md")], by: .area) { areas[$0] }
        let second = noKnown.group([entry("Areas/Work/b.md"), entry("Inbox/a.md")], by: .area) { areas[$0] }
        #expect(first.map(\.hasFolder) == [true])
        #expect(second.map(\.hasFolder) == [true])
    }

    @Test func projectsWithinAreas() {
        let buckets = TaskAreaResolver(areasFolder: "Areas", projectsFolder: "Areas/Work/Projects")
            .group(all, by: .area, projectsWithinAreas: true)
        let work = buckets.first { $0.key == .area("Work") }
        #expect(work?.entries.count == 3)
        #expect(work?.subgroups.map(\.key) == [.unassigned])  // "Areas/Work/Projects/e.md" is directly in the folder
        let nested = TaskAreaResolver(areasFolder: "Areas", projectsFolder: "Areas/Work")
            .group(all, by: .area, projectsWithinAreas: true)
        let nestedWork = nested.first { $0.key == .area("Work") }
        #expect(nestedWork?.subgroups.map(\.key) == [.project("Projects"), .unassigned])
        #expect(nestedWork?.subgroups.flatMap(\.entries).count == nestedWork?.entries.count)
    }

    @Test func projectsWithinAreasViaTaskAreaProperty() {
        let notes = [
            entry("Projects/Site/a.md", "1"), entry("Projects/Site/b.md", "2"), entry("Projects/App/c.md", "3"),
        ]
        let areas = ["Projects/Site/a.md": "Work", "Projects/Site/b.md": "Work", "Projects/App/c.md": "Health"]
        let buckets = resolver.group(notes, by: .area, projectsWithinAreas: true) { areas[$0] }
        #expect(keys(buckets) == [.area("Health"), .area("Work")])
        #expect(buckets[1].subgroups.map(\.key) == [.project("Site")])
        #expect(buckets[1].subgroups[0].entries.map(\.task.text) == ["1", "2"])
        #expect(buckets[0].subgroups.map(\.key) == [.project("App")])
    }

    @Test func subgroupsAreEmptyWithoutTheOption() {
        #expect(resolver.group(all, by: .area).allSatisfy { $0.subgroups.isEmpty })
    }

    @Test func emptyInputGivesNoGroups() {
        for grouping in TaskGrouping.allCases { #expect(resolver.group([], by: grouping).isEmpty) }
    }

    @Test func taskAreaIsAskedOncePerNoteAndOnlyForAreaGrouping() {
        final class Counter: @unchecked Sendable { var calls: [String] = [] }
        let counter = Counter()
        let notes = [entry("a.md"), entry("a.md"), entry("b.md")]
        _ = resolver.group(notes, by: .area) {
            counter.calls.append($0)
            return nil
        }
        #expect(counter.calls.sorted() == ["a.md", "b.md"])
        counter.calls = []
        _ = resolver.group(notes, by: .topLevelFolder) {
            counter.calls.append($0)
            return nil
        }
        _ = resolver.group(notes, by: .project) {
            counter.calls.append($0)
            return nil
        }
        #expect(counter.calls.isEmpty)
    }

    @Test func topLevelFoldersAreDistinctByCaseButUnicodeFormsMerge() {
        let notes = [entry("Café/a.md"), entry("Cafe\u{301}/b.md"), entry("cafe/c.md")]
        let buckets = TaskAreaResolver().group(notes, by: .topLevelFolder)
        #expect(buckets.count == 2)
        #expect(buckets.first { $0.key == .folder("Café".precomposedStringWithCanonicalMapping) }?.entries.count == 2)
    }
}
