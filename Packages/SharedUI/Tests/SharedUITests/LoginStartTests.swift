#if os(macOS)
import AppKit
import SwiftUI
import Testing

@testable import SharedUI

/// The quiet start at login and its switch (docs/09, "Open at Login"). The system service is a fake: a test never
/// registers anything.
@MainActor
@Suite struct LoginStartTests {
    private static func event(_ id: Int, reason: NSAppleEventDescriptor? = nil) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(id), targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        if let reason { event.setParam(reason, forKeyword: AEKeyword(keyAEPropData)) }
        return event
    }

    private static let login = NSAppleEventDescriptor(enumCode: OSType(keyAELaunchedAsLogInItem))
    private static let atLogin = event(Int(kAEOpenApplication), reason: login)

    // MARK: How the app was started

    @Test func onlyAStartAsALoginItemIsQuiet() {
        #expect(LoginStart.isAtLogin(Self.atLogin))
        let asType = NSAppleEventDescriptor(typeCode: OSType(keyAELaunchedAsLogInItem))
        #expect(LoginStart.isAtLogin(Self.event(Int(kAEOpenApplication), reason: asType)))
        // By the user: from Finder, the Dock or a terminal.
        #expect(!LoginStart.isAtLogin(Self.event(Int(kAEOpenApplication))))
        #expect(!LoginStart.isAtLogin(nil))
        // As a service of another app.
        let service = NSAppleEventDescriptor(enumCode: OSType(keyAELaunchedAsServiceItem))
        #expect(!LoginStart.isAtLogin(Self.event(Int(kAEOpenApplication), reason: service)))
    }

    @Test func aFileOrALinkOpensTheWindow() {
        #expect(!LoginStart.isAtLogin(Self.event(Int(kAEOpenDocuments), reason: Self.login)))
        let link = NSAppleEventDescriptor(
            eventClass: AEEventClass(kInternetEventClass), eventID: AEEventID(kAEGetURL), targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        #expect(!LoginStart.isAtLogin(link))
    }

    // MARK: Windows

    @Test func restoredWindowsAreClosedWheneverTheyCome() {
        var before = LoginStart()
        let closesBefore = [before.windowsRestored(), before.launched(by: Self.atLogin)]
        #expect(closesBefore == [false, true])

        var after = LoginStart()
        let closesAtLaunch = after.launched(by: Self.atLogin)
        #expect(!closesAtLaunch)
        // A restored window that is in front already does not end the quiet start.
        after.mainWindowShown()
        let closesAfter = after.windowsRestored()
        #expect(closesAfter)
        #expect(after.isQuiet)
    }

    @Test func anyOtherStartKeepsItsWindows() {
        var start = LoginStart()
        let closes = [start.windowsRestored(), start.launched(by: Self.event(Int(kAEOpenApplication)))]
        #expect(closes == [false, false])
        #expect(!start.isQuiet)
        #expect(start.quitsAfterLastWindowClosed(iconEnabled: false))
        #expect(!start.quitsAfterLastWindowClosed(iconEnabled: true))
    }

    @Test func aQuietAppStaysWithoutTheIconUntilAWindowWasShown() {
        var start = LoginStart()
        _ = start.windowsRestored()
        _ = start.launched(by: Self.atLogin)
        #expect(!start.quitsAfterLastWindowClosed(iconEnabled: false))
        #expect(!start.quitsAfterLastWindowClosed(iconEnabled: true))

        start.mainWindowShown()
        #expect(!start.isQuiet)
        #expect(start.quitsAfterLastWindowClosed(iconEnabled: false))
        #expect(!start.quitsAfterLastWindowClosed(iconEnabled: true))
    }

    // MARK: The switch

    private struct Refused: LocalizedError {
        var errorDescription: String? { "The operation is not permitted." }
    }

    private final class FakeService: LoginItemService {
        var state = LoginItemState.off
        /// The state after a successful `register()`.
        var registered = LoginItemState.on
        var error: (any Error)?
        var openedSettings = 0

        func register() throws {
            state = registered == .requiresApproval ? registered : state
            if let error { throw error }
            state = registered
        }

        func unregister() throws {
            if let error { throw error }
            state = .off
        }

        func openSettings() { openedSettings += 1 }
    }

    @Test func theSwitchRegistersAndUnregisters() {
        let service = FakeService()
        let model = LoginItemModel(service: service)
        #expect(!model.isOn)
        model.setOn(true)
        #expect(service.state == .on)
        #expect(model.isOn)
        model.setOn(false)
        #expect(service.state == .off)
        #expect(!model.isOn)
        #expect(model.failure == nil)
    }

    @Test func aChangeInSystemSettingsIsRead() {
        let service = FakeService()
        let model = LoginItemModel(service: service)
        var read: [LoginItemState] = []
        model.didRead = { read.append($0) }
        service.state = .on
        model.refresh()
        #expect(model.isOn)
        service.state = .requiresApproval
        model.refresh()
        #expect(model.state == .requiresApproval)
        service.state = .off
        model.refresh()
        #expect(!model.isOn)
        #expect(read == [.on, .requiresApproval, .off])
    }

    @Test(arguments: [true, false])
    func waitingForTheApprovalIsNotAnError(systemThrows: Bool) {
        let service = FakeService()
        service.registered = .requiresApproval
        service.error = systemThrows ? Refused() : nil
        let model = LoginItemModel(service: service)
        model.setOn(true)
        #expect(model.state == .requiresApproval)
        #expect(model.failure == nil)
        model.openSettings()
        #expect(service.openedSettings == 1)
        service.error = nil
        model.setOn(false)
        #expect(!model.isOn)
    }

    @Test func anErrorIsShownAndTheSwitchGoesBack() {
        let service = FakeService()
        service.error = Refused()
        let model = LoginItemModel(service: service)
        model.setOn(true)
        #expect(!model.isOn)
        #expect(model.failure == "The operation is not permitted.")
        // Reading the same state keeps the reason; the next try removes it.
        model.refresh()
        #expect(model.failure != nil)
        service.error = nil
        model.setOn(true)
        #expect(model.isOn)
        #expect(model.failure == nil)

        service.error = Refused()
        model.setOn(false)
        #expect(model.isOn)
        #expect(model.failure != nil)
    }

    // MARK: Pictures

    /// The top of Settings › Menu Bar. `NOTE62_PICTURES=<folder>` writes the pictures there to be looked at.
    private func render(_ name: String, model: LoginItemModel?, dark: Bool) throws -> NSBitmapImageRep {
        let palette = ThemePalette(
            ActiveTheme(theme: .note62, appearance: dark ? .dark : .light, accent: nil, options: [:]))
        let form = Form {
            Group {
                if let model { LoginItemSection(model: model) }
                Section {
                    Toggle("Show Icon in the Menu Bar", isOn: .constant(true))
                } header: {
                    Text("Menu Bar Icon")
                }
            }
            .listRowBackground(palette.chrome)
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(palette.background)
        .tint(palette.accent)
        .environment(\.themePalette, palette)
        .environment(\.colorScheme, dark ? .dark : .light)
        let host = NSHostingView(rootView: form.frame(width: 620, height: 260))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = CGRect(x: 0, y: 0, width: 620, height: 260)
        host.layoutSubtreeIfNeeded()
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        if let target = ProcessInfo.processInfo.environment["NOTE62_PICTURES"] {
            try image.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: target).appendingPathComponent("\(name).png"))
        }
        return image
    }

    @Test(arguments: [false, true])
    func theSectionIsDrawnInEveryState(dark: Bool) throws {
        let mode = dark ? "dark" : "light"
        let before = try render("before-\(mode)", model: nil, dark: dark).tiffRepresentation

        let off = FakeService()
        let on = FakeService()
        on.state = .on
        let approval = FakeService()
        approval.state = .requiresApproval
        let refused = FakeService()
        refused.error = Refused()
        var pictures = [before]
        for (name, service) in [("off", off), ("on", on), ("approval", approval), ("error", refused)] {
            let model = LoginItemModel(service: service)
            model.refresh()
            if name == "error" { model.setOn(true) }
            pictures.append(try render("after-\(name)-\(mode)", model: model, dark: dark).tiffRepresentation)
        }
        #expect(Set(pictures).count == pictures.count)
    }
}
#endif
