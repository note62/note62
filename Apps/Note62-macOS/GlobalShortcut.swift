import Carbon.HIToolbox
import Foundation
import Observation
import SharedUI

/// The system-wide shortcut that opens the capture desk from any app (docs/09, "Ikona v menubaru"). The system handles
/// it (`RegisterEventHotKey`), so it needs no permission and no dependency. A shortcut that another app or the system
/// already holds is not registered: ``failed`` says so and nothing is replaced silently.
@MainActor @Observable
final class GlobalShortcut {
    static let shared = GlobalShortcut()

    /// The shortcut the system refused (held by another app or the system); `nil` when it is registered or off.
    private(set) var failed: CaptureDesk.Shortcut?

    @ObservationIgnored private var hotKey: EventHotKeyRef?
    @ObservationIgnored private var handler: EventHandlerRef?
    @ObservationIgnored private var registered: CaptureDesk.Shortcut?
    @ObservationIgnored var onPress: (@MainActor () -> Void)?

    /// Makes `shortcut` the registered one (`nil`: none). Registering the same shortcut again does nothing.
    func apply(_ shortcut: CaptureDesk.Shortcut?) {
        guard let shortcut else {
            unregister()
            if failed != nil { failed = nil }
            return
        }
        // A refused shortcut is not tried again until it is changed (this runs on every change of the defaults).
        guard shortcut != registered, shortcut != failed else { return }
        unregister()
        failed = nil
        installHandlerIfNeeded()
        let id = EventHotKeyID(signature: OSType(0x4E36_3243), id: 1)  // "N62C"
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(shortcut.keyCode), UInt32(shortcut.modifiers), id, GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref {
            hotKey = ref
            registered = shortcut
        } else {
            failed = shortcut
        }
    }

    private func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        registered = nil
    }

    private func installHandlerIfNeeded() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { GlobalShortcut.shared.onPress?() } }
                return noErr
            }, 1, &spec, nil, &handler)
    }
}
