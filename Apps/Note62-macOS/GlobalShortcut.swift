import Carbon.HIToolbox
import Foundation
import Observation
import SharedUI

/// The system-wide shortcuts of the menu bar icon (docs/09, "Ikona v menubaru"). The system handles them
/// (`RegisterEventHotKey`), so they need no permission and no dependency. A shortcut that another app or the system
/// already holds is not registered: ``failed`` says so and nothing is replaced silently.
@MainActor @Observable
final class GlobalShortcut {
    typealias Action = CaptureDesk.GlobalAction

    static let shared = GlobalShortcut()

    /// The shortcuts the system refused (held by another app or the system).
    private(set) var failed: [Action: CaptureDesk.Shortcut] = [:]

    /// The action whose shortcut is being recorded in Settings: nothing is registered meanwhile, so that the keys
    /// reach the recorder instead of running an action.
    var recording: Action? {
        didSet { if recording != oldValue { reconcile() } }
    }

    /// The menu of the icon is open: the keys it shows are its own, so they do not run a second time.
    @ObservationIgnored var menuIsOpen = false {
        didSet { if menuIsOpen != oldValue { reconcile() } }
    }

    @ObservationIgnored private var wanted: [Action: CaptureDesk.Shortcut] = [:]
    @ObservationIgnored private var registered: [Action: (ref: EventHotKeyRef, shortcut: CaptureDesk.Shortcut)] = [:]
    @ObservationIgnored private var handler: EventHandlerRef?
    @ObservationIgnored var onPress: (@MainActor (Action) -> Void)?

    /// Makes `shortcuts` the registered ones. Registering the same shortcut again does nothing.
    func apply(_ shortcuts: [Action: CaptureDesk.Shortcut]) {
        wanted = shortcuts
        reconcile()
    }

    private func reconcile() {
        var active = recording == nil ? wanted : [:]
        // The quick note window is not in the menu.
        if menuIsOpen { active = active.filter { $0.key == .quickNote } }
        // All the changed ones go first, so that a shortcut can move from one action to another.
        for (action, entry) in registered where active[action] != entry.shortcut {
            UnregisterEventHotKey(entry.ref)
            registered[action] = nil
        }
        // A refused shortcut is not tried again until it is changed (this runs on every change of the defaults).
        let stillFailed = failed.filter { wanted[$0.key] == $0.value }
        if stillFailed != failed { failed = stillFailed }
        for (action, shortcut) in active where registered[action] == nil && failed[action] != shortcut {
            register(shortcut, for: action)
        }
    }

    private func register(_ shortcut: CaptureDesk.Shortcut, for action: Action) {
        installHandlerIfNeeded()
        guard let index = Action.allCases.firstIndex(of: action) else { return }
        let id = EventHotKeyID(signature: OSType(0x4E36_3243), id: UInt32(index + 1))  // "N62C"
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(shortcut.keyCode), UInt32(shortcut.modifiers), id, GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref {
            registered[action] = (ref, shortcut)
        } else {
            failed[action] = shortcut
        }
    }

    private func pressed(_ id: UInt32) {
        let index = Int(id) - 1
        guard Action.allCases.indices.contains(index) else { return }
        onPress?(Action.allCases[index])
    }

    private func installHandlerIfNeeded() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ in
                var id = EventHotKeyID()
                let status = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &id)
                guard status == noErr else { return status }
                let number = id.id
                DispatchQueue.main.async { MainActor.assumeIsolated { GlobalShortcut.shared.pressed(number) } }
                return noErr
            }, 1, &spec, nil, &handler)
    }
}
