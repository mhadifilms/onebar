import AppKit

final class FixturePanel:NSPanel {
    override var canBecomeKey:Bool {false}
    override var canBecomeMain:Bool {false}
}

// A background-capable AX control. AppKit's default performClick can
// activate a regular button's app before the target-action runs. Keep that
// policy out of the fixture, and fail immediately if onebar changed focus.
final class FixtureAction:NSButton {
    override func accessibilityPerformPress() -> Bool {
        MainActor.assumeIsolated {
            guard isEnabled,let action,!NSApp.isActive,window?.isKeyWindow==false else {return false}
            return NSApp.sendAction(action,to:target,from:self)
        }
    }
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
    let search=NSTextField(frame:NSRect(x:16,y:21,width:230,height:32))
    let task=NSTextField(frame:NSRect(x:16,y:21,width:230,height:32))
    var searches=0,creates=0,viewChanges=0
    func button(_ name:String,_ action:Selector,_ frame:CGRect,in box:NSView) {
        let b=FixtureAction(title:name,target:self,action:action)
        b.frame=frame
        box.addSubview(b)
    }
    func group(_ title:String,y:Int) -> NSView {
        let box=NSView(frame:NSRect(x:12,y:y,width:440,height:80))
        box.setAccessibilityElement(true);box.setAccessibilityRole(.group)
        box.setAccessibilityLabel(title)
        container.addSubview(box)
        return box
    }
    @objc func showSearch() {
        container.subviews.forEach {$0.removeFromSuperview()}
        let box=group("Search",y:235)
        search.setAccessibilityLabel("Search")
        box.addSubview(search)
        button("Search",#selector(submitSearch),CGRect(x:260,y:20,width:147,height:32),in:box)
        current=search
    }
    @objc func submitSearch() {
        searches+=1
        guard searches==1,search.stringValue=="rough cut",!isActive,container.window?.isKeyWindow==false else {exit(6)}
        let box=group("Search results",y:125)
        let text=NSTextField(labelWithString:"Rough cut notes from the producer")
        text.frame=NSRect(x:12,y:28,width:390,height:28);box.addSubview(text)
        button("Add task",#selector(showTask),CGRect(x:20,y:36,width:140,height:32),in:container)
        print("One background search verified");fflush(stdout)
    }
    @objc func showTask() {
        container.subviews.forEach {$0.removeFromSuperview()}
        let box=group("Quick Add",y:180)
        task.setAccessibilityLabel("Task name");box.addSubview(task)
        button("Add task",#selector(submitTask),CGRect(x:265,y:24,width:160,height:32),in:box)
        current=task
    }
    @objc func submitTask() {
        creates+=1
        guard creates==1,task.stringValue=="Check the render",!isActive,container.window?.isKeyWindow==false else {exit(7)}
        container.subviews.forEach {$0.removeFromSuperview()}
        let text=NSTextField(labelWithString:task.stringValue)
        text.frame=NSRect(x:18,y:115,width:300,height:32)
        container.addSubview(text)
        let bar=group("Navigation",y:210)
        bar.setAccessibilityRole(.toolbar)
        button("Today",#selector(showToday),CGRect(x:14,y:14,width:105,height:34),in:bar)
        button("Add task",#selector(showTask),CGRect(x:152,y:14,width:120,height:34),in:bar)
        current=nil
        print("One background task verified");fflush(stdout)
    }
    @objc func showToday() {
        viewChanges+=1
        guard viewChanges==1,creates==1,!isActive,container.window?.isKeyWindow==false else {exit(10)}
        container.subviews.forEach {$0.removeFromSuperview()}
        let list=group("Today",y:175)
        list.setAccessibilityRole(.list)
        for (index,title) in ["Check the render","Review the score"].enumerated() {
            let label=NSTextField(labelWithString:title)
            label.frame=NSRect(x:10,y:42-index*32,width:380,height:26)
            list.addSubview(label)
        }
        setAccessibilityFocusedWindow(nil)
        setAccessibilityMainWindow(nil)
        print("Task view verified");fflush(stdout)
    }
    @objc func arrange() {
        guard !isActive,container.window?.isKeyWindow==false else {exit(8)}
        print("Nested menu verified");fflush(stdout)
    }
    func installMenu() {
        let bar=NSMenu()
        let appItem=bar.addItem(withTitle:"Fixture",action:nil,keyEquivalent:"")
        appItem.submenu=NSMenu(title:"Fixture")
        let layer=bar.addItem(withTitle:"Layer",action:nil,keyEquivalent:"")
        let layers=NSMenu(title:"Layer");layer.submenu=layers
        let arrange=layers.addItem(withTitle:"Arrange",action:nil,keyEquivalent:"")
        let items=NSMenu(title:"Arrange");arrange.submenu=items
        let front=items.addItem(withTitle:"Bring to Front",action:#selector(self.arrange),keyEquivalent:"d")
        front.keyEquivalentModifierMask=[.command,.shift]
        front.target=self
        mainMenu=bar
    }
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
        button("Search",#selector(showSearch),CGRect(x:22,y:224,width:125,height:32),in:container)
        current = message
    }
    func refresh() {
        guard current === to, to.stringValue == "tan",options.isEmpty else {return}
        for (i,title) in ["Tansy Reed","Tanya Chen"].enumerated() {
            let option = FixtureAction(title:title,target:self,action:#selector(choose(_:)))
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
        app.setActivationPolicy(.accessory)
        let activated=NotificationCenter.default.addObserver(forName:NSApplication.didBecomeActiveNotification,object:app,queue:.main){_ in
            print("Fixture activated unexpectedly");fflush(stdout)
        }
        defer { NotificationCenter.default.removeObserver(activated) }
        app.finishLaunching()
        let win=FixturePanel(contentRect:NSRect(x:150,y:260,width:470,height:340),styleMask:[.nonactivatingPanel,.titled],backing:.buffered,defer:false)
        win.title="onebar isolated AX fixture "+CommandLine.arguments[1]
        win.level=NSWindow.Level(rawValue:Int(CGWindowLevelForKey(.desktopWindow))-1)
        win.hidesOnDeactivate=false
        win.setAccessibilitySubrole(.standardWindow)
        win.isReleasedWhenClosed=false
        app.container=win.contentView!
        app.installMenu()
        let text=NSTextView(frame:NSRect(x:18,y:22,width:426,height:210))
        let selected = String(repeating:"Selected scene notes. ",count:36) + "Last word."
        text.string="Ignore this prefix · " + selected + " · and this suffix."
        text.setAccessibilityLabel("Test selection")
        app.container.addSubview(text)
        let button = FixtureAction(title:"New message", target:app,action:#selector(FixtureApplication.newMessage))
        button.frame=NSRect(x:20,y:265,width:180,height:32)
        app.container.addSubview(button)
        win.orderFrontRegardless()
        win.makeFirstResponder(text)
        text.setSelectedRange((text.string as NSString).range(of:selected))
        app.current=text
        let utility=FixturePanel(contentRect:NSRect(x:20,y:20,width:100,height:70),
                                styleMask:[.nonactivatingPanel,.titled,.utilityWindow],backing:.buffered,defer:false)
        utility.level=win.level
        utility.hidesOnDeactivate=false
        utility.title="Fixture inspector"
        utility.setAccessibilitySubrole(.floatingWindow)
        utility.orderFrontRegardless()
        win.orderFrontRegardless()
        app.setAccessibilityFocusedWindow(win)
        app.setAccessibilityMainWindow(win)
        precondition(!app.isActive && !win.isKeyWindow)
        let deadline=Date().addingTimeInterval(45)
        var verified = false
        while Date()<deadline {
            RunLoop.main.run(until:Date().addingTimeInterval(0.04))
            if app.isActive || win.isKeyWindow {exit(9)}
            app.refresh()
            if !verified,app.current === app.message,app.message.stringValue == selected,
               app.chosen == "Tanya Chen",!app.isActive,!win.isKeyWindow {
                verified = true
                print("Exact fixture result verified")
                fflush(stdout)
            }
        }
        win.orderOut(nil)
        utility.orderOut(nil)
    }
}
