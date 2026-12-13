import Foundation
import AppKit
import ApplicationServices

// Only propagate the kind of list, never the surrounding conversation text.
enum ConversationScope: Sendable {
    case none, sidebar, section, people, channels

    func children(role:String, label:String, expanded:Bool) -> ConversationScope {
        let list = ["AXOutline","AXList","AXTable","AXGroup","AXScrollArea"].contains(role)
        let heading = role == "AXRow" && self != .none && expanded
        if list || heading {
            switch label.norm {
            case "people","contacts","members","users","direct messages","direct conversations","friends","teammates","dms":
                return .people
            case "channels","public channels","private channels","rooms","teams and channels":
                return .channels
            case "channels and direct messages","channels and chats","conversations","chats","recent chats","chat list","messages sidebar":
                return .sidebar
            default: break
            }
        }
        if heading && self == .sidebar { return .section }
        if ["AXRow","AXCell","AXOption","AXButton","AXLink"].contains(role) { return .none }
        return self
    }
}

/// A menu item's declared key equivalent, never a request to post key events.
struct MenuEquivalent:Equatable,Sendable {
    let key:String
    let modifiers:Int

    init?(key:String,modifiers:Int) {
        // AX defaults to Command. Bit 3 explicitly removes it.
        guard (0...7).contains(modifiers),key.utf8.count==1,key.has(#"^[a-z0-9]$"#) else {return nil}
        self.key=key.uppercased()
        self.modifiers=modifiers
    }

    static func looksLike(_ text:String) -> Bool {
        text.has(#"^(?:[⌘⇧⌃⌥]|(?:cmd|command|ctrl|control|opt|option|shift|alt)\s*(?:\+|\s+[a-z0-9]$|\s+(?:cmd|command|ctrl|control|opt|option|shift|alt)\b))"#)
    }

    init?(_ phrase:String) {
        guard phrase.count<=48,Self.looksLike(phrase),!phrase.has(#"\+\s*\+|\+$"#) else {return nil}
        var value=phrase.clean.lowercased()
        for (symbol,word) in [("⌘","cmd"),("⇧","shift"),("⌥","opt"),("⌃","ctrl")] {
            value=value.replacingOccurrences(of:symbol,with:" "+word+" ")
        }
        let tokens=value.split(whereSeparator:{$0==" " || $0=="+"})
        guard (2...5).contains(tokens.count),let key=tokens.last else {return nil}
        var bits=0,command=false
        for token in tokens.dropLast() {
            let bit:Int
            switch token {
            case "command","cmd":guard !command else {return nil};command=true;continue
            case "shift":bit=1
            case "option","opt","alt":bit=2
            case "control","ctrl":bit=4
            default:return nil
            }
            guard bits & bit==0 else {return nil}
            bits |= bit
        }
        guard command else {return nil}
        self.init(key:String(key),modifiers:bits)
    }

    var display:String {
        (modifiers & 4 != 0 ? "⌃":"")+(modifiers & 2 != 0 ? "⌥":"")+(modifiers & 1 != 0 ? "⇧":"")+"⌘"+key
    }
}

struct UIControl: Identifiable, Equatable, Sendable {
    var id: String
    var role: String
    var label: String
    var value: String = ""
    var placeholder: String = ""
    var rect: CGRect = .zero
    var focused = false
    var enabled = true
    var editable = false
    var pressed = false
    var expanded = false
    var link: URL?
    var menu: String = ""
    var scope: ConversationScope = .none
    var inSearchGroup = false

    // Some search dialogs name the group "Search" and its only editor "Query".
    // Don't carry the group's meaning through a result list or another control.
    static func searchChildren(role:String, label:String, inherited:Bool) -> Bool {
        if role == "AXGroup", label.clean.folded == "search" { return true }
        return inherited && label.clean.isEmpty &&
            ["AXGroup","AXScrollArea","AXSplitGroup","AXToolbar"].contains(role)
    }

    // Ephemeral proof of an exact write when a transport supplies only a
    // short preview on readback. Valid for one unchanged snapshot.
    var verifiedInputHash: Int?
    var form=FormScope()
    var canConfirm=false
    var isNativeSearch=false
    var truncated=false
    var submenu=false
    var origin:WindowIdentity?
    var parentID:String?
    var childIndex:Int?
    var linkedList:String?
    var shortcut:MenuEquivalent?
    var matchedKey=false
    // Many AppKit checkboxes expose an NSNumber. Treat other numeric
    // attributes (including mixed and momentary buttons) as unknown.
    static func controlValue(_ attribute:Any,role:String) -> String {
        if let text=attribute as? String {return text}
        if ["AXCheckBox","AXSwitch","AXRadioButton"].contains(role),let value=attribute as? NSNumber {
            return value.stringValue
        }
        return ""
    }
    var checked:Bool? {
        guard role=="AXCheckBox" || role=="AXSwitch",value=="0" || value=="1" else {return nil}
        return value=="1"
    }
    var actionable: Bool { enabled && (editable || pressed || ["AXButton","AXLink","AXMenuItem","AXRadioButton","AXCheckBox","AXRow","AXCell","AXTab","AXPopUpButton","AXComboBox","AXMenuBarItem"].contains(role)) }
    var key: String { label.norm }
    var isBlank: Bool {
        let t = value.clean
        if t.isEmpty { return true }
        if !placeholder.isEmpty { return t == placeholder.clean }
        // A few rich text controls expose placeholder text inside AXValue.
        // A short draft like "to" or "message" is not enough to infer that.
        guard editable, role == "AXTextArea" || role == "AXTextField" else { return false }
        switch t {
        case "Send a message", "Type a message", "Type a message here", "Write a message":
            return ["message", "chat", "send a message"].contains(key)
        case "Task name", "Enter a task", "Add a task":
            return ["task name", "task title"].contains(key)
        case "Ask anything", "Ask a question":
            return ["ask", "prompt", "question", "ask anything"].contains(key)
        default: return false
        }
    }
    var kind: PointerItem.Kind {
        switch role {
        case "AXTextField","AXTextArea","AXSearchField": return .textbox
        case "AXCheckBox","AXSwitch": return .checkbox
        case "AXLink": return .link
        case "AXComboBox","AXPopUpButton": return .dropdown
        case "AXRow","AXCell","AXMenuItem","AXOption","AXMenuBarItem": return .option
        case "AXTab","AXRadioButton": return .tab
        case "AXStaticText": return .text
        default: return editable ? .textbox : .button
        }
    }
    func item(in frame:CGRect) -> PointerItem {
        let bounds: CGRect
        if !frame.isEmpty, !rect.isEmpty {
            let inner = rect.intersection(frame)
            bounds = inner.isNull ? .zero : CGRect(x:(inner.minX-frame.minX)/frame.width,y:(frame.maxY-inner.maxY)/frame.height,
                                                  width:inner.width/frame.width,height:inner.height/frame.height)
        } else { bounds = .zero }
        return PointerItem(kind:kind,label:label,checked:role == "AXCheckBox" && value == "1",
                           focused:focused,expanded:expanded,bounds:bounds)
    }
}

struct UISnapshot: Sendable {
    var window:String
    var pid:pid_t
    var token:String
    var frame:CGRect
    var controls:[UIControl]
    var label:String
    var incompleteMenu=false
    var inputs:[UIControl] { controls.filter { $0.enabled && $0.editable } }
    func has(_ pattern:String) -> Bool { controls.contains { $0.label.has(pattern) } }
    func sees(_ text:String) -> Bool {
        let n = text.norm
        return !n.isEmpty && controls.contains { $0.value.norm.contains(n) || $0.label.norm.contains(n) }
    }
}

enum DesktopOperation {
    case click(UIControl)
    case type(UIControl,String)
    case refineSearch(UIControl,CompletedSearch,String)
    /// A single letter in a focused completion field. Some rich editors discard AXValue writes.
    case completionLetter(UIControl,String)
}

protocol UITransport: AnyObject {
    var canUseSearchMenu:Bool {get}
    func read(menu:[String]) async throws -> UISnapshot
    func perform(_ op:DesktopOperation, on state:UISnapshot) async throws
    func submit(_ action:Submission, on state:UISnapshot) async throws
    func restoreFilter(_ field:UIControl,query:String,on state:UISnapshot) async throws
    func selection(_ kind:SelectionReference,from app:DesktopApp) async throws -> SelectionContent
}

extension UITransport {
    var canUseSearchMenu:Bool {false}
    func submit(_ action:Submission,on state:UISnapshot) async throws {throw DesktopProblem.unavailable}
    func restoreFilter(_ field:UIControl,query:String,on state:UISnapshot) async throws {throw DesktopProblem.unavailable}
    // Only a visible web area is evidence of the current page. An
    // arbitrary page link is never evidence of selected text.
    func selection(_ kind:SelectionReference,from app:DesktopApp) async throws -> SelectionContent {
        guard app.isBrowser, kind == .link || kind == .automatic else {throw DesktopProblem.permission}
        let state = try await read(menu:[])
        let urls = Set(state.controls.filter{$0.role == "AXWebArea" && $0.enabled && !$0.rect.isEmpty}.compactMap(\.link))
        guard urls.count == 1,let url = urls.first else {throw SelectionContent.unavailable}
        return try SelectionContent.checked(url.absoluteString,kind:.link,origin:app.name)
    }
}

enum DesktopProblem {
    static let stale = OnebarError("The window changed. Run the command again.")
    static let unavailable = OnebarError("No controls are available in this window.")
    static let permission = OnebarError("Enable Accessibility in onebar Settings to use app controls.")
    static let occupied = OnebarError("I left the existing draft untouched.")
    static let unverified = OnebarError("Check the app. I couldn’t verify the change, so I stopped.")
    static let inactive = OnebarError("No running window. Nothing was opened.")
    static let noWindow = OnebarError("The app is running, but macOS isn’t exposing a window to onebar.")
    static let hiddenWindow = OnebarError("The window is hidden, minimized or on another desktop.")
    static let ambiguousWindow = OnebarError("Several windows are available and none is selected.")
    static let focusChanged = OnebarError("Focus changed. Stopped without another action.")
}

struct WindowCandidate {
    var focused:Bool,main:Bool,standard:Bool,available:Bool

    /// AXWindows can contain duplicate handles, or even the application
    /// itself when no usable window is available. Preserve ordering and
    /// stop if filtering would redirect a selected window to another one.
    static func distinct<T: Hashable>(_ listed: [T], focused: T?, main: T?,
                                      isWindow: (T) -> Bool) throws -> [T] {
        let selected = [focused,main].compactMap { $0 }
        var seen = Set<T>(), windows = [T]()
        for handle in listed + selected where seen.insert(handle).inserted {
            if isWindow(handle) { windows.append(handle) }
            else if selected.contains(handle) { throw DesktopProblem.noWindow }
        }
        guard !windows.isEmpty else { throw DesktopProblem.noWindow }
        return windows
    }

    static func select(_ windows:[Self]) throws -> Int {
        guard !windows.isEmpty else {throw DesktopProblem.noWindow}
        // An unavailable focused window must not redirect an edit into an
        // unrelated document. Ignore utility panels for the fallback.
        for key in [\Self.focused,\Self.main] {
            let matches=windows.indices.filter {windows[$0][keyPath:key]}
            if matches.count>1 {throw DesktopProblem.ambiguousWindow}
            if let index=matches.first {
                guard windows[index].available else {throw DesktopProblem.hiddenWindow}
                return index
            }
        }
        let eligible=windows.indices.filter {windows[$0].standard && windows[$0].available}
        guard !eligible.isEmpty else {throw DesktopProblem.hiddenWindow}
        guard eligible.count==1 else {throw DesktopProblem.ambiguousWindow}
        return eligible[0]
    }
}

/// Pin the application instance and the user's original foreground separately.
/// A queued job must never attach to an app that restarted while it was waiting.
struct RunningTarget:Sendable {
    let pid:pid_t
    let launch:Date?
    let foreground:pid_t
    let app:DesktopApp
    @MainActor init(_ app:DesktopApp) throws {
        guard let pid=Desktop.currentPID(app),let process=NSRunningApplication(processIdentifier:pid),
              let foreground=NSWorkspace.shared.frontmostApplication?.processIdentifier else {throw DesktopProblem.inactive}
        self.pid=pid;self.app=app;self.foreground=foreground;launch=process.launchDate
    }
    func check() throws {
        try Task.checkCancellation()
        guard let process=NSRunningApplication(processIdentifier:pid),!process.isTerminated,process.launchDate==launch,
              process.bundleIdentifier == app.bundleID,process.bundleURL?.resolvingSymlinksInPath().path == app.url.resolvingSymlinksInPath().path
        else {throw DesktopProblem.stale}
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == foreground else {throw DesktopProblem.focusChanged}
    }
}

enum Desktop {
    @MainActor static func activate(_ app:DesktopApp) async throws -> pid_t {
        guard app.url.isFileURL, app.url.pathExtension == "app",
              Bundle(url:app.url)?.bundleIdentifier == app.bundleID else { throw OnebarError("This app moved. Refresh the app list.") }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        let running = try await NSWorkspace.shared.openApplication(at:app.url,configuration:config)
        if !running.isActive { running.activate() }
        return running.processIdentifier
    }
    @MainActor static func open(_ url: URL, in browser: DesktopApp?) async throws {
        guard url.isWeb else { throw OnebarError("Only public web links can open here.") }
        if let browser {
            guard browser.isBrowser, Bundle(url:browser.url)?.bundleIdentifier == browser.bundleID else { throw OnebarError("The selected browser is unavailable.") }
            _ = try await NSWorkspace.shared.open([url],withApplicationAt:browser.url,configuration:.init())
        } else if !NSWorkspace.shared.open(url) { throw OnebarError("The default browser did not open this link.") }
    }
    @MainActor static func currentPID(_ app:DesktopApp) -> pid_t? {
        let path=app.url.resolvingSymlinksInPath().path
        let matches=NSRunningApplication.runningApplications(withBundleIdentifier:app.bundleID).filter {
            !$0.isTerminated && $0.bundleURL?.resolvingSymlinksInPath().path == path
        }
        return matches.count == 1 ? matches[0].processIdentifier : nil
    }
    static func transport(_ app:DesktopApp,pid:pid_t,session:RunningTarget? = nil) async throws -> UITransport {
        guard AXIsProcessTrusted() else { throw DesktopProblem.permission }
        return NativeAccessibility(pid:pid,session:session)
    }
}

/// The direct path uses macOS Accessibility. Handles exist for one snapshot only.
/// Avoid an app-wide keyboard fallback when a specific control cannot be verified.
final class NativeAccessibility: UITransport {
    // AXPress on an application's menu bar can implicitly activate it.
    // A background search stays inside its window or stops.
    var canUseSearchMenu:Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }
    private let pid: pid_t
    private let app: AXUIElement
    private var handles = [String:AXUIElement]()
    // AX lists can gain dozens of suggestions between two reads. The index
    // in a traversal is not the identity of the field receiving the query.
    // Keep an element's identity only while it survives consecutive reads.
    private var identities = [AXUIElement:String]()
    private var nextIdentity:UInt64 = 0
    private var latest = ""
    private var verificationField: AXUIElement?
    private var liveFilter:(field:AXUIElement,list:AXUIElement,query:String)?
    private var previousSearch:CompletedSearch?
    private let session:RunningTarget?
    init(pid:pid_t,session:RunningTarget? = nil) {
        self.pid = pid
        self.session=session
        app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app,0.35)
        AXUIElementSetAttributeValue(app,"AXManualAccessibility" as CFString,kCFBooleanTrue)
    }

    private func value(_ element:AXUIElement,_ key:String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element,key as CFString,&result) == .success else { return nil }
        return result
    }
    private func element(_ owner:AXUIElement,_ key:String) -> AXUIElement? {
        guard let v = value(owner,key),CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }
    private func string(_ e:AXUIElement,_ name:String) -> String { value(e,name) as? String ?? "" }
    private func rect(_ e:AXUIElement) -> CGRect {
        var p = CGPoint.zero, size = CGSize.zero
        guard let a = value(e,kAXPositionAttribute), let b = value(e,kAXSizeAttribute),
              CFGetTypeID(a) == AXValueGetTypeID(),CFGetTypeID(b) == AXValueGetTypeID(),
              AXValueGetValue(a as! AXValue,.cgPoint,&p), AXValueGetValue(b as! AXValue,.cgSize,&size) else { return .zero }
        return CGRect(x:p.x,y:-p.y-size.height,width:size.width,height:size.height)
    }
    /// Read one explicit selection. The normal discovery walk never requests
    /// AXSelectedText, and this path never synthesizes Copy or changes focus.
    func selection(_ kind:SelectionReference,from source:DesktopApp) async throws -> SelectionContent {
        try Task.checkCancellation()
        guard let window = element(app,kAXFocusedWindowAttribute) else {throw SelectionContent.unavailable}
        let focused = element(app,kAXFocusedUIElementAttribute)
        func url(_ e:AXUIElement, _ key:String) -> URL? {
            let v = value(e,key)
            return (v as? URL) ?? (v as? String).flatMap(URL.init(string:))
        }
        func secure(_ e:AXUIElement) -> Bool {
            string(e,kAXSubroleAttribute) == "AXSecureTextField" || string(e,kAXRoleAttribute) == "AXSecureTextField" ||
            (value(e,"AXProtectedContent") as? Bool) == true
        }
        func verified(_ content:SelectionContent) throws -> SelectionContent {
            try Task.checkCancellation()
            guard let current = element(app,kAXFocusedWindowAttribute), CFEqual(current,window) else {throw DesktopProblem.stale}
            if let focused {
                guard let fresh = element(app,kAXFocusedUIElementAttribute),CFEqual(focused,fresh) else {throw DesktopProblem.stale}
            }
            guard kind.accepts(content) else {throw SelectionContent.unavailable}
            return content
        }
        var ancestors = [AXUIElement]()
        var next = focused
        while let e = next, ancestors.count < 10 {
            guard !secure(e) else {throw SelectionContent.protected}
            ancestors.append(e)
            if CFEqual(e,window) {break}
            next = element(e,kAXParentAttribute)
        }
        if kind != .file,let focused {
            let text = string(focused,kAXSelectedTextAttribute)
            if !text.clean.isEmpty, kind != .link || text.clean.has(#"^https?://"#) {
                return try verified(SelectionContent.checked(text,origin:source.name))
            }
        }
        if kind == .file || kind == .automatic {
            for container in ancestors where ["AXOutline","AXTable","AXList","AXBrowser","AXGroup","AXScrollArea","AXGrid"].contains(string(container,kAXRoleAttribute)) {
                let selected = value(container,kAXSelectedRowsAttribute) as? [AXUIElement] ??
                    value(container,kAXSelectedChildrenAttribute) as? [AXUIElement] ?? []
                if selected.isEmpty {continue}
                guard selected.count == 1 else {throw OnebarError("Select a single item to include.")}
                var items = selected, files = Set<URL>(), cursor = 0
                while cursor < min(items.count,32) {
                    let item = items[cursor]; cursor += 1
                    try Task.checkCancellation()
                    if secure(item) {throw SelectionContent.protected}
                    if let link = url(item,kAXURLAttribute), link.isFileURL {files.insert(link)}
                    else if let children = value(item,kAXChildrenAttribute) as? [AXUIElement] {
                        items.append(contentsOf:children.prefix(12))
                    }
                }
                if files.count > 1 {throw OnebarError("Select a single file to include.")}
                if let file = files.first {return try verified(SelectionContent.file(file,origin:source.name))}
            }
            if kind == .file, let file = url(window,kAXDocumentAttribute), file.isFileURL {
                return try verified(SelectionContent.file(file,origin:source.name))
            }
        }
        if source.isBrowser && (kind == .automatic || kind == .link) {
            if let page = url(window,kAXDocumentAttribute),page.isWeb {
                return try verified(SelectionContent.checked(page.absoluteString,kind:.link,origin:source.name))
            }
            if let area = ancestors.first(where:{string($0,kAXRoleAttribute) == "AXWebArea"}),
               let page = url(area,kAXURLAttribute),page.isWeb {
                return try verified(SelectionContent.checked(page.absoluteString,kind:.link,origin:source.name))
            }
            let state = try await read(menu:[])
            let pages = Set(state.controls.filter{$0.role == "AXWebArea" && !$0.rect.isEmpty}.compactMap(\.link))
            if pages.count == 1,let page = pages.first {
                return try verified(SelectionContent.checked(page.absoluteString,kind:.link,origin:source.name))
            }
        }
        throw SelectionContent.unavailable
    }

    private func describe(_ e:AXUIElement,id:String,menu:String,resultRow:Bool=false, container:((String,String,String) -> Void)? = nil) -> UIControl? {
        let keys = ["AXRole","AXSubrole","AXTitle","AXDescription","AXValue","AXPlaceholderValue","AXFocused","AXEnabled","AXExpanded","AXURL","AXHidden","AXProtectedContent","AXHelp"]
        var raw:CFArray?
        guard AXUIElementCopyMultipleAttributeValues(e,keys as CFArray,AXCopyMultipleAttributeOptions(rawValue:0),&raw) == .success,
              let values = raw as? [Any], values.count == keys.count,
              let role = values[0] as? String, values[1] as? String != "AXSecureTextField",values[10] as? Bool != true,
              values[11] as? Bool != true else { return nil }
        let placeholder = values[5] as? String ?? ""
        let desc = values[3] as? String ?? ""
        let val = UIControl.controlValue(values[4],role:role)
        let entry = ["AXTextField","AXTextArea","AXSearchField","AXComboBox"].contains(role)
        var text = (values[2] as? String ?? "").clean
        if text.isEmpty { text = desc.isEmpty ? placeholder : desc }
        if text.isEmpty && role == "AXStaticText" { text = val }
        if text.isEmpty,["AXButton","AXPopUpButton","AXGroup"].contains(role),
           let help=values[12] as? String,help.has(#"^(?:search|find)\b"#) {text=help.clean}
        // Unnamed layout groups matter for ancestry but aren't actionable rows.
        container?(role,text,values[1] as? String ?? "")
        if text.isEmpty && !entry && !["AXWebArea","AXList","AXTable","AXOutline"].contains(role) { return nil }
        var names: CFArray?
        _ = AXUIElementCopyActionNames(e,&names)
        let actions=names as? [String] ?? []
        let press = actions.contains("AXPress")
        // Only the destination field needs enough characters to verify the
        // longest allowed draft. Keep ordinary discovery previews short.
        let longRow=resultRow && !entry && ["AXGroup","AXRow","AXListItem","AXStaticText","AXCell"].contains(role)
        let limit = longRow ? 8192 : (entry && verificationField.map({ CFEqual(e,$0) }) == true ? 4096 : 520)
        let labelLimit=longRow ? limit : 260
        var node=UIControl(id:id,role:role,label:String(text.prefix(labelLimit)),value:String(val.prefix(limit)),placeholder:placeholder,
                         rect:rect(e),focused:(values[6] as? Bool) == true,enabled:(values[7] as? Bool) != false,editable:entry,
                         pressed:press,expanded:values[8] as? Bool == true,link:values[9] as? URL,menu:menu,
                         canConfirm:actions.contains("AXConfirm"),isNativeSearch:role == "AXSearchField" || values[1] as? String == "AXSearchField",
                         truncated:val.count>limit || text.count>labelLimit)
        if role=="AXMenuItem",!menu.isEmpty,values[7] as? Bool==true,
           let char=value(e,kAXMenuItemCmdCharAttribute) as? String,!char.isEmpty,
           let mods=value(e,kAXMenuItemCmdModifiersAttribute) as? Int {
            node.shortcut=MenuEquivalent(key:char,modifiers:mods)
        }
        return node
    }

    private func currentWindow() throws -> AXUIElement {
        guard (value(app,kAXHiddenAttribute) as? Bool) != true else {throw DesktopProblem.hiddenWindow}
        let focused=element(app,kAXFocusedWindowAttribute)
        let main=element(app,kAXMainWindowAttribute)
        let listed=value(app,kAXWindowsAttribute) as? [AXUIElement] ?? []
        let windows=try WindowCandidate.distinct(listed,focused:focused,main:main) { handle in
            !CFEqual(handle,app) && string(handle,kAXRoleAttribute)==kAXWindowRole
        }
        // Stage Manager can omit an app's main AX window from the on-screen
        // list even though it is neither hidden nor minimized. Use geometry
        // only to disambiguate a fallback when AX has no selected window.
        let needsFallback=focused==nil && main==nil
        let info=needsFallback ? CGWindowListCopyWindowInfo(.optionOnScreenOnly,kCGNullWindowID) as? [[String:Any]] : nil
        let frames=(info ?? []).compactMap { item -> CGRect? in
            guard item[kCGWindowOwnerPID as String] as? pid_t==pid,
                  let bounds=item[kCGWindowBounds as String] as? [String:Any] else {return nil}
            return CGRect(dictionaryRepresentation:bounds as CFDictionary)
        }
        let candidates=windows.map { window in
            let r=rect(window)
            let onScreen=frames.contains { abs($0.minX-r.minX)<=3 && abs($0.minY+r.maxY)<=3 &&
                abs($0.width-r.width)<=3 && abs($0.height-r.height)<=3 }
            var displays:UInt32=0
            let bounds=CGRect(x:r.minX,y:-r.maxY,width:r.width,height:r.height)
            let intersects=CGGetDisplaysWithRect(bounds,0,nil,&displays) == .success && displays>0
            let available = !r.isEmpty && intersects && (!needsFallback || onScreen) && (value(window,kAXMinimizedAttribute) as? Bool) != true &&
                (value(window,"AXHidden") as? Bool) != true
            return WindowCandidate(focused:focused.map{CFEqual($0,window)}==true,main:main.map{CFEqual($0,window)}==true,
                                   standard:string(window,kAXSubroleAttribute)=="AXStandardWindow",available:available)
        }
        return windows[try WindowCandidate.select(candidates)]
    }
    func read(menu:[String] = []) async throws -> UISnapshot {
        try Task.checkCancellation()
        try session?.check()
        let window=try currentWindow()
        let frame = rect(window)
        let focus = element(app,kAXFocusedUIElementAttribute)
        var list = [UIControl](), refs = [String:AXUIElement]()
        var currentIdentities = [AXUIElement:String]()
        var queue = [(window,"",0,ConversationScope.none,false,FormScope(),String?.none,Int?.none)]
        if let bar = element(app,kAXMenuBarAttribute) { queue.append((bar,"",0,.none,false,FormScope(),nil,nil)) }
        var seen = Set<AXUIElement>()
        var incompleteMenu=false
        var cursor = 0
        let begin = Date()
        while cursor < queue.count && cursor < 2600 && -begin.timeIntervalSinceNow < 2.4 {
            try Task.checkCancellation()
            let (e,group,depth,scope,inSearch,form,parent,index) = queue[cursor]; cursor += 1
            guard seen.insert(e).inserted else {continue}
            if depth>=40 {
                if !group.isEmpty {incompleteMenu=true}
                continue
            }
            let id: String
            if let previous = identities[e] {id=previous}
            else {nextIdentity &+= 1;id=String(nextIdentity)}
            currentIdentities[e]=id
            var searchChildren = false,accessible=false
            var childForm=form
            let dataRow=parent != nil && (form.results==parent || form.collection==parent ||
                (form.dialog != nil && form.results != nil && form.resultRow==parent))
            var node = describe(e,id:id,menu:group,resultRow:dataRow) { role, label, subrole in
                accessible=true
                searchChildren = UIControl.searchChildren(role:role,label:label,inherited:inSearch)
                childForm=form.children(role,label,id:id,subrole:subrole)
            }
            guard accessible else {continue}
            node?.scope = scope
            node?.parentID=parent
            node?.childIndex=index
            node?.inSearchGroup = inSearch
            node?.form=form
            if let focus, CFEqual(focus,e) {node?.focused = true}
            let isMenu = node?.role == "AXMenuBarItem" || node?.role == "AXMenuItem" || !group.isEmpty
            let kids = (!isMenu ? value(e,kAXVisibleChildrenAttribute) as? [AXUIElement] : nil) ?? value(e,kAXChildrenAttribute) as? [AXUIElement] ?? []
            if isMenu && kids.count>1200 {incompleteMenu=true}
            if node?.role == "AXMenuItem" {node?.submenu = !kids.isEmpty}
            if let node, !group.isEmpty || node.rect.isEmpty || node.rect.intersects(frame) || node.role == "AXMenuBarItem" {
                list.append(node); refs[id] = e
            }
            var submenu=group
            if let node,node.role == "AXMenuBarItem" {
                guard menu.first == "*" || menu.first == node.label else {continue}
                submenu=node.label
            } else if let node,node.submenu {submenu=group+" › "+node.label}
            let childScope = node.map { scope.children(role:$0.role,label:$0.label,expanded:$0.expanded) } ?? scope
            if kids.count < 12000 {
                for (offset,child) in kids.prefix(1200).enumerated() {
                    queue.append((child,submenu,depth+1,childScope,searchChildren,childForm,id,offset))
                }
            }
        }
        // Resolve explicit editor-to-list relationships only within this
        // window's tree. A nearby list is not evidence it belongs to a field.
        for i in list.indices where list[i].role=="AXComboBox" && list[i].form.dialog != nil {
            if let owner=refs[list[i].id],let link=linkedElement(owner) {
                list[i].linkedList=currentIdentities[link]
            }
        }
        latest = UUID().uuidString
        handles = refs
        identities = currentIdentities
        if cursor<queue.count,!menu.isEmpty,queue[cursor...].contains(where:{!$0.1.isEmpty}) {incompleteMenu=true}
        return UISnapshot(window:String(CFHash(window)),pid:pid,token:latest,frame:frame,controls:list,
                          label:string(window,kAXTitleAttribute),incompleteMenu:incompleteMenu)
    }


    private func validate(_ state:UISnapshot) throws {
        try Task.checkCancellation()
        try session?.check()
        guard state.pid==pid,latest==state.token,let window=try? currentWindow(),
              String(CFHash(window))==state.window,rect(window)==state.frame,
              string(window,kAXTitleAttribute)==state.label else {throw DesktopProblem.stale}
    }
    private func target(_ node:UIControl,in state:UISnapshot) throws -> AXUIElement {
        guard state.controls.contains(node),let e=handles[node.id],
              let fresh=describe(e,id:node.id,menu:node.menu),fresh.enabled,
              fresh.label == node.label,fresh.role == node.role,
              fresh.rect == node.rect,fresh.value==node.value,fresh.pressed==node.pressed,fresh.shortcut==node.shortcut,
              !fresh.truncated || !node.editable else {throw DesktopProblem.stale}
        if !node.menu.isEmpty {
            if !canUseSearchMenu,state.controls.contains(where:{$0.role=="AXWebArea"}) {
                throw OnebarError("This menu can bring the app forward. No command was pressed.")
            }
            var path=[String](),parent=element(e,kAXParentAttribute)
            for _ in 0..<24 {
                guard let p=parent else {break}
                let role=string(p,kAXRoleAttribute)
                if ["AXMenuBarItem","AXMenuItem"].contains(role) {
                    guard (value(p,kAXEnabledAttribute) as? Bool) != false else {throw DesktopProblem.stale}
                    path.insert(string(p,kAXTitleAttribute),at:0)
                }
                if role=="AXMenuBarItem" {break}
                parent=element(p,kAXParentAttribute)
            }
            guard path.joined(separator:" › ") == node.menu,!node.submenu,
                  (value(e,kAXChildrenAttribute) as? [AXUIElement] ?? []).isEmpty else {throw DesktopProblem.stale}
        } else {
            guard state.containsVisible(node) else {throw DesktopProblem.stale}
            if let owner=element(e,kAXWindowAttribute),String(CFHash(owner)) != state.window {throw DesktopProblem.stale}
        }
        return e
    }
    private func press(_ element:AXUIElement,_ action:String,in state:UISnapshot) throws {
        try validate(state)
        latest=""
        guard AXUIElementPerformAction(element,action as CFString) == .success else {throw DesktopProblem.unverified}
    }
    func perform(_ op:DesktopOperation,on state:UISnapshot) async throws {
        try validate(state)
        let previous=previousSearch
        previousSearch=nil
        switch op {
        case .click(let node):
            guard node.pressed else {throw DesktopProblem.unavailable}
            let e=try target(node,in:state)
            let source=CompletedSearch(state,launcher:node)
            try press(e,kAXPressAction,in:state)
            previousSearch=source
        case .type(let node,let text):
            guard node.editable,node.isBlank,!node.truncated else {throw DesktopProblem.occupied}
            try await write(text,to:node,in:state)
        case .refineSearch(let node,let proof,let text):
            guard previous==proof,proof.canReplace(node,in:state),let field=handles[node.id],
                  (value(field,kAXFocusedAttribute) as? Bool)==true,
                  string(field,kAXValueAttribute)==proof.term else {throw DesktopProblem.occupied}
            if let focus=element(app,kAXFocusedUIElementAttribute),!CFEqual(focus,field) {throw DesktopProblem.stale}
            try await write(text,to:node,in:state)
        case .completionLetter(let node,let letter):
            guard node.role=="AXComboBox",node.focused,letter.has(#"^[a-z]$"#),node.value.clean.has(#"^[a-z]{0,5}$"#) else {throw DesktopProblem.stale}
            try await write(node.value.clean+letter,to:node,in:state)
        }
    }
    private func write(_ text:String,to node:UIControl,in state:UISnapshot) async throws {
        guard Grounding.transferable(text),!Privacy.sensitive(text) else {throw DesktopProblem.occupied}
        let e=try target(node,in:state)
        var settable=DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(e,kAXValueAttribute as CFString,&settable) == .success,settable.boolValue else {throw DesktopProblem.unavailable}
        liveFilter=nil
        // A linked picker such as a recipient field isn't a search palette.
        if node.linkedList != nil, node.form.dialog != nil, node.role=="AXComboBox",
           node.form.search == nil, node.label.has(#"^search\b"#) {
            guard state.linkedFilter(value:"")==node,let session,session.foreground != pid,
                  let list=linkedElement(e),let linked=node.linkedList,let ref=handles[linked],CFEqual(ref,list),
                  value(e,kAXValueAttribute) as? String == "", !Grounding.restricted(text) else {throw DesktopProblem.stale}
            liveFilter=(e,list,text)
            try await setFilter(node,to:text,on:state)
            return
        }
        try validate(state)
        latest=""
        verificationField=e
        guard AXUIElementSetAttributeValue(e,kAXValueAttribute as CFString,text as CFString) == .success else {throw DesktopProblem.unverified}
    }
    private func linkedElement(_ element:AXUIElement) -> AXUIElement? {
        guard let linked=value(element,kAXLinkedUIElementsAttribute) as? [AXUIElement],linked.count==1 else {return nil}
        return linked.first
    }
    func restoreFilter(_ field:UIControl,query:String,on state:UISnapshot) async throws {
        defer {liveFilter=nil}
        guard liveFilter?.query==query,field.value==query else {throw DesktopProblem.stale}
        try await setFilter(field,to:"",on:state)
    }

    // Some web controls acknowledge AXValue but drop the update. Only an
    // unchanged, background, linked search filter permits a second attempt.
    // A press, a draft, or an observed change is never retried here.
    private func setFilter(_ field:UIControl,to text:String,on initial:UISnapshot) async throws {
        guard let written=liveFilter,let session,session.foreground != pid,
              (field.value=="" && text==written.query) || (field.value==written.query && text=="")
        else {throw DesktopProblem.stale}
        var state=initial
        for attempt in 0...1 {
            try validate(state)
            guard WindowIdentity(initial).matches(state),state.frame==initial.frame,
                  state.linkedFilter(value:field.value)==field else {throw DesktopProblem.stale}
            let current=try target(field,in:state)
            guard CFEqual(written.field,current),let list=linkedElement(current),CFEqual(list,written.list),
                  value(current,kAXValueAttribute) as? String == field.value else {throw DesktopProblem.stale}
            try session.check()
            latest=""
            guard AXUIElementSetAttributeValue(current,kAXValueAttribute as CFString,text as CFString) == .success
            else {throw DesktopProblem.unverified}
            var changed=false
            for ms in [80,160] {
                try await Task.sleep(nanoseconds:UInt64(ms)*1_000_000)
                try session.check()
                guard let observed=value(current,kAXValueAttribute) as? String else {throw DesktopProblem.stale}
                if observed==text {changed=true}
                else if observed != field.value || changed {throw DesktopProblem.stale}
            }
            if changed {return}
            if attempt==0 {state=try await read(menu:[])}
        }
        throw DesktopProblem.unverified
    }
    func submit(_ action:Submission,on state:UISnapshot) async throws {
        try validate(state)
        guard action.valid(in:state) else {throw DesktopProblem.stale}
        let button=try action.button.map {try target($0,in:state)}
        let field=try target(action.field,in:state)
        guard string(field,kAXValueAttribute).clean==action.text.clean else {throw DesktopProblem.stale}
        if action.field.focused,let focus=element(app,kAXFocusedUIElementAttribute),!CFEqual(focus,field) {throw DesktopProblem.stale}
        if let button {try press(button,kAXPressAction,in:state)}
        else if action.purpose == .search && action.field.canConfirm {try press(field,kAXConfirmAction,in:state)}
        else {throw DesktopProblem.unavailable}
    }
}
