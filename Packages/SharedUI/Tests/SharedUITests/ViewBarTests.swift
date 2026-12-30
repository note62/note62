import Foundation
import Testing
import VaultKit
import ViewsKit

@testable import SharedUI

private func definition(_ text: String) throws -> ViewDefinition {
    guard case .success(let definition) = ViewDefinition.parse(block: text) else {
        throw CocoaError(.fileReadCorruptFile)
    }
    return definition
}

@Suite struct ViewBarTests {
    @Test func everyLayoutHasAFilterAndOnlyWhatItCanDoBesides() throws {
        #expect(ViewBar.sections(for: try definition("type: table").layout) == [.filter, .sort, .group, .properties])
        #expect(
            ViewBar.sections(for: try definition("type: kanban\nitems: notes\nby: status").layout)
                == [.filter, .sort, .group])
        #expect(ViewBar.sections(for: try definition("type: calendar").layout) == [.filter, .properties])
    }

    @Test func anIconSaysItsNameAndWhatItIsSetTo() {
        let filter = ViewBarSection.filter.title
        #expect(ViewBar.tooltip(of: .filter, activity: .none) == filter)
        #expect(ViewBar.tooltip(of: .filter, activity: .count(4)) == "\(filter): 4")
        #expect(ViewBar.tooltip(of: .filter, activity: .text("title ↑")) == "\(filter): title ↑")
    }

    @Test func aNarrowBarLosesTheTitlesThenTheStateAndThenTheActions() {
        #expect(ViewBarDetail.allCases.map(\.showsTitles) == [true, false, false, false])
        #expect(ViewBarDetail.allCases.map(\.showsState) == [true, true, false, false])
        #expect(ViewBarDetail.allCases.map(\.showsActions) == [true, true, true, false])
    }

    @Test func aViewWithNothingSetShowsNothingOnItsButtons() throws {
        let plain = try definition("type: table")
        for section in ViewBarSection.allCases {
            #expect(ViewBar.activity(of: section, in: plain) == .none)
        }
    }

    @Test func theFilterCountsTheFoldersTagsAndFilters() throws {
        let text = "type: table\nsource: [folder:P, tag:a, tag:b]\nfilter: status = active"
        let value = try definition(text)
        #expect(ViewBar.activity(of: .filter, in: value) == .count(4))
        #expect(ViewBar.activity(of: .filter, in: try definition("type: table\nsource: folder:P")) == .count(1))
    }

    @Test func theSortNamesTheFirstColumnAndCountsTheRest() throws {
        let one = try definition("type: table\nsort: modified desc")
        #expect(ViewBar.activity(of: .sort, in: one) == .text("modified ↓"))
        let two = try definition("type: table\nsort: title, modified desc")
        #expect(ViewBar.activity(of: .sort, in: two) == .text("title ↑ +1"))
    }

    @Test func theGroupingAndThePropertiesShowWhatTheViewHas() throws {
        let table = try definition("type: table\ncolumns: [title, status, due]\ngroup: status")
        #expect(ViewBar.activity(of: .group, in: table) == .text("status ↑"))
        #expect(ViewBar.activity(of: .properties, in: table) == .count(3))
        let board = try definition("type: kanban\nitems: notes\nby: status")
        #expect(ViewBar.activity(of: .group, in: board) == .text("status"))
        let tasks = try definition("type: kanban\nitems: tasks")
        #expect(ViewBar.activity(of: .group, in: tasks) == .text(String(localized: "State")))
        let calendar = try definition("type: calendar\ndaily: Daily")
        #expect(ViewBar.activity(of: .properties, in: calendar) == .text("Daily"))
    }

    @Test func aKindAndTheLayoutOfItsTemplateHaveTheSameName() throws {
        for kind in NewViewKind.allCases {
            let layout = try definition(kind.template).layout
            #expect(ViewTypeName.name(of: layout) == ViewTypeName.name(of: kind))
        }
        let names = Set(NewViewKind.allCases.map { ViewTypeName.name(of: $0) })
        #expect(names.count == NewViewKind.allCases.count)
    }

    @MainActor
    @Test func aFreshViewIsNotSavedAndItsTabHasTheNameOfItsKind() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await makeIndexedSession(folder)
        for kind in NewViewKind.allCases {
            session.openNewView(kind)
            let model = try #require(session.openView)
            #expect(model.saveState == .notSaved && model.isNotSaved)
            #expect(model.saveState.label == String(localized: "Not saved"))
            #expect(model.title == ViewTypeName.name(of: kind))
            guard case .draft(let id)? = session.activeTab?.view else {
                Issue.record("the new view is not a draft")
                continue
            }
            #expect(session.draftTitle(id) == ViewTypeName.name(of: kind))
        }
        // A draft without its model never says "New View".
        #expect(session.draftTitle(UUID()) == String(localized: "View"))
    }

    @MainActor
    @Test func aSavedViewIsSavedUntilItsTextChanges() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await makeIndexedSession(folder)
        session.openNewView(.table)
        try session.saveOpenView(as: "V")
        let model = try #require(session.openView)
        #expect(model.saveState == .saved && model.saveState.label == nil)
        model.sourceText += "\nlimit: 3"
        #expect(model.saveState == .unsavedChanges)
    }
}
