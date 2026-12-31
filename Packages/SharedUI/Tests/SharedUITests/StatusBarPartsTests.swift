#if canImport(AppKit)
import AgentKit
import AppKit
import SwiftUI
import Testing
import ThemeKit
import VaultKit

@testable import SharedUI

/// The three parts of the status bar and what leaves a narrow one (#1645).
@MainActor
@Suite struct StatusBarPartsTests {
    @Test func thePartOfAHiddenPanelMovesIntoTheMiddle() {
        func center(sidebar: CGFloat?, inspector: CGFloat?) -> [StatusBarPart] {
            StatusBarPanels(ribbon: 64, sidebar: sidebar, inspector: inspector).center
        }
        #expect(center(sidebar: 240, inspector: 340) == [.content])
        #expect(center(sidebar: nil, inspector: 340) == [.vault, .content])
        #expect(center(sidebar: 240, inspector: nil) == [.content, .agent])
        #expect(center(sidebar: nil, inspector: nil) == [.vault, .content, .agent])
    }

    /// The items in the order they leave.
    private func leaving(_ items: [StatusBarItem]) -> [StatusBarItem] {
        let steps = StatusBarFit.steps(for: items)
        return zip(steps, steps.dropFirst()).flatMap { before, after in
            items.filter { before.shows($0) && !after.shows($0) }
        }
    }

    @Test func theItemsOfEachPartLeaveInTheOrderOfTheDesign() {
        let vault: [StatusBarItem] = [.indexingProblems, .gitChanges, .gitBranch, .syncText, .indexingBar]
        let note: [StatusBarItem] = [.cursor, .backlinksText, .backlinks, .format]
        let tasks: [StatusBarItem] = [.doneTasks, .notableTasks, .todayTasks, .openTasks]
        let agent: [StatusBarItem] = [.limitReset, .limitRefresh, .limitWindow, .limitContext]
        for order in [vault, note, tasks, agent] { #expect(leaving(order.reversed()) == order) }
    }

    @Test func theFirstStepShowsEverythingAndTheLastOneNothingThatMayLeave() throws {
        let steps = StatusBarFit.steps(for: StatusBarItem.allCases)
        #expect(steps.count == StatusBarItem.allCases.count + 1)
        #expect(steps.first == .whole)
        let last = try #require(steps.last)
        #expect(StatusBarItem.allCases.allSatisfy { StatusBarFit.whole.shows($0) && !last.shows($0) })
        #expect(StatusBarFit.steps(for: []) == [.whole])
    }

    @Test func onlyAProblemOfSynchronizationIsABadge() {
        #expect([SyncIndicator.off, .synced, .syncing].allSatisfy { !$0.isProblem })
        #expect([SyncIndicator.error, .conflicts, .incomplete].allSatisfy { $0.isProblem })
    }

    /// Next to an icon the text has 157 points in the narrowest left panel (200 without the paddings and the icon).
    @Test func theProblemsOfSynchronizationFitTheNarrowestPanelInEveryLanguage() throws {
        let url = ControlRulesSourceTests.repositoryRoot
            .appendingPathComponent("Apps/Note62-macOS/Localizable.xcstrings")
        let catalog = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: [String: Any]])
        for key in ["Sync Error", "Sync Conflicts", "Not Fully Synchronized"] {
            for language in TextLanguage.allCases {
                let texts = strings[key]?["localizations"] as? [String: [String: [String: String]]]
                let unit = texts?[language.rawValue]?["stringUnit"]
                let text = try #require(unit?["value"], "\(key) \(language)")
                let width = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11.5)]).width
                #expect(width <= 157, "\(text)")
            }
        }
    }

    /// The text of a badge reads on its tint in the bar of every built-in theme.
    @Test(arguments: Theme.builtIn.map(\.id), Appearance.allCases)
    func theBadgeOfAProblemReads(id: String, appearance: Appearance) throws {
        let theme = try #require(Theme.builtIn.first { $0.id == id })
        guard theme.appearances.contains(appearance) else { return }
        let active = ActiveTheme(theme: theme, appearance: appearance, accent: nil, options: [:])
        let badge = ThemePalette(active).scoped(to: .statusBar).onTint(.danger, alpha: 0.18)
        let ratio = Contrast.ratio(foreground: badge.members.dangerText, background: badge.base, over: badge.base)
        #expect(ratio >= Contrast.aaNormalText)
    }

    @Test func theFactsOfAnAttachmentShrinkToItsKind() throws {
        let facts = AttachmentFacts(
            category: .image, format: "PNG", pixelWidth: 800, pixelHeight: 600, byteCount: 2_000,
            modified: Date(timeIntervalSince1970: 0), taken: Date(timeIntervalSince1970: 0))
        let steps = StatusBarFit.steps(for: [.attachmentDates, .attachmentDetails])
        #expect(steps.map { AttachmentFactsText.parts(facts.fitting($0)).count } == [5, 3, 1])
    }

    @Test func theLimitsOfTheAgentShrinkFromTheResetToNothing() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var quota = AgentQuota(updatedAt: now)
        quota.context = AgentContextUsage(used: 27, size: 100)
        quota.windows = [
            AgentLimitWindow(kind: .fiveHour, usedFraction: 0.72, resetsAt: now.addingTimeInterval(3_600))
        ]
        let summary = try #require(AgentQuotaSummary(quota, now: now))
        let texts = StatusBarFit.steps(for: [.limitReset, .limitWindow, .limitContext])
            .map { AgentQuotaText.compact(summary.fitting($0), now: now) }
        #expect(texts[0]?.contains(", ") == true)
        #expect(texts[1]?.contains("72") == true && texts[1]?.contains(", ") == false)
        #expect(texts[2]?.contains("27") == true && texts[2]?.contains("72") == false)
        #expect(texts[3] == nil)
    }

    // MARK: Layout

    private final class Shown { var frames: [String: CGRect] = [:] }

    /// The items a row of 100 points for each item shows at a width.
    private func shown(width: CGFloat) -> [String: CGRect] {
        let shown = Shown()
        let row = StatusBarRow(items: [.cursor, .backlinks]) { fit in
            HStack(spacing: 0) {
                block("words", shown)
                if fit.shows(.backlinks) { block("backlinks", shown) }
                if fit.shows(.cursor) { block("cursor", shown) }
                Spacer(minLength: 0)
            }
        }
        let host = NSHostingView(rootView: row.frame(width: width, height: 26).coordinateSpace(.named("root")))
        host.frame = CGRect(x: 0, y: 0, width: width, height: 26)
        for _ in 0..<2 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        return shown.frames
    }

    private func block(_ name: String, _ shown: Shown) -> some View {
        Color.clear.frame(width: 100, height: 20)
            .onGeometryChange(
                for: CGRect.self, of: { $0.frame(in: .named("root")) }, action: { shown.frames[name] = $0 })
    }

    @Test func wholeItemsLeaveANarrowRowAndNothingIsCut() {
        #expect(Set(shown(width: 300).keys) == ["words", "backlinks", "cursor"])
        #expect(Set(shown(width: 299).keys) == ["words", "backlinks"])
        #expect(Set(shown(width: 199).keys) == ["words"])
        for width in [300, 299, 199] as [CGFloat] {
            #expect(shown(width: width).values.allSatisfy { $0.width == 100 && $0.maxX <= width })
        }
        #expect(shown(width: 299)["words"]?.minX == 0)
    }
}
#endif
