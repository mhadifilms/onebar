import Foundation
import AppKit
import ApplicationServices
import Carbon.HIToolbox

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
    // Ephemeral proof of an exact write when a transport supplies only a
    // short preview on readback. Valid for one unchanged snapshot.
    var verifiedInputHash: Int?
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
    /// A single letter in a focused completion field. Some rich editors discard AXValue writes.
    case completionLetter(UIControl,String)
    case key(String)
}

protocol UITransport: AnyObject {
    func read(menu:[String]) async throws -> UISnapshot
    func perform(_ op:DesktopOperation, on state:UISnapshot) async throws
    func selection(_ kind:SelectionReference,from app:DesktopApp) async throws -> SelectionContent
}

extension UITransport {
    // The helper exposes web-area URLs, but a text field's value or an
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
}

enum Desktop {
    static let helper = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/BackgroundComputerUse.app")
    static let helperID = "xyz.dubdub.backgroundcomputeruse"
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
        NSRunningApplication.runningApplications(withBundleIdentifier:app.bundleID).first { !$0.isTerminated }?.processIdentifier
    }
    @MainActor static func needsDirectAccess(_ app:DesktopApp) -> Bool {
        !AXIsProcessTrusted() && NSRunningApplication.runningApplications(withBundleIdentifier:app.bundleID)
            .contains(where:{ !$0.isTerminated && $0.activationPolicy == .accessory })
    }
    static func transport(_ app:DesktopApp,pid:pid_t,allowStart:Bool = true) async throws -> UITransport {
        if AXIsProcessTrusted() { return NativeAccessibility(pid:pid) }
        guard let helper = try await HelperBridge.attach(app:app,pid:pid,allowStart:allowStart) else { throw DesktopProblem.permission }
        return helper
    }
}

/// The direct path uses macOS Accessibility. Handles exist for one snapshot only.
/// Avoid an app-wide keyboard fallback when a specific control cannot be verified.
final class NativeAccessibility: UITransport {
    private let pid: pid_t
    private let app: AXUIElement
    private var handles = [String:AXUIElement]()
    private var latest = ""
    private var verificationField: AXUIElement?
    init(pid:pid_t) {
        self.pid = pid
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

    private func describe(_ e:AXUIElement,id:String,menu:String) -> UIControl? {
        let keys = ["AXRole","AXSubrole","AXTitle","AXDescription","AXValue","AXPlaceholderValue","AXFocused","AXEnabled","AXExpanded","AXURL","AXHidden"]
        var raw:CFArray?
        guard AXUIElementCopyMultipleAttributeValues(e,keys as CFArray,AXCopyMultipleAttributeOptions(rawValue:0),&raw) == .success,
              let values = raw as? [Any], values.count == keys.count,
              let role = values[0] as? String, values[1] as? String != "AXSecureTextField",values[10] as? Bool != true else { return nil }
        let placeholder = values[5] as? String ?? ""
        let desc = values[3] as? String ?? ""
        let val = values[4] as? String ?? ""
        let entry = ["AXTextField","AXTextArea","AXSearchField","AXComboBox"].contains(role)
        var text = (values[2] as? String ?? "").clean
        if text.isEmpty { text = desc.isEmpty ? placeholder : desc }
        if text.isEmpty && role == "AXStaticText" { text = val }
        if text.isEmpty && !entry && role != "AXWebArea" { return nil }
        var names: CFArray?
        _ = AXUIElementCopyActionNames(e,&names)
        let press = (names as? [String] ?? []).contains("AXPress")
        // Only the destination field needs enough characters to verify the
        // longest allowed draft. Keep ordinary discovery previews short.
        let limit = entry && verificationField.map({ CFEqual(e,$0) }) == true ? 4096 : 520
        return UIControl(id:id,role:role,label:String(text.prefix(260)),value:String(val.prefix(limit)),placeholder:placeholder,
                         rect:rect(e),focused:(values[6] as? Bool) == true,enabled:(values[7] as? Bool) != false,editable:entry,
                         pressed:press,expanded:values[8] as? Bool == true,link:values[9] as? URL,menu:menu)
    }

    func read(menu:[String] = []) async throws -> UISnapshot {
        try Task.checkCancellation()
        guard let window = element(app,kAXFocusedWindowAttribute) ?? (value(app,kAXWindowsAttribute) as? [AXUIElement])?.first else { throw DesktopProblem.unavailable }
        let frame = rect(window)
        let focus = element(app,kAXFocusedUIElementAttribute)
        var list = [UIControl](), refs = [String:AXUIElement]()
        var queue = [(window,"",0,ConversationScope.none)]
        if let bar = element(app,kAXMenuBarAttribute) { queue.append((bar,"",0,.none)) }
        var seen = Set<AXUIElement>()
        var cursor = 0
        let begin = Date()
        while cursor < queue.count && cursor < 2600 && -begin.timeIntervalSinceNow < 2.4 {
            try Task.checkCancellation()
            let (e,group,depth,scope) = queue[cursor]; cursor += 1
            guard seen.insert(e).inserted, depth < 40 else { continue }
            let id = String(cursor)
            var node = describe(e,id:id,menu:group)
            node?.scope = scope
            if let focus, CFEqual(focus,e) {node?.focused = true}
            if let node, !group.isEmpty || node.rect.isEmpty || node.rect.intersects(frame) || node.role == "AXMenuBarItem" {
                list.append(node); refs[id] = e
            }
            let kids = value(e,kAXVisibleChildrenAttribute) as? [AXUIElement] ?? value(e,kAXChildrenAttribute) as? [AXUIElement] ?? []
            let submenu = node?.role == "AXMenuBarItem" ? node?.label ?? "" : group
            if let wanted = menu.first, node?.role == "AXMenuBarItem", submenu != wanted { continue }
            let childScope = node.map { scope.children(role:$0.role,label:$0.label,expanded:$0.expanded) } ?? scope
            if kids.count < 12000 { queue += kids.prefix(1200).map { ($0,submenu,depth+1,childScope) } }
        }
        latest = UUID().uuidString
        handles = refs
        return UISnapshot(window:String(CFHash(window)),pid:pid,token:latest,frame:frame,controls:list,label:string(window,kAXTitleAttribute))
    }

    func perform(_ op:DesktopOperation,on state:UISnapshot) async throws {
        try Task.checkCancellation()
        guard state.pid == pid, latest == state.token, let window = element(app,kAXFocusedWindowAttribute),
              String(CFHash(window)) == state.window else { throw DesktopProblem.stale }
        func target(_ node:UIControl) throws -> AXUIElement {
            guard let e = handles[node.id], let fresh = describe(e,id:node.id,menu:node.menu),
                  fresh.enabled,fresh.label == node.label,fresh.role == node.role else { throw DesktopProblem.stale }
            return e
        }
        switch op {
        case .click(let node):
            let e = try target(node)
            guard node.rect.isEmpty || rect(e) == node.rect else {throw DesktopProblem.stale}
            if AXUIElementPerformAction(e,kAXPressAction as CFString) != .success {
                // Some list options have no press action. Recheck both the
                // frame and the hit element (or its exact containing row).
                let row = node.role == "AXRow" && Grounding.conversation(node)?.visible == true
                guard node.role == "AXStaticText" || row, !node.rect.isEmpty, rect(e) == node.rect,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { throw DesktopProblem.unavailable }
                let point = CGPoint(x:node.rect.midX,y:-node.rect.midY)
                var hit: AXUIElement?
                guard AXUIElementCopyElementAtPosition(app,Float(point.x),Float(point.y),&hit) == .success, let hit else {
                    throw DesktopProblem.stale
                }
                if row {
                    var ancestor = hit
                    for _ in 0..<6 where !CFEqual(ancestor,e) {
                        guard !["AXButton","AXLink","AXCheckBox","AXPopUpButton"].contains(string(ancestor,kAXRoleAttribute)),
                              let parent = element(ancestor,kAXParentAttribute) else { throw DesktopProblem.stale }
                        ancestor = parent
                    }
                    guard CFEqual(ancestor,e) else { throw DesktopProblem.stale }
                } else if !CFEqual(hit,e) && string(hit,kAXValueAttribute).norm != node.key { throw DesktopProblem.stale }
                for type in [CGEventType.leftMouseDown,.leftMouseUp] {
                    CGEvent(mouseEventSource:nil,mouseType:type,mouseCursorPosition:point,mouseButton:.left)?.postToPid(pid)
                }
            }
        case .completionLetter(let node,let letter):
            let e = try target(node)
            guard node.role == "AXComboBox", node.focused, letter.has(#"^[a-z]$"#),
                  let fresh = describe(e,id:node.id,menu:""), fresh.value == node.value,
                  let focus = element(app,kAXFocusedUIElementAttribute),CFEqual(focus,e) else { throw DesktopProblem.stale }
            try postText(letter,to:e)
        case .type(let node,let text):
            let e = try target(node)
            guard node.editable, let fresh = describe(e,id:node.id,menu:""), fresh.isBlank else { throw DesktopProblem.occupied }
            verificationField = e
            if element(app,kAXFocusedUIElementAttribute).map({CFEqual($0,e)}) != true {
                _ = AXUIElementSetAttributeValue(e,kAXFocusedAttribute as CFString,kCFBooleanTrue)
            }
            // Live completion controls may acknowledge AXValue and discard it on the next render.
            if node.role == "AXComboBox" || node.label.has(#"\b(search|filter|find)\b"#) ||
                AXUIElementSetAttributeValue(e,kAXValueAttribute as CFString,text as CFString) != .success {
                try postText(text,to:e)
            }
        case .key(let chord):
            let keys: [String:(CGKeyCode,CGEventFlags)] = ["escape":(53,[]),"cmd+k":(40,.maskCommand),"cmd+f":(3,.maskCommand),"down":(125,[])]
            guard let (code,flags) = keys[chord] else { throw DesktopProblem.unavailable }
            for down in [true,false] {
                let k = CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:down)
                k?.flags = flags; k?.postToPid(pid)
            }
        }
        latest = ""
    }

    /// A user's existing global shortcut, only while their configured launcher is
    /// in front and its empty command field has focus. Never issue Return to a launcher.
    func revealHistory(_ chord:String,in state:UISnapshot) throws {
        let letters = Dictionary(uniqueKeysWithValues:zip("abcdefghijklmnopqrstuvwxyz",
            [kVK_ANSI_A,kVK_ANSI_B,kVK_ANSI_C,kVK_ANSI_D,kVK_ANSI_E,kVK_ANSI_F,kVK_ANSI_G,kVK_ANSI_H,kVK_ANSI_I,
             kVK_ANSI_J,kVK_ANSI_K,kVK_ANSI_L,kVK_ANSI_M,kVK_ANSI_N,kVK_ANSI_O,kVK_ANSI_P,kVK_ANSI_Q,kVK_ANSI_R,
             kVK_ANSI_S,kVK_ANSI_T,kVK_ANSI_U,kVK_ANSI_V,kVK_ANSI_W,kVK_ANSI_X,kVK_ANSI_Y,kVK_ANSI_Z]))
        guard AXIsProcessTrusted(),CGPreflightPostEventAccess(),chord.has(#"^⌥[a-z]$"#),
              let letter = chord.lowercased().last,let code = letters[letter],
              latest == state.token,state.pid == pid,let window = element(app,kAXFocusedWindowAttribute),
              String(CFHash(window)) == state.window,NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let input = state.inputs.first(where: { $0.focused && $0.isBlank && $0.label.has(#"\b(search|commands?)\b"#) }),
              let e = handles[input.id], let focus = element(app,kAXFocusedUIElementAttribute),CFEqual(e,focus),
              let fresh = describe(e,id:input.id,menu:""),fresh.isBlank,fresh.focused,
              fresh.label == input.label else {throw DesktopProblem.stale}
        try Task.checkCancellation()
        for down in [true,false] {
            let event = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(code),keyDown:down)
            event?.flags = .maskAlternate
            event?.post(tap:.cghidEventTap)
        }
        latest = ""
    }

    private func postText(_ text:String,to elementRef:AXUIElement) throws {
        // Split on scalar boundaries so event payloads never split a supplementary character.
        var buffer = [UInt16]()
        func flush() throws {
            guard !buffer.isEmpty else { return }
            try Task.checkCancellation()
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  let focus = element(app,kAXFocusedUIElementAttribute),CFEqual(focus,elementRef),
                  let down = CGEvent(keyboardEventSource:nil,virtualKey:0,keyDown:true),
                  let up = CGEvent(keyboardEventSource:nil,virtualKey:0,keyDown:false) else { throw DesktopProblem.stale }
            down.flags = []; up.flags = []
            down.keyboardSetUnicodeString(stringLength:buffer.count,unicodeString:buffer)
            down.postToPid(pid); up.postToPid(pid)
            buffer.removeAll(keepingCapacity:true)
        }
        for scalar in text.unicodeScalars {
            if buffer.count >= 17 {try flush()}
            buffer.append(contentsOf:scalar.utf16)
        }
        try flush()
    }
}
