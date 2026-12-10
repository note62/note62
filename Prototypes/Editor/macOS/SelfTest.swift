import AppKit

/// Drives the real code paths (key command, synthetic mouse events, typing) and prints PASS/FAIL.
enum SelfTest {
    static var failures = 0
    static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        print("\(ok ? "PASS" : "FAIL") \(name) \(detail)")
        if !ok { failures += 1 }
    }

    static func click(_ c: EditorController, at p: NSPoint) {
        guard let w = c.window else { return }
        let wp = c.textView.convert(p, to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let e = NSEvent.mouseEvent(with: type, location: wp, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                if type == .leftMouseDown { c.textView.mouseDown(with: e) } else { c.textView.mouseUp(with: e) }
            }
        }
    }

    @MainActor
    static func run(_ c: EditorController) {
        EngineChecks.run { check($0, $1, $2) }
        let tv = c.textView
        let ns = { tv.string as NSString }
        c.engine.highlightAllNow()

        // 1. Enter continues list / task, ends on empty item
        let t1 = ns().range(of: "- [ ] Zavolat do servisu")
        check("fixture has a task", t1.location != NSNotFound)
        let eol = ns().lineRange(for: t1)
        tv.setSelectedRange(NSRange(location: eol.location + eol.length - 1, length: 0))
        tv.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let afterEnter = ns().substring(with: ns().lineRange(for: NSRange(location: tv.selectedRange().location, length: 0)))
        check("Enter after task continues with '- [ ] '", afterEnter == "- [ ] \n" || afterEnter == "- [ ] ", "got \(afterEnter.debugDescription)")
        tv.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let l = ns().lineRange(for: NSRange(location: tv.selectedRange().location, length: 0))
        check("Enter on empty task item ends the list", ns().substring(with: l).trimmingCharacters(in: .newlines).isEmpty, "got \(ns().substring(with: l).debugDescription)")

        // 2. task circle click toggles [ ] <-> [x]
        let box = ns().range(of: "- [ ] Zavolat do servisu")
        let boxStart = box.location + 2
        if let f = c.frame(of: NSRange(location: boxStart, length: 3)) {
            click(c, at: NSPoint(x: f.minX + 6, y: f.midY))
            check("click on circle -> [x]", ns().substring(with: NSRange(location: boxStart, length: 3)) == "[x]", ns().substring(with: NSRange(location: boxStart, length: 3)))
            click(c, at: NSPoint(x: f.minX + 6, y: f.midY))
            check("second click -> [ ]", ns().substring(with: NSRange(location: boxStart, length: 3)) == "[ ]")
        } else { check("frame of task box", false) }

        // 3. click on chip opens popover with prefilled value and rewrites the text
        let chip = ns().range(of: "@2026-12-11 09:30")
        if chip.location != NSNotFound, let f = c.frame(of: chip) {
            tv.setSelectedRange(NSRange(location: 0, length: 0))
            click(c, at: NSPoint(x: f.minX + 20, y: f.midY))
            check("chip click opens popover", c.popover?.isShown == true)
            if let s = c.session {
                let cal = Calendar.current
                let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: s.date)
                check("popover prefilled with 2026-12-11 09:30", comps.year == 2026 && comps.month == 12 && comps.day == 11 && comps.hour == 9 && comps.minute == 30 && s.hasTime)
                let anchor = c.popover?.positioningRect ?? .zero
                check("popover anchored on the chip", abs(anchor.minX - f.minX) < 40 && abs(anchor.midY - f.midY) < 20, "anchor=\(anchor) chip=\(f)")
                let nd = cal.date(from: DateComponents(year: 2027, month: 1, day: 5, hour: 14, minute: 15))!
                c.datePicker?.dateValue = nd
                c.timePicker?.dateValue = nd
                c.pickerChanged(nil)
                check("popover change rewrites text", ns().range(of: "@2027-01-05 14:15").location != NSNotFound)
                c.donePressed(nil)
            }
        } else { check("fixture has chip", false) }

        // 4. typing @ opens the popover at the caret; "Zítra" inserts the date
        let end = ns().length
        tv.setSelectedRange(NSRange(location: end, length: 0))
        tv.insertText("\n- [ ] test ", replacementRange: NSRange(location: NSNotFound, length: 0))
        tv.insertText("@", replacementRange: NSRange(location: NSNotFound, length: 0))
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
        check("typing @ opens popover", c.popover?.isShown == true)
        if c.popover?.isShown == true {
            let btn = NSButton(); btn.tag = 1
            c.quickPressed(btn)
            let tomorrow = DateText.format(DateText.quick(1), hasTime: false)
            check("quick 'Zítra' writes \(tomorrow)", ns().hasSuffix(tomorrow), String((tv.string).suffix(20)))
        }
        // 5. caret reveal: caret inside chip -> not a chip any more
        let lastChip = ns().range(of: "@", options: .backwards)
        tv.setSelectedRange(NSRange(location: lastChip.location + 3, length: 0))
        check("caret inside chip reveals raw text", c.chrome.isRevealed(NSRange(location: lastChip.location, length: 11)))
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        check("caret outside -> chip", !c.chrome.isRevealed(NSRange(location: lastChip.location, length: 11)))

        print(failures == 0 ? "SELFTEST OK" : "SELFTEST FAILURES: \(failures)")
        if !CommandLine.arguments.contains("--keep-open") { NSApp.terminate(nil) }
    }
}
