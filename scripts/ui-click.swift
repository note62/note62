// Helper of scripts/check-topbar-clicks.sh: window bounds and synthetic clicks for the running Note62.
// Usage: ui-click <pid> bounds | click <x> <y> [count] | drag <x> <y> <dx> <dy> | resize <width> <height> | scroll <x> <y> <dy>   (x, y relative to the window, top left origin; the
// window is the biggest on-screen window of the process, so other running copies of the app are not touched).
import AppKit
import ApplicationServices
import CoreGraphics

func window(pid: Int) -> (id: Int, frame: CGRect)? {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    for info in list where (info[kCGWindowOwnerPID as String] as? Int) == pid {
        guard let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
            let id = info[kCGWindowNumber as String] as? Int, (info[kCGWindowLayer as String] as? Int) == 0,
            (bounds["Height"] ?? 0) > 200
        else { continue }
        let frame = CGRect(
            x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0)
        return (id, frame)
    }
    return nil
}

let args = Array(CommandLine.arguments.dropFirst())
guard args.count >= 2, let pid = Int(args[0]), let win = window(pid: pid) else {
    print("no window")
    exit(1)
}
switch args[1] {
case "bounds":
    print(win.id, Int(win.frame.minX), Int(win.frame.minY), Int(win.frame.width), Int(win.frame.height))
case "click":
    let point = CGPoint(x: win.frame.minX + Double(args[2])!, y: win.frame.minY + Double(args[3])!)
    let count = args.count > 4 ? Int64(args[4])! : 1
    for n in 1...count {
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)!
            event.setIntegerValueField(.mouseEventClickState, value: n)
            event.post(tap: .cghidEventTap)
            usleep(30_000)
        }
    }
case "drag":
    // Presses at (x, y), moves by (dx, dy) in steps and releases: the window must follow.
    let start = CGPoint(x: win.frame.minX + Double(args[2])!, y: win.frame.minY + Double(args[3])!)
    let delta = CGPoint(x: Double(args[4])!, y: Double(args[5])!)
    func post(_ type: CGEventType, _ point: CGPoint) {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)!
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        event.post(tap: .cghidEventTap)
        usleep(20_000)
    }
    post(.leftMouseDown, start)
    for step in 1...10 {
        let f = Double(step) / 10
        post(.leftMouseDragged, CGPoint(x: start.x + delta.x * f, y: start.y + delta.y * f))
    }
    post(.leftMouseUp, CGPoint(x: start.x + delta.x, y: start.y + delta.y))
case "scroll":
    // Scrolls the content under (x, y) by dy pixels (negative: the content moves up, like a finger swiping up).
    let point = CGPoint(x: win.frame.minX + Double(args[2])!, y: win.frame.minY + Double(args[3])!)
    CGWarpMouseCursorPosition(point)
    usleep(100_000)
    var remaining = Int32(args[4])!
    while remaining != 0 {
        let step = max(-40, min(40, remaining))
        let event = CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: step, wheel2: 0, wheel3: 0)!
        event.location = point
        event.post(tap: .cghidEventTap)
        remaining -= step
        usleep(15_000)
    }
case "resize":
    // Sets the size of the window through the accessibility API (a window as big as the screen cannot be dragged).
    let app = AXUIElementCreateApplication(pid_t(pid))
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success,
        let window = value
    else {
        print("no focused window")
        exit(1)
    }
    var size = CGSize(width: Double(args[2])!, height: Double(args[3])!)
    if let axSize = AXValueCreate(.cgSize, &size) {
        AXUIElementSetAttributeValue(window as! AXUIElement, kAXSizeAttribute as CFString, axSize)
    }
default:
    print("usage: bounds | click x y [count] | drag x y dx dy | resize w h | scroll x y dy")
    exit(2)
}
