import UIKit

/// Drives the real delegate paths (typing, Enter) and the tap handler with computed points; prints PASS/FAIL.
/// Note: no real touches are synthesized, so UIKit's gesture recognition itself is not covered.
enum SelfTest {
    static var failures = 0
    static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        print("\(ok ? "PASS" : "FAIL") \(name) \(detail)")
        if !ok { failures += 1 }
    }

    /// UIKit calls the delegate for keyboard input; programmatic insertText skips it, so call it the same way.
    static func type(_ c: EditorViewController, _ s: String) {
        let tv = c.textView
        if c.textView(tv, shouldChangeTextIn: tv.selectedRange, replacementText: s) { tv.insertText(s) }
        if c.pendingAt != nil { c.textViewDidChange(tv) }  // only if insertText did not already notify
    }

    static func waitFor(timeout: TimeInterval, _ cond: () -> Bool) -> Bool {
        let end = Date(timeIntervalSinceNow: timeout)
        while Date() < end {
            if cond() { return true }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        return cond()
    }

    static func run(_ c: EditorViewController) {
        EngineChecks.run { check($0, $1, $2) }
        let tv = c.textView
        let ns = { tv.text as NSString }
        c.engine.highlightAllNow()
        check("TextKit 2 active", tv.textLayoutManager != nil)

        let t1 = ns().range(of: "- [ ] Zavolat do servisu")
        let eol = ns().lineRange(for: t1)
        tv.selectedRange = NSRange(location: eol.location + eol.length - 1, length: 0)
        type(c, "\n")
        var line = ns().substring(with: ns().lineRange(for: NSRange(location: tv.selectedRange.location, length: 0)))
        check("Enter after task continues with '- [ ] '", line.hasPrefix("- [ ] "), line.debugDescription)
        type(c, "\n")
        line = ns().substring(with: ns().lineRange(for: NSRange(location: tv.selectedRange.location, length: 0)))
        check("Enter on empty task item ends the list", line.trimmingCharacters(in: .newlines).isEmpty, line.debugDescription)

        let box = ns().range(of: "- [ ] Zavolat do servisu")
        let boxStart = box.location + 2
        let f = c.rect(of: NSRange(location: boxStart, length: 3))
        check("tap on circle -> [x]", c.handleTap(at: CGPoint(x: f.midX, y: f.midY)) && ns().substring(with: NSRange(location: boxStart, length: 3)) == "[x]", ns().substring(with: NSRange(location: boxStart, length: 3)))
        _ = c.handleTap(at: CGPoint(x: f.midX, y: f.midY))
        check("second tap -> [ ]", ns().substring(with: NSRange(location: boxStart, length: 3)) == "[ ]")

        tv.selectedRange = NSRange(location: 0, length: 0)
        let chip = ns().range(of: "@2026-12-11 09:30")
        let cf = c.rect(of: chip)
        check("tap on chip is handled", c.handleTap(at: CGPoint(x: cf.minX + 20, y: cf.midY)))
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        if let s = c.session {
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: s.date)
            check("popover prefilled with 2026-12-11 09:30", comps.year == 2026 && comps.month == 12 && comps.day == 11 && comps.hour == 9 && comps.minute == 30 && s.hasTime)
            s.date = Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 5, hour: 14, minute: 15))!
            c.commitSession()
            check("popover change rewrites text", ns().range(of: "@2027-01-05 14:15").location != NSNotFound)
            c.dismissPopover()
        } else { check("session exists", false) }

        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5))
        tv.selectedRange = NSRange(location: ns().length, length: 0)
        tv.insertText("\n- [ ] test ")
        type(c, "@")
        _ = waitFor(timeout: EditorViewController.popoverDelay + 2) { c.session != nil && c.presentedViewController is DatePopoverViewController }
        check("typing @ opens popover", c.session != nil && c.presentedViewController is DatePopoverViewController)
        if let s = c.session {
            s.date = DateText.quick(1)
            c.commitSession()
            let tomorrow = DateText.format(DateText.quick(1), hasTime: false)
            check("'Zítra' writes \(tomorrow)", tv.text.hasSuffix(tomorrow), String(tv.text.suffix(20)))
        }
        print(failures == 0 ? "SELFTEST OK" : "SELFTEST FAILURES: \(failures)")
    }
}
