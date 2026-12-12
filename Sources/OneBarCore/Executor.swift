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
    static func canOffer(_ n: UIControl) -> Bool {
        guard n.scope == .none, n.actionable, !n.label.isEmpty, n.label.count < 90, n.role != "AXMenuBarItem",
              !n.editable, !Privacy.sensitive(n.label), !n.label.has(#"^https?://|@.*\.|\b(clear|delete|erase|pay|transfer|send|submit|quit|terminate|publish|post|share|invite|call|remove|move to trash|empty trash|purchase|buy|log out|sign out|install|uninstall|agree|allow|disconnect|stop|cancel|overwrite|format|discard|confirm|save|accept|download|execute|run script|hide|close|force|reset|unlock|approve|create account|unsubscribe|subscribe|disable|enable|restart|shut down|export|record|start huddle|leave|merge|upload|trash|forward|reply|paste|open link|unfollow|follow|report|flag|mute|unmute|connect|join|archive|request|new account|order now|check out|withdraw|sync now)\b"#)
        else { return false }
        return true
    }

    static func rank(_ prompt:String, from nodes:[UIControl], frame:CGRect, maximum:Int = 6) -> [RankedControl] {
        let term = prompt.norm
        let words = term.words.filter { !["open","click","press","select","the","a","button","menu"].contains($0) }
        if term.isEmpty {
            var seen = Set<String>()
            return Array(nodes.filter { seen.insert($0.key).inserted }.prefix(maximum)).map { RankedControl(node:$0,score:20,model:0) }
        }
        var pool = [(Int,UIControl,Int)]()
        for (i,node) in nodes.enumerated() where node.enabled {
            let key = node.key
            guard !key.isEmpty else { continue }
            var score = 0
            if key == term { score = 115 }
            else if key.hasPrefix(term) { score = 90 }
            else if key.contains(term) { score = 75 }
            else if !words.isEmpty {
                let hits = words.filter { key.contains($0) }.count
                score = hits*60/words.count
                if score == 0 && term.count > 3 && abs(key.utf8.count - term.utf8.count) < 3 && key.edits(to:term) <= 2 { score = 54 }
            }
            pool.append((i,node,score))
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
            if options.count > 1 {
                let ranked = rank(options[0].label, from:options,frame:state.frame)
                return ranked.first?.node
            }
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
}

/// Shared verb-level recipes. No bundle identifiers, private URL schemes, or vendor APIs.
/// Each step observes the current window and verifies it before continuing.
final class Executor {
    let app: DesktopApp
    let driver: UITransport
    let expectedPID:pid_t
    var requireForeground = true
    init(app: DesktopApp, driver:UITransport, pid:pid_t) { self.app=app; self.driver=driver; expectedPID=pid }

    static func connect(_ app:DesktopApp) async throws -> Executor {
        let pid = try await Desktop.activate(app)
        let driver = try await Desktop.transport(app,pid:pid)
        return Executor(app:app,driver:driver,pid:pid)
    }
    private func check() async throws {
        try Task.checkCancellation()
        if requireForeground {
            let foreground = await MainActor.run { NSWorkspace.shared.frontmostApplication?.processIdentifier }
            guard foreground == expectedPID else { throw OnebarError("Focus moved to another app. Stopped.") }
        }
    }
    func observe(attempts: Int = 4, waitFor: ((UISnapshot)->Bool)? = nil) async throws -> UISnapshot {
        var seen:UISnapshot?
        var failure:Error = DesktopProblem.unavailable
        for i in 0..<attempts {
            if i > 0 { try await Task.sleep(nanoseconds: UInt64(min(i*95,360)) * 1_000_000) }
            try Task.checkCancellation()
            do {
                let frame = try await driver.read(menu:[])
                guard frame.pid == expectedPID else { throw DesktopProblem.stale }
                seen = frame
                if waitFor?(frame) ?? !frame.controls.isEmpty { return frame }
            } catch { failure = error }
        }
        try Task.checkCancellation()
        if let seen { return seen }
        throw failure
    }
    private func advance(_ op:DesktopOperation, _ state:UISnapshot, until:((UISnapshot)->Bool)? = nil) async throws -> UISnapshot {
        try await check()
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

    func run(_ request:UIRequest) async throws -> Execution {
        let first = try await observe(attempts:7) { $0.controls.contains { $0.actionable && $0.role != "AXMenuBarItem" } }
        try await check()
        switch request {
        case .inspect,.choose:
            let query:String
            if case .choose(let name) = request { query = name } else { query = "" }
            var choices = first.controls.filter(Grounding.canOffer)
            var ranks = Grounding.rank(query,from:choices,frame:first.frame)
            // Read menus only on explicit execution. Quiet suggestions never open menus in the background.
            if !query.isEmpty, (ranks.first?.score ?? 0) < 67 {
                let menus = first.controls.filter { $0.role == "AXMenuBarItem" && !$0.label.isEmpty && $0.label != "Apple" }
                let scan = menus.sorted { a,b in
                    let order = ["File","Edit","View","Window"]
                    return (order.firstIndex(of:a.label) ?? 8) < (order.firstIndex(of:b.label) ?? 8)
                }
                for menu in scan.prefix(6) {
                    try await check()
                    guard let view = try? await driver.read(menu:[menu.label]) else { continue }
                    let available = view.controls.filter { $0.role == "AXMenuItem" && Grounding.canOffer($0) }.map { node -> UIControl in
                        var node = node; node.menu = menu.label; return node
                    }
                    if available.contains(where:{$0.key == query.norm}) { choices = available+choices; break }
                    choices += available
                }
                ranks = Grounding.rank(query,from:choices,frame:first.frame)
            }
            var seen = Set<String>()
            let options = ranks.filter { ($0.score > 9 || query.isEmpty) && seen.insert($0.node.key).inserted }.map(\.node)
            guard !options.isEmpty else { return .handoff("No matching controls in \(app.name).", nil) }
            return .choose(options,query)
        case .message(let person,let body): return try await message(person,body:body,start:first)
        case .ask(let feature,let prompt): return try await ask(prompt,feature:feature,start:first)
        case .add(let kind,let text): return try await add(text,kind:kind,start:first)
        case .search(let term): return try await search(term,start:first)
        case .history(let phrase): return try await olderHistory(phrase,start:first)
        }
    }
    func pick(_ choice:UIControl) async throws -> Execution {
        try await check()
        guard Grounding.canOffer(choice) else { throw DesktopProblem.unavailable }
        let state = try await driver.read(menu:choice.menu.isEmpty ? [] : [choice.menu])
        let same = state.controls.filter { $0.role == choice.role && $0.label == choice.label && Grounding.canOffer($0) }
        let intended = same.count == 1 ? same.first : same.first { $0.id == choice.id && $0.rect == choice.rect }
        guard let intended else { throw DesktopProblem.stale }
        try await check()
        try await driver.perform(.click(intended),on:state)
        return .opened
    }

    private func enter(_ text:String,in node:UIControl,at state:UISnapshot) async throws -> Execution {
        guard Grounding.transferable(text), !Privacy.sensitive(text) else { throw OnebarError("Keep sensitive or multiline text in the destination app.") }
        guard node.isBlank else { throw DesktopProblem.occupied }
        let after = try await advance(.type(node,text),state) { s in s.window == state.window && Self.verifiedInput(s,text:text,expected:node) }
        guard after.window == state.window,Self.verifiedInput(after,text:text,expected:node) else { return .handoff("Check the field in \(app.name). It may already contain the draft.",nil) }
        return .prepared("Ready in \(app.name)")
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

    private func search(_ query:String,start:UISnapshot) async throws -> Execution {
        let names = [#"^(?:search|find|filter|jump to|look up)\b"#,#"\b(?:search|filter)\b"#]
        var state = start
        if Self.editor(state,names) == nil,let button = Self.primary(state,names) {
            state = try await advance(.click(button),state) { Self.editor($0,names) != nil }
        }
        guard let field = Self.editor(state,names),field.isBlank else { return .handoff("Choose an empty search field.",query) }
        return try await enter(query,in:field,at:state)
    }

    private func olderHistory(_ phrase:String,start:UISnapshot) async throws -> Execution {
        var state = start
        let visible = { (s:UISnapshot) in
            let history = s.has(#"^(?:search |filter )?clipboard history\b"#)
            return history && s.inputs.contains { input in
                input.label.has(#"\b(search|filter|find)\b"#) && !input.label.has(#"\b(commands?|apps?|applications?)\b"#)
            }
        }
        let manager = UserDefaults.standard.string(forKey:"historyApplication")
        let keys = UserDefaults.standard.string(forKey:"olderShortcut")
        if !visible(state) {
            if let direct = driver as? NativeAccessibility,let keys, manager == app.bundleID {
                try await check()
                try direct.revealHistory(keys,in:state)
                state = try await observe(attempts:5,waitFor:visible)
            } else if let button = Self.primary(state,[#"^clipboard history$"#]) {
                state = try await advance(.click(button),state,until:visible)
            } else {
                return .handoff("Open clipboard history in \(app.name).",phrase)
            }
        }
        guard visible(state) else { return .handoff("Open clipboard history in \(app.name).",phrase) }
        if phrase.isEmpty {return .opened}
        guard let field = Self.editor(state,[#"\b(filter|search|find)\b"#]), field.isBlank,
              !field.label.has(#"\b(commands?|apps?|applications?)\b"#) else {
            return .handoff("Leave the clipboard search field empty and try again.",phrase)
        }
        return try await enter(phrase,in:field,at:state)
    }
}
