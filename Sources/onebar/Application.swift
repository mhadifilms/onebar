import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

enum AppDefaults {
    static func register(in defaults: UserDefaults = .standard) {
        // Registration is a fallback only. It never replaces a saved choice.
        defaults.register(defaults: [Jev.enabledKey: true, "pauseHistory": false, SearchLocations.enabledKey: true])
    }
}

@main enum OnebarMain {
    @MainActor static func main() {
        AppDefaults.register()
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor final class Shortcut {
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var last = Date.distantPast
    var invoke: () -> Void = {}
    private(set) var label = "Menu bar"
    private(set) var isPrimary = false

    func register() {
        if let key { UnregisterEventHotKey(key); self.key = nil }
        if handler == nil {
            var spec = EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyPressed))
            let ref = Unmanaged.passUnretained(self).toOpaque()
            InstallEventHandler(GetApplicationEventTarget(), { _, event, pointer in
                guard let event, let pointer else { return OSStatus(eventNotHandledErr) }
                var key = EventHotKeyID()
                guard GetEventParameter(event,EventParamName(kEventParamDirectObject),EventParamType(typeEventHotKeyID),
                                        nil,MemoryLayout<EventHotKeyID>.size,nil,&key) == noErr, key.signature == 0x6f6e6562 else {
                    return OSStatus(eventNotHandledErr)
                }
                let shortcut = Unmanaged<Shortcut>.fromOpaque(pointer).takeUnretainedValue()
                MainActor.assumeIsolated { shortcut.pressed() }
                return noErr
            },1,&spec,ref,&handler)
        }
        label = "Menu bar"; isPrimary = false
        guard handler != nil else { return }
        let options:[(Int,String)] = [(cmdKey,"⌘Space"),(cmdKey | controlKey | optionKey,"⌃⌥⌘Space"),(controlKey | shiftKey,"⌃⇧Space")]
        // Even when disabled, Spotlight may reserve its old shortcut against
        // exclusive registrations. Ordinary Carbon delivery still works.
        let keys = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString,
                                             "com.apple.symbolichotkeys" as CFString) as? [String:Any]
        let spotlightDisabled = (keys?["64"] as? [String:Any])?["enabled"] as? Bool == false
        for (i,choice) in options.enumerated() {
            let flags:[UInt32] = i == 0 && spotlightDisabled ? [UInt32(kEventHotKeyExclusive),0] : [UInt32(kEventHotKeyExclusive)]
            for option in flags {
                let status = RegisterEventHotKey(UInt32(kVK_Space),UInt32(choice.0),EventHotKeyID(signature:0x6f6e6562,id:1),
                                                 GetApplicationEventTarget(),option,&key)
                if status == noErr { label = choice.1; isPrimary = i == 0; return }
            }
        }
    }
    private func pressed() {
        guard -last.timeIntervalSinceNow > 0.17 else { return }
        last = Date()
        invoke()
    }
    func close() {
        if let key { UnregisterEventHotKey(key); self.key = nil }
        if let handler { RemoveEventHandler(handler); self.handler = nil }
    }
}

@MainActor final class AppDelegate: NSObject,NSApplicationDelegate,NSMenuDelegate,NSWindowDelegate {
    let shortcut = Shortcut()
    let watcher = ClipboardWatcher()
    private(set) var coordinator: Coordinator!
    private var item: NSStatusItem?
    private var preferences: NSWindow?
    private var wakeToken:NSObjectProtocol?
    private var catalogObservers=[NSObjectProtocol]()
    private var refresh:Task<Void,Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let id = Bundle.main.bundleIdentifier,
           let other = NSRunningApplication.runningApplications(withBundleIdentifier:id).first(where:{ $0.processIdentifier != getpid() }) {
            other.activate()
            NSApp.terminate(nil)
            return
        }
        // A menu-bar app has no main Edit menu by default. Supply standard
        // responder actions for the native field editor in the key sheet.
        let main=NSMenu()
        main.addItem(withTitle:"onebar",action:nil,keyEquivalent:"").submenu=NSMenu(title:"onebar")
        let edit=NSMenu(title:"Edit")
        edit.addItem(withTitle:"Paste",action:#selector(NSText.paste(_:)),keyEquivalent:"v")
        edit.addItem(withTitle:"Select All",action:#selector(NSText.selectAll(_:)),keyEquivalent:"a")
        main.addItem(withTitle:"Edit",action:nil,keyEquivalent:"").submenu=edit
        NSApp.mainMenu=main

        let button = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        item = button
        button.button?.image = NSImage(systemSymbolName:"magnifyingglass.circle",accessibilityDescription:"onebar")
        button.button?.image?.isTemplate = true
        button.button?.setAccessibilityLabel("onebar")
        let menu = NSMenu()
        menu.delegate = self; button.menu = menu
        coordinator = Coordinator(watcher:watcher)
        coordinator.settings = { [weak self] in self?.showSettings() }
        shortcut.invoke = { [weak self] in self?.coordinator.toggle() }
        register()
        coordinator.refreshCatalog()
        Task { _ = try? await Jev.shared.configure(.refresh) }
        watcher.start()
        coordinator.contentIndex.start(coordinator.searchLocations)
        let center = NSWorkspace.shared.notificationCenter
        wakeToken = center.addObserver(forName:NSWorkspace.didWakeNotification,object:nil,queue:.main) { [weak self] _ in
            Task { @MainActor in self?.register(); self?.coordinator.refreshCatalog() }
        }
        catalogObservers = [NSWorkspace.didLaunchApplicationNotification,NSWorkspace.didTerminateApplicationNotification].map { notification in
            center.addObserver(forName:notification,object:nil,queue:.main) { [weak self] _ in
                Task { @MainActor in
                    self?.refresh?.cancel()
                    self?.refresh = Task { @MainActor [weak self] in
                        do { try await Task.sleep(nanoseconds:1_500_000_000); self?.coordinator.refreshCatalog() } catch {}
                    }
                }
            }
        }
        Task.detached(priority:.utility) {
            // Both model instances load on first use, off the AppKit thread.
            _ = EmojiIndex.shared
        }
    }
    @objc func register() {
        shortcut.register()
        updateStatus()
    }
    func updateStatus() {
        let controls:String
        if AXIsProcessTrusted() {controls="Accessibility enabled"}
        else {controls="Enable Accessibility for native app controls"}
        item?.button?.toolTip = "onebar  " + shortcut.label + "\n" + controls
    }
    func applicationWillTerminate(_ notification: Notification) {
        coordinator?.contentIndex.stop()
        shortcut.close()
        if let wakeToken {NSWorkspace.shared.notificationCenter.removeObserver(wakeToken)}
        for observe in catalogObservers {NSWorkspace.shared.notificationCenter.removeObserver(observe)}
    }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool) -> Bool {
        if coordinator != nil && !coordinator.palette.visible { coordinator.toggle() }
        return true
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        updateStatus()
        menu.removeAllItems()
        func add(_ title:String,_ selector:Selector, key:String = "", symbol:String? = nil) {
            let command = NSMenuItem(title:title,action:selector,keyEquivalent:key)
            command.target = self
            if let symbol { command.image = NSImage(systemSymbolName:symbol,accessibilityDescription:nil) }
            menu.addItem(command)
        }
        add("Show onebar    " + shortcut.label,#selector(show),symbol:"magnifyingglass")
        let count=coordinator.jobs.entries.count
        add(count==0 ? "Show Queue" : "Show Queue (\(count))",#selector(queue),symbol:"list.bullet")
        if !shortcut.isPrimary { add("Retry ⌘Space",#selector(register),symbol:"keyboard") }
        menu.addItem(.separator())
        add("Search Clipboard",#selector(history),symbol:"clipboard")
        add("Find Files",#selector(files),symbol:"doc")
        add("Find Emoji",#selector(emoji),symbol:"face.smiling")
        add("Refresh Applications",#selector(refreshApps),symbol:"arrow.clockwise")
        menu.addItem(.separator())
        add(watcher.paused ? "Enable Clipboard History" : "Pause Clipboard History",#selector(pause),symbol:watcher.paused ? "play" : "pause")
        add("Settings…",#selector(showSettings),key:",",symbol:"gearshape")
        add("Quit onebar",#selector(quit),key:"q")
    }
    @objc func show() { coordinator.show("") }
    @objc func queue() { coordinator.show("queue") }
    @objc func history() { coordinator.show("clipboard ") }
    @objc func files() { coordinator.show("files ") }
    @objc func emoji() { coordinator.show("emoji ") }
    @objc func refreshApps() { coordinator.refreshCatalog() }
    func applicationDidBecomeActive(_ notification:Notification) { updateStatus() }
    @objc func pause() { watcher.paused.toggle() }
    @objc func quit() { NSApp.terminate(nil) }

    @objc func showSettings() {
        coordinator.dismiss(restoringFocus:false)
        let size=NSSize(width:508,height:min(658,(NSScreen.main?.visibleFrame.height ?? 800)-74))
        if preferences == nil {
            let window = SettingsWindow(contentRect:NSRect(origin:.zero,size:size),styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false)
            window.title = "onebar Settings"
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.setFrameAutosaveName("onebarPreferences")
            preferences = window
            window.center()
        }
        let view = Preferences(owner:self)
        preferences?.contentView = NSHostingView(rootView:view)
        preferences?.setContentSize(size)
        coordinator.activateForDialog()
        preferences?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification:Notification) {
        guard let window = notification.object as? NSWindow,window === preferences else {return}
        DispatchQueue.main.async { [weak self] in self?.coordinator.restoreDialogFocus() }
    }
}

private final class SettingsWindow:NSWindow {
    override func performKeyEquivalent(with event:NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command,.option,.shift,.control]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with:event)
    }
    override func cancelOperation(_ sender:Any?) { performClose(sender) }
}
