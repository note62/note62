#if os(macOS)
import AppKit
import Observation
import SwiftUI
import ThemeKit

/// The login item of the app as the system has it.
public enum LoginItemState: Equatable, Sendable {
    case off
    case on
    /// Registered, but the user has to allow it in System Settings (or turned it off there).
    case requiresApproval
}

/// The part of `SMAppService` the switch needs. The tests have a fake: they never register the real app.
@MainActor
public protocol LoginItemService {
    var state: LoginItemState { get }
    func register() throws
    func unregister() throws
    /// Shows Login Items in System Settings.
    func openSettings()
}

/// The switch "Open at Login" (docs/09). The system is the only source of the state, nothing is stored: it is read
/// again with ``refresh()``.
@MainActor
@Observable
public final class LoginItemModel {
    public private(set) var state = LoginItemState.off
    /// Why the last change failed (a text of the system).
    public private(set) var failure: String?
    /// Called with the state whenever it was read.
    @ObservationIgnored public var didRead: @MainActor (LoginItemState) -> Void = { _ in }
    @ObservationIgnored private let service: any LoginItemService

    public init(service: any LoginItemService) { self.service = service }

    /// The position of the switch. Registered without the approval counts as on, so that it can be turned off.
    public var isOn: Bool { state != .off }

    /// Reads the state from the system.
    public func refresh() {
        let current = service.state
        // The reason belongs to the state it was shown with.
        if current != state { failure = nil }
        state = current
        didRead(current)
    }

    /// Turns the login item on or off. The switch then shows what the system says, also after an error.
    public func setOn(_ on: Bool) {
        failure = nil
        var reason: String?
        do {
            if on { try service.register() } else { try service.unregister() }
        } catch {
            reason = error.localizedDescription
        }
        refresh()
        // Registering that waits for the approval is reported as an error too, but has a text of its own.
        if isOn != on { failure = reason }
    }

    public func openSettings() { service.openSettings() }
}

/// The section with the switch in Settings › Menu Bar. The colors come from the `themePalette` of the environment.
public struct LoginItemSection: View {
    private let model: LoginItemModel
    @Environment(\.themePalette) private var palette

    public init(model: LoginItemModel) { self.model = model }

    public var body: some View {
        Section {
            Toggle("Open at Login", isOn: Binding(get: { model.isOn }, set: { model.setOn($0) }))
            if model.state == .requiresApproval {
                Button("Open System Settings") { model.openSettings() }
                    .buttonStyle(AppButtonStyle(.secondary, palette: palette))
            }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if model.state == .requiresApproval {
                    Text(
                        """
                        macOS does not let Note62 open at login. Allow it in System Settings under “Login Items & \
                        Extensions”.
                        """)
                } else {
                    Text("Note62 starts in the background, without a window.")
                }
                if let failure = model.failure {
                    Text("Open at Login could not be changed: \(failure)").foregroundStyle(palette.dangerText)
                }
            }
        }
        .onAppear { model.refresh() }
        // The user may have changed it in System Settings meanwhile.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
        }
    }
}
#endif
