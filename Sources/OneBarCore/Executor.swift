import AppKit
import Foundation

struct RankedControl {
    var node: UIControl
    var score: Int
    var model: Float
}

struct ConversationMatch: Sendable {
    let target: String
    let node: UIControl
    var channel: Bool { target.hasPrefix("#") }
    var visible: Bool { node.rect.width >= 10 && node.rect.height >= 10 }
    var key: String { target.folded.replacing(#"^@"#) }
}

enum Grounding {
    // A sidebar row's accessibility label can include a topic, status or
    // last-message preview. Only its name participates in conversation search.
    static func conversation(_ n:UIControl) -> ConversationMatch? {
        guard n.scope != .none, n.enabled, !n.editable, !n.expanded,
              ["AXRow","AXCell","AXOption","AXLink","AXButton"].contains(n.role) else {return nil}
        let name = n.label.components(separatedBy:" (").first?.clean ?? ""
        guard !name.isEmpty, name.count <= 64, !Privacy.sensitive(name),
              !name.has(#"^(?:add|new|create|invite|join|leave|browse|start|send|compose|delete|remove|search|edit|show|manage|hide|open|more)\b\s|^(?:everyone|here|channel|channels|direct messages|contacts|members|starred|threads|drafts|apps|settings|people)$"#),
              !n.label.has(#"\((?:group|external|not a member|invited|archived)\b|,\s*(?:external|not a member|archived)\b"#)
        else {return nil}
        if n.role == "AXButton" || n.role == "AXLink" || n.pressed {
            var action = n
            action.scope = .none; action.label = name
            guard canOffer(action) else {return nil}
        }
        let channel:Bool
        if name.hasPrefix("#") { guard n.scope != .people else {return nil}; channel = true }
        else if name.hasPrefix("@") { guard n.scope != .channels else {return nil}; channel = false }
        else if n.scope == .channels { channel = true }
        else if n.scope == .people { channel = false }
        else if n.label.has(#"\((?:online|offline|active|away|busy|do not disturb|direct message)\b"#) { channel = false }
        else if n.scope == .section && (name.contains("-") || name.contains("_") || n.label.has(#"\((?:private|public|channel)\b"#)) { channel = true }
        else {return nil}
        if channel {
            guard name.has(#"^#?[\p{L}\p{N}][\p{L}\p{N}_.-]*$"#) else {return nil}
        } else {
            guard name.has(#"^@?[\p{L}\p{N}][\p{L}\p{M}\p{N}.'’_-]*(?: [\p{L}\p{M}\p{N}.'’_-]+){0,4}$"#),
                  !name.has(#"\band \d+ other"#) else {return nil}
        }
        return ConversationMatch(target:channel && !name.hasPrefix("#") ? "#"+name : name,node:n)
    }

    static func conversations(_ focus:String, in state:UISnapshot, peopleOnly:Bool = false) -> [ConversationMatch] {
        let query = focus.folded.replacing(#"^[@#]"#)
        let matches = state.controls.compactMap(conversation).filter { match in
            if (peopleOnly || focus.hasPrefix("@")) && match.channel {return false}
            if focus.hasPrefix("#") && !match.channel {return false}
            let name = match.key.replacing(#"^#"#)
            return query.isEmpty || name.hasPrefix(query) || name.contains(" "+query)
        }
        // A shared display name is insufficient to pick a destination.
        let counts = Dictionary(grouping:matches,by:\.key)
        return matches.filter { counts[$0.key]?.count == 1 }.sorted { a,b in
            let aa = a.key.replacing(#"^#"#), bb = b.key.replacing(#"^#"#)
            if (aa == query) != (bb == query) {return aa == query}
            if a.visible != b.visible {return a.visible}
            if aa.hasPrefix(query) != bb.hasPrefix(query) {return aa.hasPrefix(query)}
            return false
        }
    }

    static func transferable(_ text:String) -> Bool {
        !text.clean.isEmpty && text.utf8.count <= 4000 &&
        text.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) && $0.value != 0x2028 && $0.value != 0x2029 }
    }
    // Apply the same exclusions to the requested action, every ancestor
    // menu, and the control itself. A blocked action cannot fall through to
    // a similarly named button or to a generic search.
    private static let restrictedActions=try! NSRegularExpression(pattern:#"^https?://|@.*\.|\b(clear|delete|erase|pay|transfer|send|submit|quit|terminate|publish|post|share|invite|call|remove|move to trash|empty trash|purchase|buy|log out|sign out|install|uninstall|agree|allow|disconnect|stop|cancel|overwrite|format|discard|confirm|save|accept|download|execute|run|scripts?|macros?|automations?|shell|terminal|evaluate|debug|deploy|push|commit|checkout|sign in|log in|block|revoke|permanently|purge|destroy|drop database|grant|authorize|permissions|restore|revert|flatten|wipe|hide|close|force|reset|unlock|approve|create account|unsubscribe|subscribe|disable|enable|restart|shut down|export|record|start huddle|leave|merge|upload|trash|forward|reply|paste|open link|unfollow|follow|report|flag|mute|unmute|connect|join|archive|request|new account|order now|check out|withdraw|sync now)\b"#,options:.caseInsensitive)
    static func restricted(_ phrase:String) -> Bool {
        restrictedActions.firstMatch(in:phrase,range:NSRange(phrase.startIndex...,in:phrase)) != nil
    }
    static func canOffer(_ n: UIControl) -> Bool {
        guard n.pressed,(n.menu.isEmpty || !restricted(n.menu)),
              n.scope == .none, !n.submenu, !n.truncated, n.form.task == nil, n.form.search == nil, n.form.results == nil, n.form.suggestions == nil, n.actionable, !n.label.isEmpty, n.label.count < 90, n.role != "AXMenuBarItem",
              !n.editable, !Privacy.sensitive(n.label), !restricted(n.label)
        else { return false }
        return true
    }

    static func rank(_ prompt:String, from nodes:[UIControl], frame:CGRect, maximum:Int = 6) -> [RankedControl] {
        guard !restricted(prompt) else {return []}
        let term = prompt.norm
        let words = term.words.filter { !["open","click","press","select","the","a","button","menu"].contains($0) }
        if term.isEmpty {
            var seen = Set<String>()
            return Array(nodes.filter { seen.insert($0.menu+"|"+$0.key).inserted }.prefix(maximum)).map { RankedControl(node:$0,score:20,model:0) }
        }
        var pool = [(Int,UIControl,Int)]()
        // A request can refer to an action in the already selected tab.
        // Prefer the verb to the tab name, but keep both in the review list.
        let verb = words.first ?? ""
        let selectedContext = words.count > 1 && ["start","play","pause"].contains(verb) &&
            nodes.contains { $0.enabled && $0.role=="AXRadioButton" && $0.value=="1" &&
                             $0.key==words.dropFirst().joined(separator:" ") }
        let alternatives:[String:[String]] = [
            "play on repeat":["loop","loop playback","repeat"], "repeat playback":["loop","loop playback"],
            "preferences":["settings"], "settings":["preferences"], "full screen":["enter full screen"],
            "fit to screen":["zoom to fit","fit in window","fit to window"],
            "center text":["align center","center align"],
            "center the text":["align center","center align"],
            "align text left":["align left","left align"],"align text right":["align right","right align"],
            "rotate photo":["rotate"],"rotate image":["rotate"],
            "zoom to fit":["fit to window","fit to screen","fit in window"]
        ]
        for (i,node) in nodes.enumerated() where node.enabled {
            let key = node.key
            guard !key.isEmpty else { continue }
            var score = 0
            if !node.menu.isEmpty && term.hasSuffix(" "+key) &&
                (" "+node.menu.norm+" "+key).hasSuffix(" "+term) { score = 120 }
            else if key == term { score = 115 }
            else if key.hasPrefix(term) { score = 90 }
            else if node.checked != nil && term=="toggle "+key {score=114}
            else if alternatives[term]?.contains(key)==true {score=114}
            else if key.contains(term) { score = 75 }
            else if selectedContext && key==verb && node.role=="AXButton" {score=78}
            else if !words.isEmpty {
                let hits = words.filter { key.contains($0) }.count
                score = hits*60/words.count
                if hits == 0,words.count==1,let word=words.first,(4...28).contains(word.count),
                   key.split(separator:" ").contains(where:{ (part:Substring) in
                       part.first == word.first && abs(part.count-word.count)<=1 && String(part).edits(to:word,limit:1)<=1
                   }) {
                    score=56
                }
                if score == 0 && term.count > 3 && abs(key.utf8.count - term.utf8.count) < 3 && key.edits(to:term) <= 2 { score = 54 }
            }
            pool.append((i,node,score))
        }
        // Exact controls never need inference. Preserve ties for the user,
        // including equal leaf names under different menu paths.
        let threshold=pool.contains(where:{$0.2>=115}) ? 115 : 114
        let exact=pool.filter{$0.2 >= threshold}
        if !exact.isEmpty {
            return exact.sorted{$0.2>$1.2}.prefix(maximum).map{RankedControl(node:$0.1,score:$0.2,model:0)}
        }
        pool.sort { a,b in a.2 == b.2 ? a.0 < b.0 : a.2 > b.2 }
        let shortlist = Array(pool.prefix(48))
        guard !shortlist.isEmpty else { return [] }
        let model = Pointer.shared?.predict("Click " + prompt,items:shortlist.map { $0.1.item(in:frame) })
        let vector = Potion.shared?.encode(term) ?? []
        var output = [(Int,RankedControl)]()
        for (index,row) in shortlist.enumerated() {
            let logit = model?.click.indices.contains(index) == true ? model!.click[index] : 0
            let similarity = Weights.dot(vector,Potion.shared?.encode(row.1.label) ?? [])
            let score = row.2 + Int(max(0,similarity)*18) + Int(max(-5,min(9,logit/2)))
            output.append((row.0,RankedControl(node:row.1,score:score,model:logit)))
        }
        let sorted = output.sorted { a,b in a.1.score == b.1.score ? a.0 < b.0 : a.1.score > b.1.score }
        return Array(sorted.prefix(maximum).map(\.1))
    }
    static func match(_ patterns:[String], in state:UISnapshot, accept:(UIControl)->Bool) -> UIControl? {
        let pool = state.controls.filter { $0.enabled && accept($0) }
        for pattern in patterns {
            let options = pool.filter { $0.label.has(pattern) }
            if options.count == 1 { return options[0] }
            if options.count > 1 { return nil }
        }
        return nil
    }
}

/// An ephemeral description, never an AX handle. Only a fresh observation in
/// the same window may turn this back into a click target.
struct DirectoryChoice: Equatable, Sendable {
    let bundleID: String
    let pid: pid_t
    let window: String
    let windowTitleHash: Int
    let fieldLabel: String
    let fieldRole: String
    let fieldRect: CGRect
    let filter: String
    let query: String
    let target: String
    let role: String
    let rect: CGRect
    let identity: Int
}

enum Execution {
    case prepared(String)
    case opened
    case handoff(String, String?)
    case choose([UIControl],String)
    case directory([DirectoryChoice])
    case matches([AppHit],String)
    case count(Int,String)
    case files([FileHit],String)
    case contactSheet(ContactSheet)
}

/// Shared verb-level recipes. No bundle identifiers, private URL schemes, or vendor APIs.
/// Each step observes the current window and verifies it before continuing.
final class Executor {
    let app: DesktopApp
    let driver: UITransport
    let expectedPID:pid_t
    private let session:RunningTarget?
    private var window:String?
    init(app:DesktopApp,driver:UITransport,pid:pid_t,session:RunningTarget? = nil) {
        self.app=app;self.driver=driver;expectedPID=pid;self.session=session
    }

    static func connect(_ app:DesktopApp) async throws -> Executor {
        let target=try await RunningTarget(app)
        let driver=try await Desktop.transport(app,pid:target.pid,session:target)
        let executor=Executor(app:app,driver:driver,pid:target.pid,session:target)
        let state=try await driver.read(menu:[])
        try executor.bind(state)
        return executor
    }
    private func bind(_ state:UISnapshot) throws {
        try Task.checkCancellation()
        try session?.check()
        guard state.pid==expectedPID,!state.window.isEmpty,window == nil || window==state.window else {throw DesktopProblem.stale}
        window=state.window
    }
    private func check() async throws {
        try Task.checkCancellation()
        try session?.check()
    }
    func observe(attempts: Int = 4, waitFor: ((UISnapshot)->Bool)? = nil) async throws -> UISnapshot {
        var seen:UISnapshot?
        var failure:Error = DesktopProblem.unavailable
        for i in 0..<attempts {
            if i > 0 { try await Task.sleep(nanoseconds: UInt64(min(i*95,360)) * 1_000_000) }
            try Task.checkCancellation()
            do {
                let frame = try await driver.read(menu:[])
                try bind(frame)
                seen = frame
                if waitFor?(frame) ?? !frame.controls.isEmpty { return frame }
            } catch let e as OnebarError where e == DesktopProblem.stale || e == DesktopProblem.focusChanged {throw e}
            catch { failure = error }
        }
        try Task.checkCancellation()
        if let seen { return seen }
        throw failure
    }
    private func advance(_ op:DesktopOperation, _ state:UISnapshot, until:((UISnapshot)->Bool)? = nil) async throws -> UISnapshot {
        try await check()
        try bind(state)
        try await driver.perform(op,on:state)
        try await Task.sleep(nanoseconds:100_000_000)
        try await check()
        return try await observe(attempts:4,waitFor:until)
    }
    static func primary(_ state:UISnapshot, _ patterns:[String]) -> UIControl? {
        Grounding.match(patterns,in:state) { Grounding.canOffer($0) && ["AXButton","AXLink","AXMenuItem","AXRadioButton","AXPopUpButton","AXTab","AXGroup"].contains($0.role) }
    }
    static func editor(_ state:UISnapshot,_ patterns:[String],allowSole:Bool = false) -> UIControl? {
        let candidates = state.inputs.filter { !$0.label.has(#"(?i)(password|passcode|command line|terminal|security code|credit card|script|authentication|address bar|search or enter address)"#) }
        for p in patterns {
            let fits = candidates.filter { $0.label.has(p) }
            if let focused = fits.first(where:\.focused) { return focused }
            if fits.count == 1 { return fits[0] }
        }
        let focused = candidates.filter { $0.focused && !$0.label.has(#"(?i)search|filter|find"#) }
        if allowSole && focused.count == 1 { return focused[0] }
        let plausible = candidates.filter { !$0.label.has(#"\b(?:search|find|filter|to|name of recipient)\b"#) }
        return allowSole && plausible.count == 1 ? plausible[0] : nil
    }

    func run(_ request:UIRequest,confirmedTask:Bool = false,visibleOnly:Bool = false) async throws -> Execution {
        if visibleOnly {
            guard case .search(let term)=request,Grounding.transferable(term),!Privacy.sensitive(term) else {throw DesktopProblem.unavailable}
            let window=try await observe(attempts:1)
            let rows=AppHit.visible(term,in:window,resultsOnly:false)
            guard !rows.isEmpty else {return .handoff("No readable matches in \(app.name)’s current window.",nil)}
            return .matches(rows,"\(app.name) · Current window only")
        }
        let first = try await observe(attempts:7) { s in
            // A real document window can have only a menu bar. Don't wait
            // for a toolbar to appear before looking in the app's menus.
            switch request {
            case .inspect,.choose: return s.controls.contains { $0.actionable || $0.role=="AXMenuBarItem" }
            default: break
            }
            if case .search = request {return !s.controls.isEmpty}
            if case .browse = request {return !s.controls.isEmpty}
            return s.controls.contains { $0.actionable && $0.role != "AXMenuBarItem" }
        }
        try await check()
        switch request {
        case .inspect,.choose:
            let query:String
            if case .choose(let name) = request { query = name } else { query = "" }
            let backgroundWeb = !driver.canUseSearchMenu && first.controls.contains { $0.role=="AXWebArea" }
            if let key=MenuEquivalent(query) {
                guard !backgroundWeb else {return .handoff("This shortcut can bring \(app.name) forward. Try a visible control.",nil)}
                let menus=try await driver.read(menu:["*"])
                try bind(menus)
                guard WindowIdentity(first).matches(menus),first.frame==menus.frame,var leaf=menus.menuItem(key) else {
                    return .handoff("No single available menu command for \(key.display) in \(app.name).",nil)
                }
                leaf.origin=WindowIdentity(menus)
                leaf.matchedKey=true
                return .choose([leaf],query)
            }
            guard !MenuEquivalent.looksLike(query) else {return .handoff("Use a named menu action or a Command shortcut.",nil)}
            guard !Grounding.restricted(query) else {return .handoff("Review this action directly in the app.",nil)}
            var choices = first.controls.filter{ first.containsVisible($0) && Grounding.canOffer($0) }
            // Empty queries are filtered in the panel. Keep the entire
            // bounded accessibility snapshot, including later submenus.
            let limit=query.isEmpty ? Int.max : 12
            var ranks = Grounding.rank(query,from:choices,frame:first.frame,maximum:limit)
            // Enumerate existing AX menu descendants without displaying a menu.
            if !backgroundWeb, (ranks.first?.score ?? 0)<110,
               let menus=try? await driver.read(menu:["*"]) {
                try bind(menus)
                guard WindowIdentity(first).matches(menus),first.frame==menus.frame else {throw DesktopProblem.stale}
                let leaves=menus.controls.filter { $0.role == "AXMenuItem" && !$0.menu.isEmpty && Grounding.canOffer($0) }
                // Give frequently used document controls priority over
                // general app and window commands when browsing.
                if query.isEmpty {
                    let priority=Set(["View","Tools","Playback","Edit","Insert","Arrange","Image","Layer",
                                      "Video","Audio","Controls","Modify","Clip","Sequence","Timeline"])
                    let groups=Dictionary(grouping:leaves) { priority.contains($0.menu.components(separatedBy:" › ")[0]) }
                    choices += groups[true] ?? []
                    choices += groups[false] ?? []
                } else {choices += leaves}
                ranks=Grounding.rank(query,from:choices,frame:first.frame,maximum:limit)
            }
            var seen=Set<String>()
            let options=ranks.filter { (query.isEmpty || $0.score>24) && seen.insert($0.node.menu+"|"+$0.node.key).inserted }.map { row in
                var node=row.node
                node.origin=WindowIdentity(first)
                return node
            }
            guard !options.isEmpty else { return .handoff("No matching controls in \(app.name).", nil) }
            return .choose(options,query)
        case .message(let person,let body): return try await message(person,body:body,start:first)
        case .ask(let feature,let prompt): return try await ask(prompt,feature:feature,start:first)
        case .add(let kind,let text):
            if confirmedTask && kind == "task" {return try await createTask(text,start:first)}
            return try await add(text,kind:kind,start:first)
        case .search(let term): return try await search(term,start:first)
        case .browse(let view): return try await browse(view,start:first)
        }
    }
    private func verifiedControl(_ choice:UIControl) async throws -> (UISnapshot,UIControl) {
        try await check()
        guard Grounding.canOffer(choice) else { throw DesktopProblem.unavailable }
        let root=choice.menu.components(separatedBy:" › ").first ?? ""
        let state=try await driver.read(menu:choice.matchedKey ? ["*"] : root.isEmpty ? [] : [root])
        try bind(state)
        guard choice.origin?.matches(state) != false else {throw DesktopProblem.stale}
        let same=state.controls.filter { $0.role==choice.role && $0.label==choice.label && $0.menu==choice.menu && Grounding.canOffer($0) }
        guard same.count==1,let intended=same.first, intended.rect==choice.rect,
              intended.value==choice.value,intended.enabled,intended.pressed,
              intended.shortcut==choice.shortcut else {throw DesktopProblem.stale}
        if choice.matchedKey {
            guard let key=choice.shortcut,state.menuItem(key)==intended else {throw DesktopProblem.stale}
        }
        try await check()
        return (state,intended)
    }
    func pick(_ choice:UIControl) async throws -> Execution {
        let (state,intended)=try await verifiedControl(choice)
        try await driver.perform(.click(intended),on:state)
        try await check()
        let maybeSelection=intended.role=="AXRadioButton" && intended.value=="0"
        if intended.checked != nil || maybeSelection {
            // Read only. Never retry the press if the UI is slow or replaced.
            var previous:String?
            for delay in [100,240,180] {
                try await Task.sleep(nanoseconds:UInt64(delay)*1_000_000)
                let fresh=try await observe(attempts:1)
                guard WindowIdentity(state).matches(fresh),fresh.frame==state.frame else {throw DesktopProblem.stale}
                let matches=fresh.controls.filter { $0.id==intended.id && $0.role==intended.role &&
                    $0.label==intended.label && $0.rect==intended.rect && fresh.containsVisible($0) }
                guard matches.count==1,let observed=matches.first else {previous=nil;continue}
                defer {previous=observed.value}
                guard previous==observed.value else {continue}
                if maybeSelection,observed.value=="1" {
                    return .prepared("Selected \(intended.label.pretty) in \(app.name)")
                }
                if let before=intended.checked,let after=observed.checked,after != before {
                    return .prepared("\(intended.label.pretty) is \(after ? "on" : "off") in \(app.name)")
                }
            }
            // Some toolbars expose a momentary button as a radio button.
            // An accepted press alone doesn't prove a persistent selection.
            if maybeSelection {return .prepared("Pressed \(intended.label) in \(app.name)")}
            return .handoff("Pressed \(intended.label) once. Couldn’t verify the change in \(app.name).",nil)
        }
        return .prepared("Pressed \(intended.label) in \(app.name)")
    }

    private func browse(_ view:AppCollection,start:UISnapshot) async throws -> Execution {
        var state=start
        if var tab=start.taskNavigation(view) {
            tab.origin=WindowIdentity(start)
            let (fresh,target)=try await verifiedControl(tab)
            guard fresh.taskNavigation(view)==target else {throw DesktopProblem.stale}
            state=try await advance(.click(target),fresh) { current in
                current.collectionRows(view)?.isEmpty==false
            }
        }
        guard let rows=state.collectionRows(view),!rows.isEmpty else {
            return .handoff("\(app.name) didn’t expose a readable \(view.rawValue) list. Try a topic instead.",nil)
        }
        return .matches(rows,"\(view.rawValue) · \(app.name) · \(rows.count) accessible")
    }

    private func enter(_ text:String,in node:UIControl,at state:UISnapshot) async throws -> Execution {
        guard Grounding.transferable(text), !Privacy.sensitive(text) else { throw OnebarError("Keep sensitive or multiline text in the destination app.") }
        guard node.isBlank else { throw DesktopProblem.occupied }
        let after = try await advance(.type(node,text),state) { s in s.window == state.window && Self.verifiedInput(s,text:text,expected:node) }
        guard after.window == state.window,Self.verifiedInput(after,text:text,expected:node) else { return .handoff("Check the field in \(app.name). It may already contain the draft.",nil) }
        try await Task.sleep(nanoseconds:85_000_000)
        let verified=try await observe(attempts:1)
        guard verified.window==state.window,Self.verifiedInput(verified,text:text,expected:node) else {return .handoff("The app didn’t keep the draft. Check \(app.name).",nil)}
        return .prepared("Draft ready in \(app.name) · Not submitted")
    }
    static func verifiedInput(_ s:UISnapshot,text:String,expected:UIControl) -> Bool {
        let requested = text.clean
        guard !requested.isEmpty else {return false}
        return s.inputs.contains { field in
            guard field.role == expected.role,
                  field.label == expected.label && (field.id == expected.id || field.focused || field.rect == expected.rect) else {return false}
            if field.verifiedInputHash == text.hashValue {return true}
            let content = field.value.clean
            guard content.hasPrefix(requested) else {return false}
            let rest = String(content.dropFirst(requested.count)).clean
            return rest.isEmpty || [expected.value,expected.placeholder,expected.label].contains(where:{$0.clean == rest})
        }
    }
    private func ask(_ prompt:String,feature:String,start:UISnapshot) async throws -> Execution {
        var state = start
        let p = [#"^(?:ask|prompt|message|send a message|chat|input|write)\b"#,#"\b(?:composer|question)\b"#]
        if !feature.isEmpty {
            let named = #"^(?:(?:ask|message|chat with) )?"# + feature.re + #"(?: controls| composer| chat| conversation)?$"#
            if !state.controls.contains(where:{ $0.label.has(named) && !$0.role.contains("Static") &&
                ($0.editable || $0.label.has(#"\b(controls|composer)\b"#) || $0.focused) }) &&
                !state.label.has(named) {
                guard let target = Self.primary(state,["^(?:ask |open |show )?"+feature.re+"s?$"]) else {
                    return .handoff("Couldn’t verify \(feature.pretty) in \(app.name).",prompt)
                }
                state = try await advance(.click(target),state) { Self.editor($0,p) != nil }
            }
        }
        if Self.editor(state,p) == nil {
            if let create = Self.primary(state,[#"^new (chat|conversation|thread|question)$"#]) {
                state = try await advance(.click(create),state) { Self.editor($0,p) != nil }
            }
        }
        guard let box = Self.editor(state,p),box.isBlank else { return .handoff("Open an empty chat in \(app.name).",prompt) }
        return try await enter(prompt,in:box,at:state)
    }
    private func add(_ text:String,kind:String,start:UISnapshot) async throws -> Execution {
        let noun = kind.re
        let fields = [#"^(?:enter |new |add )?"# + noun + #"(?: name| title| summary)?$"#,
                      #"^(title|name|what needs to be done|what do you need to do|subject|summary|write a note)\b"#]
        var state = start
        let ready = Self.editor(state,fields)
        if ready == nil {
            let actions = ["^(?:add|new|create)(?: a| an)? "+noun+"(?:\\.\\.\\.|…)?$", "^"+noun+"$",
                           #"^(?:quick add|add new|create new|new|add)$"#]
            guard let button = Self.primary(state,actions) else { return .handoff("No new \(kind) control in \(app.name).",text) }
            state = try await advance(.click(button),state) { Self.editor($0,fields,allowSole:true) != nil }
        }
        guard let editor = Self.editor(state,fields,allowSole:true),editor.isBlank,
              Self.editor(state,fields) != nil ||
                (editor.focused && editor.label.clean.isEmpty && !start.inputs.contains(where:{$0.id == editor.id})) else {
            return .handoff("Select an empty \(kind) name field.",text)
        }
        return try await enter(text,in:editor,at:state)
    }

    private static let toFields = [#"^(?:to|recipient|recipients|people|who|add people|start typing a name|name or email|enter a name)\b"#]
    private static func channelHeader(_ state:UISnapshot, _ name:String) -> Bool {
        state.controls.contains { node in
            ["AXHeading","AXTabGroup","AXToolbar"].contains(node.role) &&
                node.label.has("^#"+name.re+#"(?:\s|$)"#)
        }
    }

    static func addressed(_ state:UISnapshot,to person:String) -> UIControl? {
        guard !person.norm.isEmpty else { return nil }
        let exact = person.folded.replacing(#"^@"#)
        if exact.hasPrefix("#") {
            guard exact.has(#"^#[\p{L}\p{N}][\p{L}\p{N}_.-]*$"#),
                  editor(state,toFields) == nil else {return nil}
            let name = String(exact.dropFirst())
            let header = channelHeader(state,name)
            let editors = state.inputs.filter { n in
                guard ["AXTextArea","AXTextField"].contains(n.role),
                      let p = n.label.captures(#"^(?:message|write|send a message|chat)(?: to| in| with)?\s+(.+)$"#) else {return false}
                let label = p[1].folded
                return label == exact || label == "channel "+exact || label == "channel "+name ||
                    (label == name && header)
            }
            return editors.count == 1 ? editors[0] : nil
        }
        guard !channelHeader(state,exact) else { return nil }
        if let to = editor(state,toFields) {
            guard !to.expanded, !to.value.has(#"[,;&#]|\s\+\s"#),
                  to.value.clean.isEmpty || to.value.folded.replacing(#"^@"#) == exact else { return nil }
        }
        let matching = state.inputs.filter { n in
            guard n.role == "AXTextArea" || n.role == "AXTextField" else {return false}
            guard !n.label.has(#"no recipients|\bchannel\b|group conversation|multiple recipients|[,#]|and \d+ other"#),
                  let p = n.label.captures(#"^(?:message|chat|send (?:a )?message|write)(?: to| with)?\s+@?(.+)$"#) else {return false}
            return p[1].folded == exact
        }
        if matching.count == 1 { return matching.first }
        guard matching.isEmpty, let to = editor(state,toFields),!to.expanded,
              to.value.folded.replacing(#"^@"#) == exact else {return nil}
        return editor(state,[#"^(?:message|write message|compose|chat|body|send a message)$"#])
    }
    static func recipient(_ name:String, in state:UISnapshot, previous:UISnapshot) -> UIControl? {
        let query = name.norm
        let box = editor(state,toFields)
        guard !query.isEmpty, let box, !box.value.clean.isEmpty,
              query.hasPrefix(box.value.norm), !box.value.has(#"[,;&]|\s\+\s"#) else { return nil }
        let candidates = state.controls.filter { n in
            guard n.enabled, !n.editable, n.scope != .channels, n.key == query || n.key.hasPrefix(query + " "),
                  ["AXStaticText","AXRow","AXCell","AXOption","AXButton","AXLink","AXRadioButton"].contains(n.role),
                  !n.rect.isEmpty, safeOption(n), !n.label.has(#"^#|[,;&]|\s\+\s|\b(?:channel|group|everyone|invite|external|and \d+ others?)\b"#) else { return false }
            if !box.rect.isEmpty {
                guard n.rect.maxY <= box.rect.minY + 3, n.rect.maxX >= box.rect.minX - 65,
                      n.rect.minX <= box.rect.maxX + 65 else {return false}
            }
            if n.role == "AXButton" && previous.controls.contains(where:{ $0.id == n.id && $0.key == n.key }) { return false }
            // Do not select the exact text child of a row that identifies a group.
            if state.controls.contains(where:{ other in
                other.id != n.id && other.rect.contains(n.rect) && other.rect.height < 80 &&
                    other.label.has(#"[,;&]|\b(?:group|channel|everyone|external)\b"#) &&
                    other.key.hasPrefix(query + " ")
            }) { return false }
            return true
        }
        // Nested AX text and its containing contact row describe one physical option.
        var unique = [UIControl]()
        for node in candidates.sorted(by:{ $0.key == query && $1.key != query }) {
            if unique.contains(where:{ abs($0.rect.midY-node.rect.midY) < 9 }) { continue }
            unique.append(node)
        }
        return unique.count == 1 && unique.first?.label.folded.replacing(#"^@"#) == name.folded.replacing(#"^@"#) ? unique.first : nil
    }
    private static func completionPrefix(_ person:String,field:UIControl,listing:Bool) -> String? {
        guard field.role == "AXComboBox",field.focused else {return nil}
        let letters = person.folded.prefix { $0.isASCII && $0.isLetter }
        guard letters.count >= (listing ? 2 : 1) else {return nil}
        return String(letters.prefix(6))
    }

    private func filterRecipients(_ person:String,field:UIControl,state:UISnapshot,listing:Bool = false) async throws -> UISnapshot {
        // Completion boxes in web-backed apps can claim success on AXValue while dropping the
        // change. Type short prefixes there and stop early only on one exact full-name result.
        if let letters = Self.completionPrefix(person,field:field,listing:listing) {
            var view = state, prefix = ""
            for c in letters {
                guard view.window == state.window,let box = Self.editor(view,Self.toFields),
                      box.id == field.id,box.role == field.role,box.label == field.label,box.focused,
                      box.value.clean.folded == prefix else { return view }
                prefix.append(c)
                let expected = prefix
                view = try await advance(.completionLetter(box,String(c)),view) {
                    Self.editor($0,Self.toFields)?.value.clean.folded == expected
                }
                guard let value = Self.editor(view,Self.toFields)?.value.clean.folded, value == expected else { return view }
                if !listing, Self.recipient(person,in:view,previous:state) != nil {
                    return try await observe(attempts:2) { Self.recipient(person,in:$0,previous:state) != nil }
                }
            }
            if listing {return view}
            return try await observe(attempts:3) { Self.recipient(person,in:$0,previous:state) != nil }
        }
        if listing {
            return try await advance(.type(field,person),state) { Self.editor($0,Self.toFields)?.value.clean.folded == person.folded }
        }
        return try await advance(.type(field,person),state) { Self.recipient(person,in:$0,previous:state) != nil }
    }
    private static let findFields = [#"^(?:search|find|filter|jump to|look up)\b"#]
    private static let composeButtons = [#"^(?:new message|new chat|compose|new conversation|direct message|start a conversation|write a message)$"#]

    private static func pickerButton(_ channel:Bool,in state:UISnapshot) -> UIControl? {
        let patterns = channel ? findFields : composeButtons
        let candidates = state.controls.filter { n in
            n.menu.isEmpty && ["AXButton","AXPopUpButton","AXTab"].contains(n.role) &&
                Grounding.canOffer(n) && patterns.contains(where:n.label.has)
        }
        return candidates.count == 1 ? candidates.first : nil
    }

    private static func safeOption(_ n:UIControl) -> Bool {
        var check = n
        check.scope = .none
        // Apply the same exclusion list to clickable text inside a row as
        // to its parent. A “Send” button can also start with the filter “se”.
        check.role = "AXRow"
        return check.menu.isEmpty && Grounding.canOffer(check)
    }

    static func canLookUp(_ target:String,in state:UISnapshot) -> Bool {
        guard validDestination(target), target.norm.count >= 2 else {return false}
        let channel = target.hasPrefix("#")
        let patterns = channel ? findFields : toFields
        if let field = editor(state,patterns) {
            return field.isBlank || field.value.folded == target.replacing(#"^@"#).folded
        }
        return pickerButton(channel,in:state) != nil
    }

    static func validDestination(_ target:String) -> Bool {
        !target.norm.isEmpty && target.count <= 64 && !Privacy.sensitive(target) && !target.has(#"\s(?:and|or)\s"#) &&
        target.has(#"^(?:[#@][\p{L}\p{N}][\p{L}\p{M}\p{N}._-]*|[\p{L}\p{N}][\p{L}\p{M}\p{N}.'’_-]*(?: [\p{L}\p{M}\p{N}.'’_-]+){0,4})$"#) &&
        !target.replacing(#"^[@#]"#).has(#"^(?:everyone|here|channel|all|group|team|people|members|contacts|recipients)$"#)
    }

    /// Explicit lookup is a two-step operation. The only text written on this
    /// pass is the filter. The user chooses a returned option in onebar.
    func lookup(_ target:String) async throws -> Execution {
        guard Self.validDestination(target), target.norm.count >= 2 else {
            throw OnebarError("Enter at least two characters of a person or channel name.")
        }
        let channel = target.hasPrefix("#")
        let query = target.replacing(#"^@"#)
        let patterns = channel ? Self.findFields : Self.toFields
        var view = try await observe()
        try await check()
        if Self.editor(view,patterns) == nil {
            guard let button = Self.pickerButton(channel,in:view) else {
                throw OnebarError("No accessible \(channel ? "search" : "recipient") field in \(app.name).")
            }
            view = try await advance(.click(button),view) { Self.editor($0,patterns) != nil }
        }
        guard let box = Self.editor(view,patterns),!box.rect.isEmpty else {throw DesktopProblem.unavailable}
        let original = view
        let existing = !box.isBlank
        if existing {
            guard box.value.folded == query.folded else {
                throw OnebarError("The picker already contains text. Clear it in \(app.name) to search again.")
            }
        } else if channel {
            view = try await advance(.type(box,query),view) { Self.editor($0,patterns)?.value.folded == query.folded }
        } else {
            view = try await filterRecipients(query,field:box,state:view,listing:true)
        }
        try await check()
        let expected = (existing || channel) ? query.folded : Self.completionPrefix(query,field:box,listing:true) ?? query.folded
        guard view.window == original.window, let field = Self.editor(view,patterns),
              field.role == box.role, field.label == box.label, !field.value.clean.isEmpty,
              field.value.clean.folded == expected else { throw DesktopProblem.unverified }
        let filter = field.value.clean
        let previous = existing ? nil : original
        let ready = try await observe(attempts:4) { current in
            !self.options(target:target,filter:filter,state:current,previous:previous).isEmpty
        }
        try await check()
        guard ready.window == original.window, let active = Self.editor(ready,patterns),
              active.role == box.role,active.label == box.label,active.value.clean.folded == expected else {throw DesktopProblem.stale}
        let hits = options(target:target,filter:filter,state:ready,previous:previous).map(\.0)
        guard !hits.isEmpty else {
            throw OnebarError("No unique matches. The picker is open in \(app.name).")
        }
        return .directory(Array(hits.prefix(LocalQuery.matchLimit)))
    }

    private func options(target:String,filter:String,state:UISnapshot,previous:UISnapshot?,rechecking:DirectoryChoice? = nil) -> [(DirectoryChoice,UIControl)] {
        let channel = target.hasPrefix("#")
        let term = target.replacing(#"^[@#]"#).folded
        guard !term.isEmpty, state.pid == expectedPID,
              let box = Self.editor(state,channel ? Self.findFields : Self.toFields),
              !box.rect.isEmpty, !box.isBlank, box.value.clean.folded == filter.folded,
              !box.value.has(#"[,;&]|\s\+\s"#) else {return []}
        var hits = [(DirectoryChoice,UIControl)]()
        for node in state.controls {
            guard node.enabled, !node.editable, node.menu.isEmpty, !node.rect.isEmpty,
                  node.rect.height <= 100, state.frame.intersects(node.rect),
                  ["AXStaticText","AXOption","AXRow","AXButton","AXCell","AXRadioButton","AXLink"].contains(node.role),
                  !node.label.has(#"[,;&\n]|\s\+\s|\b(?:group|everyone|invite|external|archived|not a member|and \d+ others?)\b"#),
                  node.rect.maxX >= box.rect.minX - 55, node.rect.minX <= box.rect.maxX + 55,
                  abs(node.rect.midY - box.rect.midY) <= 580,
                  node.rect.maxY <= box.rect.minY + 3 || node.rect.minY >= box.rect.maxY - 3 else {continue}
            guard Self.safeOption(node),node.scope != .sidebar,node.scope != .section else {continue}
            if let previous, previous.controls.contains(where:{$0.id == node.id && $0.label == node.label && $0.rect == node.rect}) { continue }
            if !channel && (node.scope == .channels || node.label.has(#"^#|\bchannel\b"#)) {continue}
            if channel && (node.scope == .people || !(node.scope == .channels || node.label.hasPrefix("#"))) {continue}
            if node.role == "AXStaticText" || node.role == "AXButton" || node.role == "AXLink" {
                guard box.expanded || box.focused || node.scope == .people || node.scope == .channels else {continue}
                // Unrelated labels may already be visible around a prefilled
                // field. Only allow unscoped callbacks that appeared as the
                // filter was entered, or the exact option we just observed.
                if previous == nil && node.scope == .none && !box.expanded && rechecking == nil {continue}
            }
            // Exclude an innocent-looking text child of a group or an option
            // whose label would expose a conversation preview.
            if state.controls.contains(where:{ other in
                other.id != node.id && other.rect.contains(node.rect) && other.rect.height <= 100 &&
                other.label.has(#"[,;&]|\b(?:group|channel|everyone|external|invite|archived)\b"#) &&
                other.key.hasPrefix(node.key+" ")
            }) {continue}
            var leaf = node
            leaf.role = "AXRow"; leaf.pressed = false
            leaf.scope = channel ? .channels : .people
            guard let match = Grounding.conversation(leaf), match.channel == channel,
                  Self.validDestination(match.target), match.visible else { continue }
            let name = match.target.replacing(#"^[@#]"#).folded
            guard name.hasPrefix(term) || name.contains(" "+term) else {continue}
            let choice = DirectoryChoice(bundleID:app.bundleID,pid:expectedPID,window:state.window,
                                         windowTitleHash:state.label.hashValue,fieldLabel:box.label,fieldRole:box.role,
                                         fieldRect:box.rect,filter:filter,query:target,target:match.target,role:node.role,
                                         rect:node.rect,identity:node.label.hashValue)
            if let i = hits.firstIndex(where:{ abs($0.1.rect.midY-node.rect.midY)<9 && $0.1.rect.intersects(node.rect) }) {
                // Two differently named labels at one position are ambiguous.
                if hits[i].0.target.folded == choice.target.folded {
                    if node.pressed && !hits[i].1.pressed {hits[i] = (choice,node)}
                    continue
                }
            }
            hits.append((choice,node))
        }
        let counts = Dictionary(grouping:hits,by:{$0.0.target.folded.replacing(#"^@"#)})
        return hits.filter { choice,node in
            let key = choice.target.folded.replacing(#"^@"#)
            return counts[key]?.count == 1 && !hits.contains { other in
                other.0.target != choice.target && abs(other.1.rect.midY-node.rect.midY)<9 && other.1.rect.intersects(node.rect)
            }
        }.sorted { a,b in
            let exactA = a.0.target.folded.replacing(#"^[@#]"#) == term
            let exactB = b.0.target.folded.replacing(#"^[@#]"#) == term
            return exactA != exactB ? exactA : a.1.rect.midY > b.1.rect.midY
        }
    }

    func choose(_ choice:DirectoryChoice,body:String) async throws -> Execution {
        try await check()
        guard choice.bundleID == app.bundleID, choice.pid == expectedPID,
              body.isEmpty || (Grounding.transferable(body) && !Privacy.sensitive(body)) else {throw DesktopProblem.stale}
        let view = try await observe(attempts:1)
        guard view.window == choice.window, view.label.hashValue == choice.windowTitleHash,
              let (_,node) = options(target:choice.query,filter:choice.filter,state:view,previous:nil,rechecking:choice)
                .first(where:{$0.0 == choice}) else {throw DesktopProblem.stale}
        let addressed = try await advance(.click(node),view) { Self.addressed($0,to:choice.target) != nil }
        guard addressed.window == view.window, let editor = Self.addressed(addressed,to:choice.target) else {
            return .handoff("Check the conversation in \(app.name).",body)
        }
        guard !body.isEmpty else {return .opened}
        guard editor.isBlank else {return .handoff("Existing draft preserved.",body)}
        return try await enter(body,in:editor,at:addressed)
    }

    private func message(_ target:String,body:String,start:UISnapshot) async throws -> Execution {
        let person = target.replacing(#"^@"#)
        let channel = person.hasPrefix("#")
        guard !person.norm.isEmpty,person.count <= 64,Grounding.transferable(person),
              !person.has(#"^(?:everyone|here|channel|all)$|[,;&]|\s(?:and|or)\s"#) else { throw OnebarError("Choose a single conversation.") }
        var state = start
        // Only a unique exact name in the current snapshot can be navigated.
        // An autocomplete suggestion is never itself a click target.
        let exact = state.controls.compactMap(Grounding.conversation).filter {$0.key == person.folded}
        if exact.count > 1 {return .handoff("Choose the right \(person) in \(app.name).",body)}
        if Self.addressed(state,to:person) == nil, let match = exact.first, match.visible {
            state = try await advance(.click(match.node),state) { Self.addressed($0,to:person) != nil }
            guard Self.addressed(state,to:person) != nil else {return .handoff("Confirm \(person) in \(app.name).",body)}
        }
        if channel && Self.addressed(state,to:person) == nil {
            if Self.canLookUp(person,in:state) {
                do {return try await lookup(person)}
                catch let e as OnebarError {return .handoff(e.message,body)}
            }
            return .handoff("Open \(person) in \(app.name) to confirm the channel.",body)
        }
        if Self.addressed(state,to:person) == nil {
            if let existing = Self.editor(state,Self.toFields),!existing.isBlank {
                guard existing.value.folded == person.folded else {return .handoff("The recipient field is not empty.",body)}
                if existing.expanded,let result = Self.recipient(person,in:state,previous:state) {
                    state = try await advance(.click(result),state) { Self.addressed($0,to:person) != nil }
                } else if Self.canLookUp(target,in:state) {
                    do {return try await lookup(target)}
                    catch let e as OnebarError {return .handoff(e.message,body)}
                }
            } else {
                if Self.editor(state,Self.toFields) == nil {
                    guard let new = Self.pickerButton(false,in:state) else {
                        return .handoff("Choose \(person.pretty) in \(app.name).",body)
                    }
                    state = try await advance(.click(new),state) { Self.editor($0,Self.toFields) != nil }
                }
                guard let to = Self.editor(state,Self.toFields), to.isBlank else { return .handoff("The recipient field is not empty.",body) }
                let prior = state
                state = try await filterRecipients(person,field:to,state:state)
                guard prior.window == state.window,let field = Self.editor(state,Self.toFields),
                      field.role == to.role,field.label == to.label else {throw DesktopProblem.stale}
                guard let result = Self.recipient(person,in:state,previous:prior) else {
                    let filter = Self.completionPrefix(person,field:to,listing:false) ?? person.folded
                    if Self.validDestination(target),person.norm.count >= 2,field.value.clean.folded == filter {
                        let hits = options(target:target,filter:filter,state:state,previous:prior).map(\.0)
                        if !hits.isEmpty {return .directory(Array(hits.prefix(LocalQuery.matchLimit)))}
                    }
                    return .handoff("Choose a single \(person.pretty) in \(app.name).",body)
                }
                state = try await advance(.click(result),state) { Self.addressed($0,to:person) != nil }
            }
        }
        guard let editor = Self.addressed(state,to:person) else { return .handoff("Confirm the recipient in \(app.name).",body) }
        guard !body.isEmpty else { return .opened }
        guard editor.isBlank else { return .handoff("Existing draft preserved.",body) }
        return try await enter(body,in:editor,at:state)
    }


    /// Check the exact value twice. A web-backed field can report the value
    /// immediately and discard it as soon as its next render runs.
    private func fill(_ text:String,field:UIControl,state:UISnapshot,previous:CompletedSearch?=nil) async throws -> (UISnapshot,UIControl) {
        guard state.containsVisible(field),Grounding.transferable(text),!Privacy.sensitive(text) else {throw DesktopProblem.occupied}
        let op:DesktopOperation
        if field.isBlank {op = .type(field,text)}
        else if let previous,previous.canReplace(field,in:state) {op = .refineSearch(field,previous,text)}
        else {throw DesktopProblem.occupied}
        let read=try await advance(op,state) { $0.stableField(field,value:text) != nil }
        guard let written=read.stableField(field,value:text) else {throw DesktopProblem.unverified}
        try await Task.sleep(nanoseconds:100_000_000)
        let final=try await observe(attempts:1)
        guard let verified=final.stableField(written,value:text),
              verified.id==written.id,verified.rect==written.rect,verified.form==written.form,
              !written.focused || verified.focused else {throw DesktopProblem.unverified}
        return (final,verified)
    }

    private func once(_ submission:Submission,in state:UISnapshot,
                      evidence:@escaping (UISnapshot)->Execution?) async throws -> Execution {
        try await check()
        let next=try await observe(attempts:1)
        if let complete=evidence(next) {return complete}
        guard next.label==state.label,next.frame==state.frame,submission.valid(in:next) else {throw DesktopProblem.stale}
        try await check()
        try Task.checkCancellation()
        do {
            try await driver.submit(submission,on:next)
            let final=try await observe(attempts:7,waitFor:{evidence($0) != nil})
            if let result=evidence(final) {return result}
        } catch is CancellationError {throw CancellationError()} catch {
            // Dispatch may have succeeded before the transport disconnected.
        }
        let name=submission.purpose == .task ? "task" : "search"
        return .handoff("Couldn’t verify the \(name) in \(app.name). Check it before trying again.",nil)
    }

    // When an app hides its main window behind a search dialog, a reviewed
    // create action can still open a blank form. The title is never entered
    // here. Narrowing the command list uses only a fixed label.
    private func taskCommand(_ start:UISnapshot) async throws -> (UISnapshot,UIControl)? {
        guard !driver.canUseSearchMenu,let field=start.linkedFilter(value:""),
              let option=start.newTaskOption(filter:"") else {return nil}
        var state=try await observe(attempts:1)
        guard state.linkedFilter(value:"")==field,state.newTaskOption(filter:"")==option,
              WindowIdentity(start).matches(state),start.frame==state.frame else {throw DesktopProblem.stale}
        func visible(_ item:UIControl,in snapshot:UISnapshot) -> Bool {
            item.rect.height>=12 && item.rect.width>=24 && snapshot.containsVisible(item)
        }
        if visible(option,in:state) {return (state,option)}
        let command="add task"
        try await check()
        try await driver.perform(.type(field,command),on:state)
        var last:UIControl?
        for _ in 0..<6 {
            try await Task.sleep(nanoseconds:130_000_000)
            state=try await observe(attempts:1)
            guard WindowIdentity(start).matches(state),state.frame==start.frame,
                  let live=state.linkedFilter(value:command),field.id==live.id,field.linkedList==live.linkedList,
                  field.form.dialog==live.form.dialog else {throw DesktopProblem.stale}
            if let item=state.newTaskOption(filter:command),item.label==option.label,visible(item,in:state) {
                if last==item {return (state,item)}
                last=item
            } else {last=nil}
        }
        if let current=state.linkedFilter(value:command) {
            try await driver.restoreFilter(current,query:command,on:state)
        }
        return nil
    }

    private func createTask(_ title:String,start:UISnapshot) async throws -> Execution {
        guard title.utf8.count<=500,Grounding.transferable(title),!Privacy.sensitive(title) else {throw DesktopProblem.occupied}
        func editors(_ s:UISnapshot) -> [UIControl] {
            s.inputs.filter { $0.isTaskName && $0.form.task != nil && s.containsVisible($0) }
        }
        func listed(_ s:UISnapshot) -> Bool {
            s.controls.contains { !$0.editable && $0.form.task==nil && s.containsVisible($0) &&
                ["AXStaticText","AXRow","AXCell","AXCheckBox","AXListItem"].contains($0.role) &&
                !$0.truncated && $0.label.clean == title.clean }
        }
        guard !listed(start) else {return .handoff("That task is already visible in \(app.name). Nothing was added.",nil)}
        var state=start
        if editors(start).isEmpty {
            let button:UIControl
            if let launcher=start.taskLauncher {
                let fresh=try await observe(attempts:1)
                guard WindowIdentity(start).matches(fresh),fresh.taskLauncher==launcher,!listed(fresh) else {throw DesktopProblem.stale}
                state=fresh;button=launcher
            } else if let command=try await taskCommand(start) {
                (state,button)=command
            } else {
                return .handoff("Couldn’t identify a new task form in \(app.name).",title)
            }
            state=try await advance(.click(button),state){!editors($0).isEmpty}
        }
        let fields=editors(state)
        guard fields.count == 1,let editor=fields.first,editor.isBlank,!listed(state),
              !state.inputs.contains(where:{$0.form.task==editor.form.task && !$0.isBlank}) else {throw DesktopProblem.occupied}
        let (after,box)=try await fill(title,field:editor,state:state)
        guard !listed(after),let submit=Submission.make(.task,field:box,text:title,in:after) else {
            return .handoff("Task draft filled. I couldn’t verify a single Add Task button in \(app.name).",nil)
        }
        func acknowledged(_ s:UISnapshot) -> Bool {
            s.controls.contains { !$0.editable && s.containsVisible($0) && $0.form.task == nil &&
                ["AXStaticText","AXStatusItem","AXHeading"].contains($0.role) &&
                ["task added","task created","task successfully added","task successfully created"].contains($0.key) }
        }
        let previouslyAcknowledged=acknowledged(start) || acknowledged(after)
        return try await once(submit,in:after) { final in
            guard editors(final).allSatisfy(\.isBlank),
                  listed(final) || (!previouslyAcknowledged && acknowledged(final)) else {return nil}
            return .prepared("Task added in \(self.app.name)")
        }
    }

    /// Some search palettes offer both data and destructive commands. Only
    /// filter their linked list. No command, option or submit gets pressed.
    private func filter(_ query:String,field:UIControl,state:UISnapshot) async throws -> Execution {
        guard !driver.canUseSearchMenu,field.value.isEmpty,query.count<=90,
              query.has(#"^[\p{L}\p{N}][\p{L}\p{N} ]*$"#),query.words.count<=10,!Grounding.restricted(query)
        else {return .handoff("This search needs a plain topic and a background window.",nil)}
        let fresh=try await observe(attempts:1)
        guard fresh.frame==state.frame,fresh.label==state.label,fresh.linkedFilter(value:"")==field else {throw DesktopProblem.stale}
        let old=Set(fresh.linkedMatches(query,field:field).map(\.text))
        try await check()
        try await driver.perform(.type(field,query),on:fresh)
        // Wait for a stable readback. The app can rebuild the list while
        // keeping the combo box, or move the field as its dialog resizes.
        var previous:[AppHit]?,confirmed:[AppHit]?,last:UISnapshot?
        for pass in 0..<7 {
            try await Task.sleep(nanoseconds:pass<2 ? 105_000_000 : 180_000_000)
            let next=try await observe(attempts:1)
            guard next.label==fresh.label,next.frame==fresh.frame,
                  let current=next.linkedFilter(value:query),current.id==field.id,current.label==field.label,
                  current.linkedList==field.linkedList,current.form.dialog==field.form.dialog else {throw DesktopProblem.stale}
            last=next
            let rows=next.linkedMatches(query,field:current).filter{!old.contains($0.text)}
            if !rows.isEmpty && previous==rows {confirmed=rows;break}
            previous=rows
        }
        guard let last,let current=last.linkedFilter(value:query),!driver.canUseSearchMenu else {throw DesktopProblem.stale}
        try await check()
        try await driver.restoreFilter(current,query:query,on:last)
        guard let rows=confirmed else {
            return .handoff("No verified matches in \(app.name)’s search suggestions.",nil)
        }
        return .matches(rows,"Search results · \(app.name) · Quick search")
    }

    private func search(_ query:String,start:UISnapshot) async throws -> Execution {
        guard Grounding.transferable(query),query.utf8.count<=500,!Privacy.sensitive(query) else {throw DesktopProblem.occupied}
        if let group=start.resultScope(for:query) {
            let current=AppHit.visible(query,in:start,resultsOnly:true,group:group)
            if !current.isEmpty {return .matches(current,"Search results · \(app.name)")}
        }
        if start.reportsNoResults(for:query) {return .matches([],"No matches in \(app.name)")}
        let visible=AppHit.visible(query,in:start,resultsOnly:false)
        func fallback(_ reason:String) -> Execution {
            if !visible.isEmpty {return .matches(visible,"Visible in \(app.name) · Current window only")}
            return .handoff(reason,nil)
        }
        func searchField(_ s:UISnapshot) -> UIControl? {
            let fields=s.inputs.filter { $0.isSearchInput && s.containsVisible($0) }
            guard fields.count == 1,let field=fields.first else {return nil}
            if field.key=="query" && s.inputs.count != 1 {return nil}
            return field
        }
        var previous:CompletedSearch?
        var state=start
        if start.linkedFilter(value:"")==nil && !start.inputs.contains(where:{$0.isSearchInput && start.containsVisible($0)}) {
            if let button=start.searchLauncher {
                previous=CompletedSearch(start,launcher:button)
                let launchedFrom=previous
                state=try await advance(.click(button),start){ s in
                    if s.linkedFilter(value:"") != nil {return true}
                    guard let f=searchField(s) else {return false}
                    return f.isBlank || launchedFrom == nil || launchedFrom?.canReplace(f,in:s)==true
                }
            } else if driver.canUseSearchMenu {
                let menus=try await driver.read(menu:["*"])
                try bind(menus)
                guard driver.canUseSearchMenu,menus.label==start.label,menus.frame==start.frame else {throw DesktopProblem.stale}
                if let item=menus.searchMenuItem,!menus.inputs.contains(where:{$0.isSearchInput && menus.containsVisible($0)}) {
                    state=try await advance(.click(item),menus){searchField($0) != nil}
                }
            }
        }
        if let linked=state.linkedFilter(value:"") {return try await filter(query,field:linked,state:state)}
        guard let field=searchField(state) else {return fallback("No accessible search field in \(app.name).")}
        func empty(_ s:UISnapshot,group:String? = nil) -> Bool {
            s.controls.contains { n in !n.editable && s.containsVisible(n) &&
                (group == nil || n.form.results == group) &&
                (n.form.results != nil || n.form.search != nil) &&
                n.isEmptySearchNotice }
        }
        let originalRows=AppHit.visible(query,in:state,resultsOnly:true)
        func evidence(_ s:UISnapshot) -> Execution? {
            let current=searchField(s)
            let verified=current.map { $0.value.clean==query.clean && !$0.truncated && $0.role==field.role && $0.label==field.label } == true
            let titled=s.label.captures(#"^(?:search )?results for\s*:?\s*(.+)$"#)?[1]==query.clean
            let group=s.resultScope(for:query)
            if s.reportsNoResults(for:query) {return .matches([],"No matches in \(self.app.name)")}
            guard verified || titled || group != nil else {return nil}
            let rows=AppHit.visible(query,in:s,resultsOnly:!titled,group:group)
            let fresh=rows.filter {!originalRows.contains($0)}
            if !fresh.isEmpty || (!rows.isEmpty && field.value.clean==query.clean) {
                return .matches(rows,"Search results · \(app.name)")
            }
            if empty(s,group:group) && (!empty(state) || field.value.clean==query.clean) {
                return .matches([],"No matches in \(app.name)")
            }
            return nil
        }
        if !field.isBlank && previous?.canReplace(field,in:state) != true {
            if field.value==query.clean {
                if let result=evidence(state) {return result}
                // A previous run may have left the exact query in a search
                // popup. Only an explicit, scoped completion can resume it.
                if let action=Submission.make(.search,field:field,text:query,in:state),
                   action.button?.form.suggestions != nil {
                    return try await once(action,in:state,evidence:evidence)
                }
            }
            return fallback("The search field in \(app.name) already has text. I left it alone.")
        }
        try await check()
        let fresh=try await driver.read(menu:[])
        guard fresh.pid==expectedPID,fresh.window==state.window,searchField(fresh)==field else {return .handoff("The search field changed.",nil)}
        do {
            let (typed,verified)=try await fill(query,field:field,state:fresh,previous:previous)
            if let already=evidence(typed) {return already}
            let settled=try await observe(attempts:3) { s in
                evidence(s) != nil || Submission.make(.search,field:verified,text:query,in:s) != nil
            }
            if let results=evidence(settled) {return results}
            guard let submit=Submission.make(.search,field:verified,text:query,in:settled) else {
                return fallback("Query entered. \(app.name) didn’t expose results or a verified search action.")
            }
            return try await once(submit,in:settled,evidence:evidence)
        } catch is CancellationError {throw CancellationError()}
        catch let error as OnebarError where error==DesktopProblem.stale || error==DesktopProblem.focusChanged {throw error}
        catch {return fallback("I couldn’t verify a background search in \(app.name).")}
    }
}
