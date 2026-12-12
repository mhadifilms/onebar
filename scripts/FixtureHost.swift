import AppKit

final class FixturePanel:NSPanel {
    override var canBecomeKey:Bool {false}
    override var canBecomeMain:Bool {false}
}

/// A disposable AppKit app. Advertise a focused control for AX clients while
/// keeping the actual panel behind the desktop and never taking keyboard focus.
final class FixtureApplication: NSApplication {
    var current:NSView?
    override var accessibilityFocusedUIElement: Any? {MainActor.assumeIsolated {
        if let field=current as? NSTextField {return field.cell}
        return current
    }}
    let to = NSTextField(frame:NSRect(x:35,y:230,width:400,height:32))
    let message = NSTextField(frame:NSRect(x:35,y:35,width:400,height:32))
    var options=[NSButton]()
    var chosen:String?
    var container:NSView!
    @objc func newMessage() {
        container.subviews.forEach {$0.removeFromSuperview()}
        to.setAccessibilityLabel("To")
        container.addSubview(to)
        current = to
    }
    @objc func choose(_ sender:NSButton) {
        container.subviews.forEach {$0.removeFromSuperview()}
        chosen = sender.title
        message.setAccessibilityLabel("Message to "+sender.title)
        container.addSubview(message)
        current = message
    }
    func refresh() {
        guard current === to, to.stringValue == "tan",options.isEmpty else {return}
        for (i,title) in ["Tansy Reed","Tanya Chen"].enumerated() {
            let option = NSButton(title:title,target:self,action:#selector(choose(_:)))
            option.frame=NSRect(x:35,y:185-i*40,width:180,height:32)
            container.addSubview(option)
            options.append(option)
        }
    }
}

@main enum FixtureHost {
    @MainActor static func main() {
        guard CommandLine.arguments.count == 2 else { exit(2) }
        let app = FixtureApplication.shared as! FixtureApplication
        // The optional helper enumerates only regular app bundles.
        app.setActivationPolicy(Bundle.main.bundleIdentifier == "local.onebar.repro.fixture" ? .regular : .accessory)
        app.finishLaunching()
        let win=FixturePanel(contentRect:NSRect(x:150,y:260,width:470,height:340),styleMask:[.nonactivatingPanel,.titled],backing:.buffered,defer:false)
        win.title="onebar isolated AX fixture "+CommandLine.arguments[1]
        win.level=NSWindow.Level(rawValue:Int(CGWindowLevelForKey(.desktopWindow))-1)
        win.hidesOnDeactivate=false
        win.isReleasedWhenClosed=false
        app.container=win.contentView!
        let text=NSTextView(frame:NSRect(x:18,y:22,width:426,height:210))
        let selected = String(repeating:"Selected scene notes. ",count:36) + "Last word."
        text.string="Ignore this prefix · " + selected + " · and this suffix."
        text.setAccessibilityLabel("Test selection")
        app.container.addSubview(text)
        let button = NSButton(title:"New message", target:app,action:#selector(FixtureApplication.newMessage))
        button.frame=NSRect(x:20,y:265,width:180,height:32)
        app.container.addSubview(button)
        win.orderFrontRegardless()
        win.makeFirstResponder(text)
        text.setSelectedRange((text.string as NSString).range(of:selected))
        app.current=text
        app.setAccessibilityFocusedWindow(win)
        app.setAccessibilityMainWindow(win)
        precondition(!app.isActive && !win.isKeyWindow)
        let deadline=Date().addingTimeInterval(45)
        var verified = false
        while Date()<deadline {
            RunLoop.main.run(until:Date().addingTimeInterval(0.04))
            app.refresh()
            if !verified,app.current === app.message,app.message.stringValue == selected,
               app.chosen == "Tanya Chen",!app.isActive,!win.isKeyWindow {
                verified = true
                print("Exact fixture result verified")
                fflush(stdout)
            }
        }
        win.orderOut(nil)
    }
}
