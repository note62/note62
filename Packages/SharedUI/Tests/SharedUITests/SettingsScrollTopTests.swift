#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing

@testable import SharedUI

/// Where the views of a hosted pane are, from its top.
@MainActor private final class PlaceLog {
    var tops: [String: CGFloat] = [:]
}

/// The content of the Settings window goes up to the title bar when it is scrolled (#1677).
@MainActor
@Suite struct SettingsScrollTopTests {
    enum Page: CaseIterable { case form, scroll }

    private static let size = CGSize(width: 560, height: 400)

    private func mark(_ name: String, _ log: PlaceLog) -> some View {
        Text(verbatim: name)
            .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).minY }, action: { log.tops[name] = $0 })
    }

    @ViewBuilder private func content(_ page: Page, _ log: PlaceLog) -> some View {
        switch page {
        case .form:
            Form {
                Section { mark("first", log) }
                ForEach(0..<12, id: \.self) { _ in Section { Text(verbatim: "Row") } }
            }
            .formStyle(.grouped)
        case .scroll:
            ScrollView {
                VStack(spacing: 0) {
                    mark("first", log)
                    Color.clear.frame(height: 900)
                }
            }
        }
    }

    private func settle(_ host: NSView) {
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    /// The view laid out in a window that is never shown; without one a scroll view does not know its content.
    private func host(_ view: some View) -> NSHostingView<AnyView> {
        let host = NSHostingView(rootView: AnyView(view))
        host.frame = CGRect(origin: .zero, size: Self.size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        settle(host)
        return host
    }

    private func scrollView(in view: NSView) -> NSScrollView? {
        if let found = view as? NSScrollView { return found }
        for child in view.subviews {
            if let found = scrollView(in: child) { return found }
        }
        return nil
    }

    private func scroll(_ host: NSView, by distance: CGFloat) throws {
        let scroll = try #require(scrollView(in: host))
        scroll.contentView.scroll(to: CGPoint(x: 0, y: scroll.contentView.bounds.minY + distance))
        scroll.reflectScrolledClipView(scroll.contentView)
        settle(host)
    }

    @Test(arguments: Page.allCases, [true, false])
    func theContentIsCutAtTheTopEdge(page: Page, hasNotice: Bool) throws {
        let log = PlaceLog()
        let pane = content(page, log)
        let host =
            hasNotice
            ? host(pane.settingsScrollTop { mark("notice", log).padding(.bottom, 8) }) : host(pane.settingsScrollTop())
        let scroll = try #require(scrollView(in: host))
        let frame = scroll.convert(scroll.bounds, to: host)
        #expect(frame.minY == 0 && frame.height == Self.size.height)
    }

    /// At the top of the page nothing changed: the content starts where it did under a fixed gap.
    @Test(arguments: Page.allCases, [true, false])
    func atTheTopThePageLooksAsBefore(page: Page, hasNotice: Bool) throws {
        let before = PlaceLog()
        let after = PlaceLog()
        _ = host(
            VStack(spacing: 0) {
                Color.clear.frame(height: SettingsWindowLayout.paneTopInset)
                if hasNotice { mark("notice", before).padding(.bottom, 8) }
                content(page, before)
            })
        let pane = content(page, after)
        _ =
            hasNotice
            ? host(pane.settingsScrollTop { mark("notice", after).padding(.bottom, 8) })
            : host(pane.settingsScrollTop())
        #expect(before.tops["first"] != nil)
        #expect(before.tops == after.tops)
    }

    @Test(arguments: Page.allCases)
    func theNoticeAndTheGapGoWithTheContent(page: Page) throws {
        let log = PlaceLog()
        let host = host(content(page, log).settingsScrollTop { mark("notice", log).padding(.bottom, 8) })
        let notice = try #require(log.tops["notice"])
        #expect(notice == SettingsWindowLayout.paneTopInset)
        try scroll(host, by: 60)
        #expect(log.tops["notice"] == notice - 60)
    }

    /// Every pane takes its margins into the scrolled content; one around the form would cut it again.
    @Test func theAppUsesIt() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let folder = root.appendingPathComponent("Apps/Note62-macOS")
        let window = try String(contentsOf: folder.appendingPathComponent("SettingsView.swift"), encoding: .utf8)
        #expect(window.contains("sectionList\n            .settingsScrollTop()"))
        #expect(window.contains(".settingsScrollTop { vaultNotice }"))
        #expect(!window.contains("paneTopInset"))
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where name.hasSuffix(".swift") {
            let source = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
            guard source.contains("SettingsForm {") else { continue }
            #expect(!source.contains("\n        .padding(.vertical, 4)"), "\(name)")
            #expect(!source.contains("\n            .padding(.vertical, 4)\n            .frame(maxHeight"), "\(name)")
        }
    }
}
#endif
