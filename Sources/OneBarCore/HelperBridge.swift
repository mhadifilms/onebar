import AppKit
import Foundation

/// Adapter for the existing, user-authorized BackgroundComputerUse runtime. No application-specific services.
final class HelperBridge: UITransport {
    private let base:URL
    private let app:DesktopApp
    private let pid:pid_t
    private var windowID:String?
    private var latest:String?
    private var verifiedWrite:(token:String,node:UIControl,hash:Int)?
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 8
        return URLSession(configuration:config, delegate:LocalRedirectGuard(), delegateQueue:nil)
    }()
    private init(_ base:URL,app:DesktopApp,pid:pid_t) { self.base = base; self.app = app; self.pid = pid }

    private static func runtimeURL() -> URL? {
        let fm = FileManager.default
        let path = fm.temporaryDirectory.appendingPathComponent("background-computer-use/runtime-manifest.json")
        guard let a = try? fm.attributesOfItem(atPath:path.path),
              a[.type] as? FileAttributeType == .typeRegular, (a[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              ((a[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o022 == 0,
              let data = try? Data(contentsOf:path), let manifest = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              let value = manifest["baseURL"] as? String,let u = URL(string:value),u.scheme == "http",u.host == "127.0.0.1",
              let port = u.port,(1024...65535).contains(port),u.absoluteString == "http://127.0.0.1:\(port)" else { return nil }
        return u
    }
    private struct Bootstrap:Decodable { struct Instructions:Decodable { let ready:Bool }; let instructions:Instructions }
    private struct Window:Decodable {
        let windowID:String, pid:Int32
        let isOnScreen:Bool?, isMain:Bool?,isFocused:Bool?,isMinimized:Bool?
        let bundleID:String?
        let title:String?
        let frameAppKit:Box?
    }
    private struct WindowList:Decodable { let windows:[Window] }
    private struct Box:Decodable {
        let x:Double,y:Double,width:Double,height:Double
        var rect:CGRect { CGRect(x:x,y:y,width:width,height:height) }
    }
    private struct Node:Decodable {
        struct Traits:Decodable { var isTextEntry:Bool?, supportsPress:Bool? }
        struct Value:Decodable { var preview:String?, length:Int?, truncated:Bool? }
        let index:Int?, parentIndex:Int?
        let displayIndex:Int?, nodeID:String?,rawRole:String?,rawSubrole:String?,title:String?,description:String?
        let flags:[String]?,frameAppKit:Box?,value:Value?,interactionTraits:Traits?,url:String?
        var isField:Bool {
            ["AXTextArea","AXTextField","AXComboBox","AXSearchField"].contains(rawRole ?? "") || interactionTraits?.isTextEntry == true
        }
        var label:String {
            HelperBridge.accessibleLabel(description,title:title,fieldValue:isField ? value?.preview : nil)
        }
        func control(in window:CGRect,focusID:String?) -> UIControl? {
            guard let role = rawRole, let nodeID, role != "AXSecureTextField",rawSubrole != "AXSecureTextField" else { return nil }
            let f = flags ?? []
            let frame = frameAppKit?.rect ?? .zero
            let field = isField
            let text = value?.preview?.replacingOccurrences(of:"\\n",with:"\n").clean ?? ""
            let label = role == "AXStaticText" && (title?.clean ?? "").isEmpty && !text.isEmpty ? text : self.label
            if f.contains("hidden") || (label.isEmpty && !field && role != "AXWebArea") { return nil }
            if !frame.isEmpty && !window.isEmpty && !window.intersects(frame) && !role.contains("Menu") { return nil }
            let href = url.flatMap(URL.init(string:)) ?? (role == "AXLink" ? URL(string:text) : nil)
            return UIControl(id:nodeID,role:role,label:String(label.prefix(300)),
                             value:value?.truncated == true ? text + "…" : text,
                             rect:frame,focused:f.contains("focused") || nodeID == focusID,enabled:!f.contains("disabled"),
                             editable:field,pressed:interactionTraits?.supportsPress == true,expanded:f.contains("expanded"),
                             link:href?.isWeb == true ? href : nil)
        }
    }
    static func accessibleLabel(_ description:String?,title:String? = nil,fieldValue:String? = nil) -> String {
        let desc = description?.clean ?? ""
        // Some text fields echo the user's input into their projected title.
        // Keep using the stable description after entering a filter or draft.
        if let title,!title.clean.isEmpty,title.clean != fieldValue?.clean {return title.clean}
        if desc.hasPrefix("Value:") {return ""}
        // The runtime decorates AXDescription, while the native driver
        // sees the underlying label. Never strip a real control title.
        if desc.hasPrefix("Description: ") {return String(desc.dropFirst("Description: ".count)).clean}
        return desc
    }
    private struct State:Decodable {
        struct Tree:Decodable { let nodes:[Node] }
        struct Focus:Decodable { let nodeID:String? }
        let tree:Tree, window:Window, stateToken:String
        let focusedElement:Focus?
    }
    // Decoded only after the user asks for a preview. Ordinary discovery
    // never treats a field value, the title, or a page link as selected text.
    struct SelectionWindow:Decodable {
        private struct Summary:Decodable {
            let focusedNodeID:String?
            let selectedNodeIDs:[String]?
            let selectedText:String?
            let selectedTextSource:String?
        }
        private let tree:State.Tree, window:Window
        private let selectionSummary:Summary?

        func content(_ kind:SelectionReference,from source:DesktopApp,pid:pid_t,windowID:String) throws -> SelectionContent {
            guard window.pid == pid,window.windowID == windowID,window.bundleID == source.bundleID else {throw DesktopProblem.stale}
            guard ClipSafety.excluded([],source:source.name) == false else {throw SelectionContent.protected}
            let nodes = tree.nodes
            func unique(_ id:String) throws -> Node {
                let matching = nodes.filter {$0.nodeID == id}
                guard matching.count == 1,let node = matching.first else {throw DesktopProblem.stale}
                return node
            }
            func check(_ node:Node) throws {
                var current = node
                for _ in 0..<64 {
                    guard let role = current.rawRole,role != "AXSecureTextField",current.rawSubrole != "AXSecureTextField",
                          !(current.flags ?? []).contains(where:{["hidden","secure","protected"].contains($0.lowercased())}) else {
                        throw SelectionContent.protected
                    }
                    guard let index = current.parentIndex else {return}
                    guard let parent = nodes.first(where:{$0.index == index}) else {throw DesktopProblem.stale}
                    current = parent
                }
                throw DesktopProblem.stale
            }
            if let id = selectionSummary?.focusedNodeID {try check(unique(id))}
            if kind != .file,let text = selectionSummary?.selectedText,!text.clean.isEmpty,
               kind != .link || text.clean.has(#"^https?://"#) {
                guard selectionSummary?.focusedNodeID != nil,let sourceKind = selectionSummary?.selectedTextSource,
                      !sourceKind.isEmpty,!sourceKind.has(#"preview|truncat|placeholder|^value$"#) else {throw SelectionContent.unavailable}
                // The local runtime caps the summary at 900 characters and
                // supplies no truncation flag. Never pass that boundary on.
                guard text.count < 900 else {throw OnebarError("Select fewer than 900 characters when using the local helper.")}
                return try SelectionContent.checked(text,origin:source.name)
            }
            if kind == .file || kind == .automatic,let ids = selectionSummary?.selectedNodeIDs,!ids.isEmpty {
                guard ids.count == 1 else {throw OnebarError("Select a single item to include.")}
                let row = try unique(ids[0])
                try check(row)
                var files = Set<URL>(), queue = [row], cursor = 0
                while cursor < queue.count {
                    guard queue.count <= 32 else {throw SelectionContent.unavailable}
                    let node = queue[cursor];cursor += 1
                    try check(node)
                    if let raw = node.url,let url = URL(string:raw),url.isFileURL {files.insert(url)}
                    if let index = node.index {queue += nodes.filter {$0.parentIndex == index}}
                }
                guard files.count <= 1 else {throw OnebarError("Select a single file to include.")}
                if let file = files.first {return try SelectionContent.file(file,origin:source.name)}
            }
            if source.isBrowser,kind == .link || kind == .automatic {
                let areas = nodes.filter { $0.rawRole == "AXWebArea" && $0.frameAppKit?.rect.isEmpty == false &&
                    $0.flags?.contains("hidden") != true && $0.flags?.contains("disabled") != true }
                let pages = Set(areas.compactMap { $0.url.flatMap(URL.init(string:)) }.filter(\.isWeb))
                guard pages.count == 1,let page = pages.first else {throw SelectionContent.unavailable}
                return try SelectionContent.checked(page.absoluteString,kind:.link,origin:source.name)
            }
            throw SelectionContent.unavailable
        }
    }

    func selection(_ kind:SelectionReference,from source:DesktopApp) async throws -> SelectionContent {
        guard source.bundleID == app.bundleID else {throw DesktopProblem.stale}
        func currentWindow() async throws -> String {
            let list:WindowList = try await request("list_windows",["app":app.bundleID])
            let focused = list.windows.filter { $0.pid == pid && $0.bundleID == app.bundleID &&
                $0.isFocused == true && $0.isMinimized != true }
            guard focused.count == 1,let id = focused.first?.windowID else {throw SelectionContent.unavailable}
            return id
        }
        let id = try await currentWindow()
        let result:SelectionWindow = try await request("get_window_state",["window":id,"imageMode":"omit",
                                                                          "maxNodes":2400,"includeMenuBar":false])
        guard try await currentWindow() == id else {throw DesktopProblem.stale}
        return try result.content(kind,from:source,pid:pid,windowID:id)
    }
    struct Ack:Decodable {
        struct Verification:Decodable {
            let exactValueMatch:Bool?,exactValueMatchSource:String?,afterFocusedNodeID:String?,afterTargetFocused:Bool?
        }
        let ok:Bool,dispatchSucceeded:Bool?,finalRoute:String?,fallbackReason:String?
        let preStateToken:String?,postStateToken:String?,verification:Verification?
        func verifiedToken(before:String,node:String) -> String? {
            guard ok,dispatchSucceeded == true,preStateToken == before,let postStateToken,!postStateToken.isEmpty,
                  let verification,verification.exactValueMatch == true,verification.exactValueMatchSource == "refreshed_live_element",
                  verification.afterTargetFocused == true,verification.afterFocusedNodeID == node else {return nil}
            return postStateToken
        }
    }
    private func request<T:Decodable>(_ path:String,_ body:[String:Any]? = nil) async throws -> T {
        try Task.checkCancellation()
        var req = URLRequest(url:base.appendingPathComponent("v1/"+path))
        if let body {
            req.httpMethod = "POST"
            req.setValue("application/json",forHTTPHeaderField:"Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject:body)
        }
        let (bytes,response) = try await Self.session.data(for:req)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse, response.statusCode == 200,bytes.count < 32_000_000 else {
            if path == "get_window_state" || path == "list_windows" { throw DesktopProblem.unavailable }
            throw DesktopProblem.stale
        }
        do { return try JSONDecoder().decode(T.self,from:bytes) }
        catch {
            #if DEBUG
            print("Unexpected helper response for \(path)")
            #endif
            throw DesktopProblem.unverified
        }
    }
    @MainActor static func attach(app:DesktopApp,pid:pid_t,allowStart:Bool,defaults:UserDefaults = .standard) async throws -> HelperBridge? {
        guard defaults.bool(forKey:"allowHelper") else { return nil }
        let helper = Desktop.helper.resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath:helper.path),
              Bundle(url:helper)?.bundleIdentifier == Desktop.helperID else { return nil }
        func running() -> Bool {
            NSRunningApplication.runningApplications(withBundleIdentifier:Desktop.helperID).contains {
                $0.bundleURL?.resolvingSymlinksInPath().path == helper.path && !$0.isTerminated
            }
        }
        if !running() {
            guard allowStart else { return nil }
            let options = NSWorkspace.OpenConfiguration()
            options.activates = false; options.addsToRecentItems = false
            _ = try await NSWorkspace.shared.openApplication(at:helper,configuration:options)
        }
        for _ in 0..<(allowStart ? 12 : 1) {
            if running(), let url = Self.runtimeURL() {
                let peer = HelperBridge(url,app:app,pid:pid)
                if let data:Bootstrap = try? await peer.request("bootstrap") { return data.instructions.ready ? peer : nil }
            }
            try await Task.sleep(nanoseconds:120_000_000)
        }
        return nil
    }
    func read(menu:[String] = []) async throws -> UISnapshot {
        if windowID == nil {
            let response:WindowList = try await request("list_windows",["app":app.bundleID])
            let candidates = response.windows.filter { $0.pid == pid && $0.isMinimized != true && $0.bundleID == app.bundleID }
            windowID = (candidates.first { $0.isFocused == true } ?? candidates.first { $0.isMain == true }
                        ?? candidates.first { $0.isOnScreen == true } ?? candidates.first)?.windowID
        }
        guard let windowID else { throw DesktopProblem.unavailable }
        var body:[String:Any] = ["window":windowID,"imageMode":"omit","maxNodes":2400,"includeMenuBar":true]
        if !menu.isEmpty { body["menuPath"] = menu }
        let state:State
        do { state = try await request("get_window_state",body) }
        catch { self.windowID = nil; throw error }
        guard state.window.pid == pid,state.window.windowID == windowID,state.window.bundleID == app.bundleID else { throw DesktopProblem.stale }
        latest = state.stateToken
        if verifiedWrite?.token != state.stateToken {verifiedWrite = nil}
        let frame = state.window.frameAppKit?.rect ?? .zero
        var scopes = [Int:ConversationScope]()
        let controls = state.tree.nodes.compactMap { raw -> UIControl? in
            let scope = raw.parentIndex.flatMap { scopes[$0] } ?? .none
            if let index = raw.index, raw.flags?.contains("hidden") != true {
                scopes[index] = scope.children(role:raw.rawRole ?? "",label:raw.label,
                                               expanded:raw.flags?.contains("expanded") == true)
            }
            guard var control = raw.control(in:frame,focusID:state.focusedElement?.nodeID) else {return nil}
            control.scope = scope
            if let proof = verifiedWrite,raw.value?.truncated == true,control.editable,control.focused,
               control.id == proof.node.id,control.role == proof.node.role,control.label == proof.node.label,
               control.rect == proof.node.rect {
                control.verifiedInputHash = proof.hash
            }
            if control.role == "AXMenuItem" { control.menu = menu.first ?? "" }
            return control
        }
        return UISnapshot(window:windowID,pid:pid,token:state.stateToken,frame:frame,controls:controls,
                          label:state.window.title ?? "")
    }
    func perform(_ op:DesktopOperation,on state:UISnapshot) async throws {
        try await dispatch(op,on:state,canRefresh:true)
    }
    private func dispatch(_ op:DesktopOperation,on state:UISnapshot,canRefresh:Bool) async throws {
        guard latest == state.token, state.pid == pid,state.window == windowID else { throw DesktopProblem.stale }
        var body:[String:Any] = ["window":state.window,"stateToken":state.token,"imageMode":"omit","maxNodes":2400,"includeMenuBar":true]
        body["cursor"] = ["id":"onebar","name":"onebar","color":"#168AC6"]
        let action:String
        switch op {
        case .click(let node):
            guard node.enabled, state.controls.contains(node) else { throw DesktopProblem.stale }
            if node.role == "AXMenuItem" {
                // A menu belongs to the application, outside the window's coordinate space.
                // The runtime's exact menu-path activation presses each component, including
                // the leaf. Do this once and only for a just-confirmed unique menu item.
                guard !node.menu.isEmpty,Grounding.canOffer(node),
                      state.controls.filter({ $0.role == node.role && $0.menu == node.menu && $0.key == node.key }).count == 1,
                      await MainActor.run(body:{ NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }) else {throw DesktopProblem.stale}
                latest = nil
                _ = try await read(menu:[node.menu,node.label])
                return
            }
            body["target"] = ["kind":"node_id","value":node.id]
            action = "click"
        case .type(let node,let text):
            guard node.enabled, node.editable, node.isBlank, state.controls.contains(node) else { throw DesktopProblem.occupied }
            body["target"] = ["kind":"node_id","value":node.id]
            body["text"] = text; body["focusAssistMode"] = "focus"
            action = "type_text"
        case .completionLetter(let node,let letter):
            guard node.enabled, node.focused, node.editable, node.role == "AXComboBox",
                  state.controls.contains(node), letter.has(#"^[a-z]$"#) else { throw DesktopProblem.stale }
            body["key"] = letter
            action = "press_key"
        case .key(let chord):
            guard ["escape","cmd+k","cmd+f","down"].contains(chord) else { throw DesktopProblem.unavailable }
            body["key"] = chord; action = "press_key"
        }
        latest = nil;verifiedWrite = nil
        let ack:Ack = try await request(action,body)
        // A stale-coordinate rejection is guaranteed pre-dispatch. Only that case
        // may refresh a click, and only if its live target is still identical.
        if canRefresh, case .click(let original) = op, ack.finalRoute == "rejected", ack.fallbackReason == "stale_coordinate_guard" {
            let current = try await read()
            guard state.window == current.window, let fresh = current.controls.first(where: { $0.id == original.id }),
                  fresh.role == original.role, fresh.label == original.label, fresh.rect == original.rect, fresh.enabled else { throw DesktopProblem.stale }
            return try await dispatch(.click(fresh),on:current,canRefresh:false)
        }
        // The helper can report a caret mismatch after confirmed dispatch.
        // Never type twice. The caller independently verifies the new value.
        if case .type(let field,let text) = op, ack.dispatchSucceeded == true {
            // A dispatch or caret match alone says nothing about the value.
            // Bind the runtime's full-value comparison to a fresh read of the
            // same focused field. Never substitute the requested text for AX.
            if let token = ack.verifiedToken(before:state.token,node:field.id) {
                verifiedWrite = (token,field,text.hashValue)
            }
            return
        }
        guard ack.ok && ack.dispatchSucceeded != false else { throw DesktopProblem.unverified }
    }
}
