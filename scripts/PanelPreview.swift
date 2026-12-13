import AppKit

// Isolated design harness. Uses the same palette without any executable actions.
// It never takes key status: the panel is ordered in with orderFrontRegardless,
// beneath the desktop unless ONEBAR_PREVIEW_ONSCREEN=1, so it can be captured by
// window id while someone keeps typing elsewhere.
//
//   PanelPreview <state> <window-id-file> [light|dark]
//   PanelPreview keyboard --check
@main @MainActor enum PanelPreview {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let arguments = Array(CommandLine.arguments.dropFirst())
        let name = arguments.first ?? "results"
        let path = arguments.count > 1 ? arguments[1] : ".qa/panel.id"
        let look = arguments.count > 2 ? arguments[2] : "system"
        let palette = Palette()
        switch look {
        case "light": palette.panel.appearance = NSAppearance(named: .aqua)
        case "dark": palette.panel.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        // A window that is entirely offscreen cannot be captured, so by default the panel sits
        // beneath the desktop: on a display at full scale, yet never drawn over anyone's work.
        let main = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 720)
        palette.previewOrigin = NSPoint(x: round(main.midX - palette.panel.frame.width / 2), y: main.maxY - 120)
        if path == "--check" || ProcessInfo.processInfo.environment["ONEBAR_PREVIEW_ONSCREEN"] != "1" {
            palette.panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        }

        let browser = URL(fileURLWithPath: "/Applications/Safari.app")
        let calendar = URL(fileURLWithPath: "/System/Applications/Calendar.app")
        var input = "saf"
        var typed: String?
        var state = PanelState()
        switch name {
        case "empty": input = ""
        case "answer", "answer-long", "answer-job":
            state.inlineAnswer = true
            state.allowJev = false
            state.footer = "⌘C Copy result"
            input = "18% of 240"
            state.rows = [DisplayRow(id:"value", title:"43.2", detail:"0.18 × 240", symbol:"equal", verb:"Copy")]
            if name == "answer-long" {
                input = "what time is 10am in Tokyo in Los Angeles?"
                state.rows = [DisplayRow(id:"value", title:"5:00 PM, Saturday, December 12 in Los Angeles",
                                         detail:"10:00 AM, Sunday, December 13 in Tokyo", symbol:"clock", verb:"Copy")]
            }
            if name == "answer-job" {
                input = "72°F in celsius"
                state.rows = [DisplayRow(id:"value", title:"22.22 °C", detail:"72 °F", symbol:"thermometer.medium", verb:"Copy")]
                state.jobCount = 1
                state.jobs = [.init(id:UUID(),name:"Search Slack",detail:"Reading matches…",symbol:"ellipsis.circle",active:true)]
            }
        case "draft":
            input = "Could you take a look at the cut this afternoon?"
            state.draftBar = DraftBar(app:"Slack", recipient:"Sam", active:.body, appURL:URL(fileURLWithPath:"/Applications/Slack.app"))
            state.allowJev = false
            state.footer = "⇧⇥  Change recipient     esc  Back to command"
        case "keyboard": input = ""
        case "app-results":
            input="find messages about the rough cut in Slack"
            state.status="Search results · Slack"
            state.allowJev=false
            state.jobCount=1
            state.footer="1 of 12    ↑↓ Read    ↩ Copy    esc Back"
            let app=URL(fileURLWithPath:"/Applications/Slack.app")
            let examples=[
                "Sam shared the first rough cut with sound. The opening is the same, but the title card now comes after the first line of dialogue.",
                "Can we review the rough cut before lunch?",
                "I'll send the color notes on the rough cut this afternoon.",
                "The new rough cut is in the review folder."
            ]
            state.previewText=examples[0]
            state.resultApp=app
            state.resultTerm="rough cut"
            state.rows=examples.enumerated().map{DisplayRow(id:"match:\($0.offset)",title:$0.element,application:app,verb:"Copy")}
        case "queue", "queue-typing":
            input = name == "queue" ? "" : "joy emoji"
            state.allowJev = false
            state.jobCount = 3
            state.jobs = [
                .init(id:UUID(),name:"Contact sheet",detail:"43 of 116 checked · 8 found",symbol:"ellipsis.circle",active:true),
                .init(id:UUID(),name:"Add a task in Todoist",detail:"Queued",symbol:"clock",active:true),
                .init(id:UUID(),name:"Search in Slack",detail:"3 results",symbol:"checkmark.circle",active:false)
            ]
            if name == "queue-typing" {
                state.jobs.removeLast(2)
                state.footer="↩ Copy symbol"
                state.rows=[DisplayRow(id:"emoji",title:"Face with Tears of Joy",detail:"Emoji & Symbols",verb:"Copy",glyph:"😂")]
            }
        case "review":
            input = "meeting with Alex tomorrow at 10am for half an hour"
            state.rows = [DisplayRow(id:"event", title:"Meeting with Alex", detail:"Tomorrow, 10:00–10:30 AM PST · No guests", application:calendar, verb:"Add event")]
            state.reviewing = true
            state.allowJev = false
        case "review-long":
            input = "remind the design team on Friday afternoon that the quarterly review deck needs final numbers before the offsite"
            state.rows = [DisplayRow(id:"reminder", title:"Quarterly review deck needs final numbers", detail:"Friday, 3:00 PM · Reminders, Design team list · Alert 15 minutes before, repeats never, flagged high priority", symbol:"checklist", verb:"Add reminder")]
            state.reviewing = true
            state.allowJev = false
        case "action":
            input = "ask chatgpt dot to give me a slack summary"
            state.rows = [DisplayRow(id:"prompt", title:"Ask Dot in ChatGPT", detail:"Give me a Slack summary", application:URL(fileURLWithPath:"/Applications/ChatGPT.app"), verb:"Compose")]
        case "busy":
            input = "search for trees in Safari"
            state.status = "Looking for Search in Safari…"
            state.busy = true
            state.allowJev = false
        case "busy-rows":
            input = "search for trees in Safari"
            state.status = "Asking Jev…"
            state.busy = true
            state.allowJev = false
            state.rows = [DisplayRow(id:"safari", title:"Safari", detail:"Application", application:browser, verb:"Open")]
        case "none":
            input = "zzqx"
            state.status = "No matches on this Mac"
        case "footer":
            input = "saf"
            state.footer = "Accessibility access is off, so actions inside apps are unavailable"
            state.rows = [DisplayRow(id:"safari", title:"Safari", detail:"Application", application:browser, verb:"Open")]
        case "long":
            input = "draft a reply to the last message from Sam saying I can meet Thursday morning but not before nine thirty"
            state.rows = [DisplayRow(id:"path", title:"A very long result title that has to truncate cleanly before it reaches the action label on the right", detail:"/Users/example/Documents/Projects/2026/Quarterly Planning/Drafts/Archive/Final/notes-final-v3.md", symbol:"doc.text", verb:"Open")]
        case "second":
            state.canComplete = true
            state.selected = 1
            state.rows = Self.sample(browser)
        case "typing":
            input = ""
            typed = "meeting with Alex tomorrow at 10am for half an hour in the big room"
        default:
            state.canComplete = true
            state.rows = Self.sample(browser)
        }
        palette.onMove = { offset in
            if !state.rows.isEmpty {
                state.selected = (state.selected + state.rows.count + offset) % state.rows.count
                palette.update(state)
            }
        }
        guard !palette.panel.canBecomeKey, palette.panel.ignoresMouseEvents else { exit(1) }
        palette.show(input)
        if name == "keyboard" || typed != nil {
            palette.panel.makeFirstResponder(palette.panel.initialFirstResponder)
        }
        if name == "motion" { Self.motion(state, in: palette) }
        else { palette.update(state) }
        if name == "keyboard" { Self.keyboard(in: palette) }
        if let typed { Self.type(typed, into: palette) }
        guard !palette.panel.canBecomeKey, !palette.panel.isKeyWindow, !app.isActive else { exit(1) }
        if path == "--check" {
            guard ["keyboard", "motion", "typing"].contains(name) else { exit(2) }
            palette.hide()
            return
        }
        try? String(palette.panel.windowNumber).write(toFile:path,atomically:true,encoding:.utf8)
        // Keep the display and animation clocks running without dispatching
        // application events. The capture script ends this process after 0.5s.
        withExtendedLifetime(palette) { RunLoop.main.run(until: Date().addingTimeInterval(12)) }
    }

    /// These events go straight to an unordered window. None are posted to macOS.
    /// The three pasteboard selectors are intercepted before they can read or
    /// change the user's clipboard.
    private final class ClipboardProbe: NSTextView {
        var calls = [String]()
        override func copy(_ sender: Any?) { calls.append("copy") }
        override func cut(_ sender: Any?) { calls.append("cut") }
        override func pasteAsPlainText(_ sender: Any?) { calls.append("paste") }
    }

    static func keyboard(in palette: Palette) {
        func expect(_ ok: Bool, _ title: String) {
            if !ok { FileHandle.standardError.write(Data("keyboard failed: \(title)\n".utf8)); exit(1) }
        }
        guard let editor = palette.panel.firstResponder as? NSTextView else { exit(1) }
        let probe = ClipboardProbe()
        var actions = [String]()
        palette.onMove = { actions.append("move \($0)") }
        palette.onCancel = { actions.append("cancel") }
        palette.onAccept = { actions.append("accept") }
        palette.onComplete = { actions.append("complete") }
        palette.onQueue = { actions.append("queue") }
        palette.onJev = { actions.append("jev") }
        let targetPanel = LauncherPanel(contentRect: NSRect(x: 0, y: 0, width: 100, height: 50),
                                        styleMask: [.borderless, .nonactivatingPanel],
                                        backing: .buffered, defer: false)
        expect(!targetPanel.isVisible && !targetPanel.isKeyWindow, "isolated responder")
        expect(targetPanel.windowNumber > 0 && targetPanel.windowNumber != palette.panel.windowNumber, "distinct windows")
        let foreign = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                      timestamp: 0, windowNumber: palette.panel.windowNumber, context: nil,
                                      characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 53)!
        targetPanel.routeKey = { _ in exit(1) }
        palette.panel.routeKey = { _ in exit(1) }
        expect(!palette.panel.dispatchKey(foreign), "preview rejects shortcuts")
        expect(!targetPanel.dispatchKey(foreign), "other window rejects shortcuts")
        palette.panel.routeKey = nil
        func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], _ letter: String = "",
                   target: NSTextView? = nil, repeating: Bool = false, handled: Bool = true) {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                               timestamp: 0, windowNumber: targetPanel.windowNumber, context: nil,
                                               characters: letter, charactersIgnoringModifiers: letter,
                                               isARepeat: repeating, keyCode: code) else { exit(1) }
            var calls = 0
            targetPanel.routeKey = {
                calls += 1
                let result = palette.handleKey($0, in: target ?? editor)
                expect(result == handled, "handled key \(code)")
                return result
            }
            if !handled { expect(!targetPanel.dispatchKey(event), "unhandled key") }
            else if flags.contains(.command) { expect(targetPanel.performKeyEquivalent(with:event), "equivalent") }
            else { targetPanel.sendEvent(event) }
            expect(calls == 1, "one dispatch")
            targetPanel.routeKey = nil
        }
        func selection() -> String { (editor.string as NSString).substring(with: editor.selectedRange()) }
        expect(!palette.panel.isKeyWindow && !NSApp.isActive, "inactive before")
        palette.replaceText("edit 👨🏽‍💻")
        press(123, .shift)
        expect(selection() == "👨🏽‍💻", "grapheme selection")
        press(124, .shift)
        expect(selection().isEmpty, "reverse selection")
        palette.replaceText("first second")
        press(123, [.option, .shift])
        expect(selection() == "second", "select word")
        press(123, .command)
        expect(editor.selectedRange() == NSRange(location:0, length:0), "command left")
        press(124, [.command, .shift])
        expect(selection() == "first second", "extend to end")
        press(124, .command)
        press(126, .shift)
        expect(selection() == "first second", "shift up")
        press(123, .command)
        press(125, .shift)
        expect(selection() == "first second", "shift down")
        press(124, .command)
        press(123, .option)
        expect(editor.selectedRange() == NSRange(location:6, length:0), "option left")
        press(124, .option)
        press(51, .option)
        expect(palette.text == "first ", "delete word")
        press(6, .command, "z")
        expect(palette.text == "first second", "undo")
        press(6, [.command,.shift], "Z")
        expect(palette.text == "first ", "redo")
        press(0, [.command,.capsLock], "A")
        expect(selection() == "first ", "select all")
        press(8, .command, "c", target:probe)
        press(7, .command, "x", target:probe)
        press(9, .command, "v", target:probe)
        expect(probe.calls == ["copy","cut","paste"], "pasteboard selectors")
        var answer = PanelState()
        answer.inlineAnswer = true
        answer.allowJev = false
        answer.rows = [DisplayRow(id:"math", title:"62", verb:"Copy")]
        palette.update(answer)
        probe.string = "31 * 2"
        probe.setSelectedRange(NSRange(location:0, length:2))
        press(8, .command, "c", target:probe)
        expect(actions.isEmpty && probe.calls.count == 4 && probe.calls.last == "copy", "selected text wins")
        probe.setSelectedRange(NSRange(location:6, length:0))
        press(8, .command, "c", target:probe)
        press(8, .command, "c", target:probe, repeating:true)
        expect(actions == ["accept"] && probe.calls.count == 4, "copy one answer")
        answer.rows[0].verb = "Open"
        palette.update(answer)
        press(8, .command, "c", target:probe)
        expect(actions == ["accept"] && probe.calls.count == 5, "copy never opens")
        actions.removeAll()
        var draft = PanelState()
        draft.draftBar = DraftBar(app:"Messenger", recipient:"Alex", active:.body, appURL:nil)
        palette.update(draft)
        palette.update(PanelState())
        expect((palette.panel.initialFirstResponder as? NSTextField)?.placeholderString == "search anything.", "restore placeholder")
        press(126); press(125); press(48); press(38,.command,"j")
        press(36,.command); press(36); press(36,repeating:true); press(53); press(53,repeating:true)
        press(2, .command, "d", handled:false)
        editor.setMarkedText("仮", selectedRange: NSRange(location:1, length:0), replacementRange:editor.selectedRange())
        expect(editor.hasMarkedText(), "marked text")
        press(36, handled:false); press(53, handled:false)
        editor.unmarkText()
        expect(actions == ["move -1", "move 1", "complete", "queue", "jev", "accept", "cancel"], "shortcuts")
        expect(!palette.panel.isKeyWindow && !NSApp.isActive, "inactive after")
        palette.replaceText("edit a search")
        press(123, [.option,.shift])
        FileHandle.standardError.write(Data("keyboard: selection, word movement, undo/redo, copy/cut/paste routing, answer copy, IME and command actions passed. Inactive.\n".utf8))
    }

    static func motion(_ state: PanelState, in palette: Palette) {
        guard let glass = palette.panel.contentView as? NSGlassEffectView else { exit(1) }
        func settle(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        let capsule = palette.panel.frame
        let radius = glass.cornerRadius
        let input = palette.text
        palette.hide()
        palette.update(state)
        let expanded = palette.panel.frame
        let expandedRadius = glass.cornerRadius
        palette.show(input)
        palette.update(state)
        settle(0.065)
        let mid = palette.panel.frame
        let midRadius = glass.cornerRadius
        palette.update(PanelState())
        settle(0.04)
        palette.update(state)
        settle(0.30)
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let asleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        let moved = mid.height > capsule.height && mid.height < expanded.height && midRadius > expandedRadius && midRadius < radius
        guard (reduced || moved || (asleep && mid == capsule && midRadius == radius)),
              mid.maxY == capsule.maxY, palette.panel.frame == expanded,
              glass.cornerRadius == expandedRadius, palette.text == input, !palette.panel.isKeyWindow, !NSApp.isActive else {
            FileHandle.standardError.write(Data("motion failed: heights \(capsule.height) \(mid.height) \(expanded.height) \(palette.panel.frame.height), radii \(radius) \(midRadius) \(expandedRadius) \(glass.cornerRadius)\n".utf8))
            exit(1)
        }
        FileHandle.standardError.write(Data("motion: reduce=\(reduced) asleep=\(asleep) top fixed, height \(capsule.height) → \(mid.height) → \(expanded.height), radius \(radius) → \(midRadius) → \(expandedRadius). Interrupted and settled. Inactive.\n".utf8))
    }

    static func sample(_ browser: URL) -> [DisplayRow] {
        [
            DisplayRow(id:"safari", title:"Safari", detail:"Application", application:browser, verb:"Open"),
            DisplayRow(id:"search", title:"Search the web for “saf”", detail:"Default browser",symbol:"globe",verb:"Search"),
            DisplayRow(id:"site", title:"Safari User Guide", detail:"support.apple.com",symbol:"safari",verb:"Open")
        ]
    }

    /// Drives the real field editor one character at a time without the window being key,
    /// then reports how the field adapted. Exercises the live-typing path of the panel.
    static func type(_ text: String, into palette: Palette) {
        var edits = 0
        palette.onEdit = { _ in edits += 1 }
        palette.setText("")
        guard let editor = palette.panel.firstResponder as? NSTextView else {
            FileHandle.standardError.write(Data("typing: no field editor\n".utf8)); exit(1)
        }
        var sizes = [String]()
        for character in text {
            editor.insertText(String(character), replacementRange: editor.selectedRange())
            let size = editor.font?.pointSize ?? 0
            if sizes.last != "\(size)" { sizes.append("\(size)") }
        }
        let caret = editor.selectedRange()
        let steps = sizes.joined(separator: ">")
        let typedOK = palette.text == text
        let changes = edits - 1
        // One undo must take text away; a font step must never sit on the undo stack by itself.
        editor.undoManager?.undo()
        let undone = palette.text.count < text.count
        editor.undoManager?.redo()
        let report = "typing: text=\(typedOK) edits=\(changes)/\(text.count) fonts=\(steps) "
            + "caretAtEnd=\(caret.location == (text as NSString).length && caret.length == 0) "
            + "undoRemovesText=\(undone) redoRestores=\(palette.text == text) "
            + "panelKey=\(palette.panel.isKeyWindow) appActive=\(NSApp.isActive)\n"
        FileHandle.standardError.write(Data(report.utf8))
        guard typedOK, changes == text.count, caret.location == (text as NSString).length,
              caret.length == 0, undone, palette.text == text else { exit(1) }
    }
}
