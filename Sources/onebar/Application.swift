import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

enum AppDefaults {
    static func register(in defaults: UserDefaults = .standard) {
        // Registration is a fallback only. It never replaces a saved choice.
        defaults.register(defaults: [Jev.enabledKey: false, "allowHelper": false, "pauseHistory": true])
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
    fileprivate var coordinator: Coordinator!
    private var item: NSStatusItem?
    private var preferences: NSWindow?
    private var wakeToken:NSObjectProtocol?
    private var launchToken:NSObjectProtocol?
    private var refresh:Task<Void,Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let id = Bundle.main.bundleIdentifier,
           let other = NSRunningApplication.runningApplications(withBundleIdentifier:id).first(where:{ $0.processIdentifier != getpid() }) {
            other.activate()
            NSApp.terminate(nil)
            return
        }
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
        watcher.start()
        let center = NSWorkspace.shared.notificationCenter
        wakeToken = center.addObserver(forName:NSWorkspace.didWakeNotification,object:nil,queue:.main) { [weak self] _ in
            Task { @MainActor in self?.register(); self?.coordinator.refreshCatalog() }
        }
        launchToken = center.addObserver(forName:NSWorkspace.didLaunchApplicationNotification,object:nil,queue:.main) { [weak self] _ in
            Task { @MainActor in
                self?.refresh?.cancel()
                self?.refresh = Task { @MainActor [weak self] in
                    do { try await Task.sleep(nanoseconds:1_500_000_000); self?.coordinator.refreshCatalog() } catch {}
                }
            }
        }
        Task.detached(priority:.utility) {
            _ = Potion.shared; _ = EmojiIndex.shared; _ = Pointer.shared
        }
    }
    @objc func register() {
        shortcut.register()
        item?.button?.toolTip = "onebar  " + shortcut.label
    }
    func applicationWillTerminate(_ notification: Notification) {
        shortcut.close()
        for observe in [wakeToken,launchToken].compactMap({$0}) { NSWorkspace.shared.notificationCenter.removeObserver(observe) }
    }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool) -> Bool {
        if coordinator != nil && !coordinator.palette.visible { coordinator.toggle() }
        return true
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title:String,_ selector:Selector, key:String = "", symbol:String? = nil) {
            let command = NSMenuItem(title:title,action:selector,keyEquivalent:key)
            command.target = self
            if let symbol { command.image = NSImage(systemSymbolName:symbol,accessibilityDescription:nil) }
            menu.addItem(command)
        }
        add("Show onebar    " + shortcut.label,#selector(show),symbol:"magnifyingglass")
        if !shortcut.isPrimary { add("Retry ⌘Space",#selector(register),symbol:"keyboard") }
        menu.addItem(.separator())
        add("Search Clipboard",#selector(history),symbol:"clipboard")
        add("Find Files",#selector(files),symbol:"doc")
        add("Find Emoji",#selector(emoji),symbol:"face.smiling")
        menu.addItem(.separator())
        add(watcher.paused ? "Enable Clipboard History" : "Pause Clipboard History",#selector(pause),symbol:watcher.paused ? "play" : "pause")
        add("Settings…",#selector(showSettings),key:",",symbol:"gearshape")
        add("Quit onebar",#selector(quit),key:"q")
    }
    @objc func show() { coordinator.show("") }
    @objc func history() { coordinator.show("clipboard ") }
    @objc func files() { coordinator.show("files ") }
    @objc func emoji() { coordinator.show("emoji ") }
    @objc func pause() { watcher.paused.toggle() }
    @objc func quit() { NSApp.terminate(nil) }

    @objc func showSettings() {
        coordinator.dismiss(restoringFocus:false)
        if preferences == nil {
            let window = SettingsWindow(contentRect:NSRect(x:0,y:0,width:540,height:660),styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false)
            window.title = "onebar Settings"
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.setFrameAutosaveName("onebarPreferences")
            preferences = window
            window.center()
        }
        let view = Preferences(owner:self)
        preferences?.contentView = NSHostingView(rootView:view)
        preferences?.setContentSize(NSSize(width:540,height:min(800,(NSScreen.main?.visibleFrame.height ?? 800)-74)))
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

private struct Preferences: View {
    unowned var owner:AppDelegate
    private var history: State<Bool>
    private var login: State<Bool>
    private var smart: State<Bool>
    private var permission: State<Bool>
    private var notice = State(initialValue:"")
    private var askingClear = State(initialValue:false)

    @MainActor init(owner:AppDelegate) {
        self.owner = owner
        history = State(initialValue:!owner.watcher.paused)
        login = State(initialValue:SMAppService.mainApp.status == .enabled)
        smart = State(initialValue:UserDefaults.standard.bool(forKey:Jev.enabledKey))
        permission = State(initialValue:UserDefaults.standard.bool(forKey:"allowHelper"))
    }
    var body: some View {
        Form {
            Section("General") {
                LabeledContent("Show onebar") {
                    Text(owner.shortcut.label).font(.system(.body,design:.rounded).weight(.semibold))
                    if !owner.shortcut.isPrimary {
                        Button("Retry ⌘Space") { owner.register(); owner.showSettings() }
                    }
                }
                Toggle("Open at login",isOn:login.projectedValue).onChange(of:login.wrappedValue) { _,on in
                    do {
                        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
                    } catch { notice.wrappedValue = "Review onebar in Login Items." }
                }
                HStack {
                    Text("\(owner.coordinator.catalog.apps.count) applications")
                    Spacer()
                    Button("Refresh") { owner.coordinator.refreshCatalog(); notice.wrappedValue = "Refreshing applications…" }
                }
                Text("Use ↑↓ to select, Tab to narrow a search, Return to act and Esc to go back. ⌘, opens Settings.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Clipboard") {
                Toggle("Remember copies on this Mac",isOn:history.projectedValue)
                    .onChange(of:history.wrappedValue) { _,v in owner.watcher.paused = !v }
                Text("Up to 3,000 items, encrypted with a Keychain key. New images are read with on-device text recognition. Marked private copies are skipped.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("Check Access") { owner.watcher.tick(manual:true); notice.wrappedValue = owner.watcher.status }
                        .disabled(!history.wrappedValue)
                    Button("Clear History…",role:.destructive) { askingClear.wrappedValue = true }
                    Spacer()
                    Text(owner.watcher.status).font(.caption).foregroundStyle(.secondary)
                }
                if let id = UserDefaults.standard.string(forKey:"historyApplication"),
                   let manager = owner.coordinator.catalog.apps.first(where:{$0.bundleID == id}) {
                    LabeledContent("Earlier copies",value:manager.name + "  " + (UserDefaults.standard.string(forKey:"olderShortcut") ?? ""))
                }
            }
            Section("Intelligence") {
                Toggle("Automatically rank actions with Jev",isOn:smart.projectedValue).disabled(!Jev.available)
                    .onChange(of:smart.wrappedValue) { _,v in UserDefaults.standard.set(v,forKey:Jev.enabledKey) }
                Text(Jev.available ? "Automatic ranking sends a limited command pattern and match categories to TypeSafe after a pause. ⌘Return sends the typed command. Matched files, copies and screen contents stay local. Sensitive searches skip Jev." : "TypeSafe isn’t configured. On-device search and controls still work.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("App controls") {
                HStack {
                    Text(AXIsProcessTrusted() ? "Accessibility enabled" : "Use native Accessibility")
                    Spacer()
                    Button("System Settings…") {
                        let options = ["AXTrustedCheckOptionPrompt":true] as CFDictionary
                        _ = AXIsProcessTrustedWithOptions(options)
                        NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                    }
                }
                if FileManager.default.fileExists(atPath:Desktop.helper.path) {
                    Toggle("Use BackgroundComputerUse when needed",isOn:permission.projectedValue)
                        .onChange(of:permission.wrappedValue) { _,v in UserDefaults.standard.set(v,forKey:"allowHelper") }
                }
            }
            if !notice.wrappedValue.isEmpty { Text(notice.wrappedValue).foregroundStyle(.secondary) }
        }.formStyle(.grouped).frame(width:540).frame(minHeight:460,idealHeight:730,maxHeight:.infinity)
        .alert("Clear onebar’s clipboard history?",isPresented:askingClear.projectedValue) {
            Button("Cancel",role:.cancel) {}
            Button("Clear History",role:.destructive) {
                Task { @MainActor in
                    do { try await ClipboardVault.shared.clear(); notice.wrappedValue = "Clipboard history cleared." }
                    catch { notice.wrappedValue = "Couldn’t clear all clipboard history." }
                }
            }
        } message: { Text("This removes saved copies from onebar only. The current clipboard will stay intact.") }
    }
}
