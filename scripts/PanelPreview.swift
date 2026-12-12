import AppKit

// Isolated design harness. Uses the same palette without any executable actions.
// It never takes key status: the panel is ordered in with orderFrontRegardless,
// beneath the desktop unless ONEBAR_PREVIEW_ONSCREEN=1, so it can be captured by
// window id while someone keeps typing elsewhere.
//
//   PanelPreview <state> <window-id-file> [light|dark]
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
        palette.previewOrigin = NSPoint(x: round(main.midX - 340), y: main.maxY - 120)
        if ProcessInfo.processInfo.environment["ONEBAR_PREVIEW_ONSCREEN"] != "1" {
            palette.panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        }

        let browser = URL(fileURLWithPath: "/Applications/Safari.app")
        let calendar = URL(fileURLWithPath: "/System/Applications/Calendar.app")
        var input = "saf"
        var typed: String?
        var state = PanelState()
        switch name {
        case "empty": input = ""
        case "review":
            input = "meeting with Alex tomorrow at 10am for half an hour"
            state.rows = [DisplayRow(id:"event", title:"Meeting with Alex", detail:"Tomorrow, 10:00–10:30 AM PST · No guests", application:calendar, verb:"Add event")]
            state.reviewing = true
            state.allowJev = false
        case "review-long":
            input = "remind the design team on Friday afternoon that the quarterly review deck needs final numbers before the offsite"
            state.rows = [DisplayRow(id:"reminder", title:"Quarterly review deck needs final numbers", detail:"Friday, 3:00 PM · Reminders, Design team list · Alert 15 minutes before, repeats never, flagged high priority", symbol:"checklist", verb:"Add reminder")]
            state.reviewing = true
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
        palette.onCancel = { app.terminate(nil) }
        palette.show(input)
        palette.update(state)
        if let typed { Self.type(typed, into: palette) }
        try? String(palette.panel.windowNumber).write(toFile:path,atomically:true,encoding:.utf8)
        DispatchQueue.main.asyncAfter(deadline:.now()+12) { app.terminate(nil) }
        withExtendedLifetime(palette) { app.run() }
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
            FileHandle.standardError.write(Data("typing: no field editor\n".utf8)); return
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
        // One undo must take text away; a font step must never sit on the undo stack by itself.
        editor.undoManager?.undo()
        let undone = palette.text.count < text.count
        editor.undoManager?.redo()
        let report = "typing: text=\(typedOK) edits=\(edits - 1)/\(text.count) fonts=\(steps) "
            + "caretAtEnd=\(caret.location == (text as NSString).length && caret.length == 0) "
            + "undoRemovesText=\(undone) redoRestores=\(palette.text == text) "
            + "panelKey=\(palette.panel.isKeyWindow) appActive=\(NSApp.isActive)\n"
        FileHandle.standardError.write(Data(report.utf8))
    }
}
