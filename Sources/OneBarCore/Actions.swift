import Foundation

enum UIRequest: Equatable {
    case ask(feature: String, prompt: String)
    case message(person: String, body: String)
    case add(kind: String, text: String)
    case search(String)
    case choose(String)
    case history(String)
    case inspect

    var route: Route {
        switch self {
        case .ask: return .question
        case .message: return .message
        case .add: return .task
        case .history: return .clipboard
        default: return .control
        }
    }
    var draft: String? {
        switch self {
        case .ask(_,let text), .message(_,let text), .add(_,let text): return text
        default: return nil
        }
    }
    var recipient: String? { if case .message(let name,_) = self { return name }; return nil }
}

enum Command {
    case open(DesktopApp), ui(DesktopApp,UIRequest), web(WebDestination)
    case event(Meeting), clip(UUID), file(URL,protected:Bool), emoji(String)
    case complete(String), info(String), askJev, preferences, historyPermission, copy(String), scanImages, searchFolder
    case live(DesktopApp,UIControl)
    case chooseApp(String,String), useCurrentCopy

    var route: Route {
        switch self {
        case .open: return .app
        case .live: return .control
        case .ui(_,let request): return request.route
        case .chooseApp: return .message
        case .web: return .web
        case .event: return .event
        case .clip, .historyPermission: return .clipboard
        case .file,.scanImages,.searchFolder: return .file
        case .emoji: return .emoji
        default: return .none
        }
    }
}

struct Suggestion {
    var action: Command
    var row: DisplayRow
    var score: Int
    var completion: String?
    var matchedConversation = false
    var directory: DirectoryAction?
    var included: SelectionContent?
    var referenceTemplate:String?
    var isExactApp: Bool {
        if case .open = action { return score >= 170 }
        return false
    }
    init(_ action:Command, _ score:Int, _ id:String, _ title:String, _ detail:String = "", icon:String = "arrow.up.right", app:URL? = nil, verb:String = "Open", completion:String? = nil) {
        self.action = action; self.score = score; self.completion = completion
        self.row = DisplayRow(id:id,title:title,detail:detail,symbol:icon,application:app,verb:verb)
    }
}

enum DirectoryAction {
    case lookup
    case choose(DirectoryChoice)
}

/// During field editing the message is data, never a new top-level command.
struct MessageDraft {
    var app:DesktopApp?
    var recipient:String
    var body:String
    var choice:DirectoryChoice?
    var active:DraftPart = .body

    var sentence:String {
        guard let app else {return "msg \(recipient) \(body)".clean}
        return "msg \(recipient) on \(app.name) " + (body.isEmpty ? "" : "\"\(body)\"")
    }
    var bar:DraftBar { DraftBar(app:app?.name ?? "",recipient:recipient,active:active,appURL:app?.url) }
}

extension Suggestion {
    var message:MessageDraft? {
        switch action {
        case .ui(let app,.message(let name,let body)):
            var draft = MessageDraft(app:app,recipient:name,body:body)
            if case .choose(let choice) = directory {draft.choice = choice}
            return draft
        case .chooseApp(let name,let body):return MessageDraft(recipient:name,body:body)
        default:return nil
        }
    }
    var needsReference:Bool {
        if case .ui(_,let request) = action {return request.reference != nil}
        return false
    }
    var isLookup:Bool {
        if case .lookup = directory {return true}
        return false
    }
    static func lookup(_ target:String,app:DesktopApp,body:String,score:Int) -> Suggestion {
        var result = Suggestion(.ui(app,.message(person:target,body:body)),score,
                "lookup:"+app.url.path+":"+target.folded,"Find \(target.pretty) in \(app.name)",
                target.hasPrefix("#") ? "Look up a channel" : "Look up a person",app:app.url,verb:"Find")
        result.directory = .lookup
        return result
    }
}

struct Website: Hashable {
    let name: String
    let host: String
    let aliases: [String]
    init(_ name:String,_ host:String,_ other:[String] = []) {
        self.name = name; self.host = host; aliases = [name.lowercased(),host]+other
    }
    // Bookmarks only. These are everyday public web pages opened by the user's browser.
    static let known = [
        Website("Google","google.com"), Website("YouTube","youtube.com",["yt"]),Website("X","x.com",["twitter","twitter.com"]),
        Website("OpenAI","openai.com"),Website("GitHub","github.com"), Website("Gmail","mail.google.com"),
        Website("Google Drive","drive.google.com"),Website("Google Docs","docs.google.com"),
        Website("Google Calendar","calendar.google.com"),Website("Google Maps","maps.google.com"),
        Website("Reddit","reddit.com"),Website("Wikipedia","wikipedia.org"),Website("Apple","apple.com"),
        Website("Hacker News","news.ycombinator.com",["hn"]),Website("LinkedIn","linkedin.com"),
        Website("Instagram","instagram.com"),Website("Figma","figma.com"),Website("Notion","notion.so"),
        Website("Bluesky","bsky.app"),Website("ChatGPT","chatgpt.com"),Website("Anthropic","anthropic.com"),
        Website("Microsoft","microsoft.com"),Website("Adobe","adobe.com"),Website("Netflix","netflix.com"),
        Website("Amazon","amazon.com"),Website("Spotify","open.spotify.com"),Website("Vimeo","vimeo.com"),
        Website("Twitch","twitch.tv"),Website("DuckDuckGo","duckduckgo.com"),Website("IMDb","imdb.com")
    ]
    static func match(_ term: String) -> Website? { known.first { $0.aliases.contains(term.folded) } }
    static func search(_ query: String, site: Website? = nil) -> URL {
        // Use ordinary navigable URLs, never a private provider endpoint or an API key.
        let host = site?.host
        var components = URLComponents()
        components.scheme = "https"
        components.host = host == "x.com" ? "x.com" : host == "youtube.com" ? "www.youtube.com" : "www.google.com"
        components.path = host == "youtube.com" ? "/results" : "/search"
        var text = query
        if let host, !["x.com","youtube.com","google.com"].contains(host) { text += " site:" + host }
        components.queryItems = [URLQueryItem(name:host == "youtube.com" ? "search_query" : "q",value:text)]
        if host == "x.com" { components.queryItems?.append(.init(name:"f",value:"live")) }
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        return components.url!
    }
    static func address(_ value:String) -> URL? {
        let raw = value.clean
        if let match = match(raw) { return URL(string:"https://" + match.host) }
        guard raw.has(#"^(?:https?://)?(?:[a-z0-9-]+\.)+[a-z]{2,}(?::\d+)?(?:[/?#][^\s]*)?$"#),
              let url = URL(string:raw.contains("://") ? raw : "https://"+raw),
              url.isWeb else { return nil }
        return url
    }
}

extension URL {
    var isWeb: Bool {
        guard ["http","https"].contains(scheme?.lowercased() ?? ""),user == nil,password == nil,
              let host, !host.isEmpty else { return false }
        return true
    }
    func belongs(to domain:String) -> Bool {
        isWeb && (host?.lowercased() == domain.lowercased() || host?.lowercased().hasSuffix("."+domain.lowercased()) == true)
    }
}

struct WebDestination: Equatable {
    var url: URL
    var browser: DesktopApp?
    var search: String?
    var follow: String?
    var officialHost: String?
    var display: String {
        if let follow { return "Find " + follow }
        if let search { return "Search " + (url.host == "x.com" ? "X" : url.host == "www.youtube.com" ? "YouTube" : "the web") + " for “\(search)”" }
        return "Open " + (url.host ?? url.absoluteString)
    }
}

struct AppMatch {
    let app: DesktopApp
    let before: String
    let after: String
    let length: Int
}

extension Catalog {
    /// Token indices preserve the original punctuation and case in arguments.
    func mentioned(in raw: String, subset: [DesktopApp]? = nil) -> [AppMatch] {
        let names = subset ?? apps
        let tokens = raw.split(whereSeparator:\.isWhitespace)
        guard !tokens.isEmpty else { return [] }
        // A handle or channel may happen to share an installed app's name.
        let words = tokens.map { $0.first == "@" || $0.first == "#" ? "" : String($0).norm }
        let candidates = Set(words.flatMap { $0.split(separator:" ").map(String.init) })
        var matches = [AppMatch]()
        for app in names {
            for name in app.names where name.count >= 2 && candidates.contains(String(name.prefix { $0 != " " })) {
                let parts = name.split(separator:" ").map(String.init)
                guard !parts.isEmpty, parts.count <= tokens.count else { continue }
                if let pos = words.indices.first(where:{ words[$0] == parts[0] && words[$0...].starts(with:parts) }) {
                    let before = String(raw[..<tokens[pos].startIndex]).clean
                    let after = String(raw[tokens[pos+parts.count-1].endIndex...]).clean
                    matches.append(AppMatch(app:app,before:before,after:after,length:name.count))
                    break
                }
            }
        }
        return matches.sorted { a,b in
            if a.before.count == b.before.count { return a.length > b.length }
            return a.before.count < b.before.count
        }
    }
}

enum Grammar {
    static let selectionFirst = #"^(?:send|share|message|msg|dm|post|text)\s+"# + SelectionReference.phrase + #"(?:\s|[?.!]|$)"#
    // The selected object can appear before or after the recipient. Resolve
    // that boundary before splitting a generic “send …” at the first word.
    private static func referenceParts(_ raw:String) -> (person:String,body:String)? {
        let normalized = raw.replacing(#"^(?:please|can you|could you|would you|pls)\s+"#)
        let reference = SelectionReference.phrase
        let person:String, body:String
        if let m = normalized.captures(#"^(?:send|share|message|msg|dm|post|text)\s+("# + reference + #")\s+(?:to|with|in)\s+(.{1,64})$"#) {
            person = m[2]; body = m[1]
        } else if let m = normalized.captures(#"^(?:ask|message|msg|tell|dm|ping|send|text)\s+(.{1,64}?)\s+((?:about |to review |to check |to look at )?"# + reference + #"[?.!]*)$"#) {
            person = m[1]
            if normalized.has(#"^ask\s"#),m[2].has(#"^to "#) {
                body = direct("can you " + String(m[2].dropFirst(3)))
            } else {body = m[2]}
        } else { return nil }
        guard Executor.validDestination(person), !person.has(#"\b(?:this|to|about|on|in|via|using|through|with|that|when|where|what|how|why|whether|if)\b"#),
              SelectionReference.parse(body) != nil else {return nil}
        return (person,body)
    }

    static func unscopedReference(_ raw:String) -> Suggestion? {
        guard let (person,body) = referenceParts(raw) else {return nil}
        return Suggestion(.chooseApp(person,body),160,"app-for-message","Choose an app for \(person.pretty)",
                          body,icon:"bubble.left",verb:"Choose")
    }
    static let messageVerb = #"^(?:(?:send|write|compose)\s+(?:an?\s+)?(?:message|dm|text|msg)(?:\s+to)?|message|msg|dm|text|ping|tell|send(?:\s+to)?)\b\s*"#
    static let viaApp = #"\s+(?:on|in|via|through|using|inside|with)$"#

    static func completedMessage(_ text:String, target:String, match:String, app:DesktopApp, body:String) -> String {
        // Preserve the user's verb, punctuation and unfinished question while
        // replacing only the recipient before "on <app>".
        let pattern = #"(?<!\S)"# + target.re + #"(?=\s+(?:on|in|via|through|using|inside|with)\s+)"#
        if let range = text.range(of:pattern,options:[.regularExpression,.caseInsensitive]) {
            let result = text.replacingCharacters(in:range,with:match)
            return body.isEmpty ? result.clean + " " : result
        }
        return "msg \(match) on \(app.name) " + (body.isEmpty ? "" : "\"\(body)\"")
    }

    // An app boundary gives us the entire name, including spaces. Keep it
    // separate from the question before any generic "ask an app" routing.
    static func addressedRequest(_ match:AppMatch) -> UIRequest? {
        let pre = match.before
        let scoped = pre.has(viaApp)
        let start = pre.replacing(viaApp)
        let question = start.has(#"^ask\s+"#)
        let implicit = start.has(#"^[@#]"#)
        let post = start.has(#"^(?:post|send|write)\s+(?:to|in|on)\s+#"#)
        if scoped && match.after.isEmpty || pre.isEmpty,
           let request = referenceParts(pre.isEmpty ? match.after : start) {
            return .message(person:request.person,body:request.body)
        }
        if scoped && start.has(selectionFirst) {return nil}
        if question,start.has(#"^ask\s+(?:what|how|why|where|when|who|whether|if)\s"#) {return nil}
        if scoped && (question || implicit || post || start.has(messageVerb)) {
            var name = start.replacing(post ? #"^(?:post|send|write)\s+(?:to|in|on)\s+"# :
                                        question ? #"^ask\s+"# : messageVerb)
                .replacing(#"^(?:to\s+|(?:in|on)\s+(?=#))"#)
                .replacing(#"\s+(?:a |an )?(?:message|text|dm|msg)$"#)
            var body = match.after
            if body.isEmpty, let split = name.captures(#"^(.+?)\s+((?:asking|saying|about|to ask|to say|when|where|why|how|what|whether|if|can|could|would)\s+.+)$"#) {
                name = split[1]; body = split[2]
            }
            guard name.count <= 64, name.has(#"^(?:[#@][\p{L}\p{N}._-]*|[\p{L}\p{N}.'’_-]+(?:\s+[\p{L}\p{N}.'’_-]+){0,4})$"#),
                  !name.has(#"\s(?:asking|saying|that|about|to|for|if|when|where|how|what|whether)\s"#) else { return nil }
            let directBody = question || body.has(#"^(?:asking|ask|to ask|if (?:she|he|they)|whether (?:she|he|they))\b"#)
            if directBody {
                // Keep an unfinished question natural while it is being typed.
                body = body.has(#"\b(?:the|a|an|my|your|our)$"#) ? body : direct(body)
            } else {
                body = body.replacing(#"^(?:saying|that|to say|with the message)\s+|^[:,]\s*"#)
                if let quoted = body.captures(#"^["“](.*)["”]$"#) { body = quoted[1] }
            }
            return .message(person:name,body:body)
        }
        // An app-first question needs a recipient boundary. Leave an
        // instruction like "ask for a summary" with the app.
        if pre.isEmpty,
           let p = match.after.captures(#"^(?:ask\s+)?([\p{L}.'’_-]+(?:\s+[\p{L}.'’_-]+){0,2}?)\s+((?:where|when|why|whether|what|how|if|can|could|would|did|are)\s+.+)$"#),
           !p[1].has(#"^(?:find|show|check|search|ask|message|dm|msg|send|tell|prompt|open|click|add|new|create|summarize|explain|write|for|me|about|to)\b"#),
           match.after.has(#"^ask\s+"#) || p[2].has(#"^(?:when|where|how|what|can|could|would|did|are)\s+(?:are |will |do |can )?you\b"#) {
            return .message(person:p[1],body:direct(p[2]))
        }
        // App-first @handles and #channels are explicit conversation scopes.
        if pre.isEmpty || pre.has(#"^(?:in|on|open|go to)$"#),
           let p = match.after.captures(#"^(?:(?:open|go to|post in|post to|ask)\s+)?([@#][\p{L}\p{N}._-]*)(?:\s*[:,]\s*|\s+)?(.*)$"#) {
            return .message(person:p[1],body:match.after.has(#"^ask\s"#) ? direct(p[2]) : p[2])
        }
        return nil
    }

    static func direct(_ raw: String) -> String {
        var s = raw.clean.replacing(#"^(?:to\s+)?(?:please\s+)?(?:say(?:ing)?|asking|ask|that|tell (?:him|her|them)|with (?:the )?message)\s+"#)
            .replacing(#"^[:,-]+\s*"#)
        if let quoted = s.captures(#"^["“](.*)["”]$"#) { return quoted[1] }
        if let p = s.captures(#"^(when|where|why|how|what(?: time| day)?)\s+(?:she|he|they|you)(?:['’]ll|ll|\s+will)\s+(.+)$"#) {
            s = "\(p[1]) will you \(p[2])"
        } else if let p = s.captures(#"^(when|where|why|how|what(?: time| day)?)\s+(?:she|he|they|you)(?:'s|’s|s|'re|’re|re|\s+is|\s+are)\s+(.+)$"#) {
            s = "\(p[1]) are you \(p[2])"
        } else if let p = s.captures(#"^(when|where|why|how|what(?: time| day)?)\s+(?:is|are)\s+(?:she|he|they|you)\s+(.+)$"#) {
            s = "\(p[1]) are you \(p[2])"
        } else if let p = s.captures(#"^(?:if|whether)\s+(?:she|he|they)(?:['’]s|s|['’]re|\s+is|\s+are)\s+(.+)$"#) {
            s = "are you " + p[1]
        } else if let p = s.captures(#"^(?:if|whether)\s+(?:she|he|they|you)\s+(can|will|could|would|might)\s+(.+)$"#) {
            s = "\(p[1]) you \(p[2])"
        } else if let p = s.captures(#"^(?:if|whether)\s+(?:she|he|they|you)\s+(?:has|have)\s+(.+)$"#) {
            s = "do you have " + p[1]
        }
        if s.has(#"^(?:who|what|when|where|why|how|are|is|can|could|would|did|do|will|should)\b"#), !s.has(#"[.?!]$"#) { s += "?" }
        return s
    }

    static func ui(_ text: String, match:AppMatch, hint:Route? = nil) -> UIRequest? {
        if let conversation = addressedRequest(match) { return conversation }
        let pre = match.before, post = match.after
        let left = pre.replacing(#"(?:^|\s)(?:on|in|with|using|via|to|inside|through|from|into|at)\s*$"#)
        let s = (left + " " + post).clean
        if s.has(selectionFirst) {
            // An incomplete or ambiguous recipient must not become “This”.
            return nil
        }
        if pre.isEmpty,s.has(#"^(?:summari[sz]e|explain|rewrite|review|translate|describe|proofread|shorten)\s"#),
           SelectionReference.parse(s) != nil {return .ask(feature:"",prompt:s)}
        if s.has(messageVerb) || (hint == .message && !left.has(#"^(?:ask|prompt)$"#)) {
            let part = s.replacing(messageVerb).replacing(#"^to\s+"#)
            if let p = part.captures(#"^(.{1,64}?)\s*(?:\s+(asking|saying|that|about|to say|ask|to ask|with the message)\s+|[:,]\s*|\s+-\s+|\s+["“])(.+)$"#) {
                var body = p[3].replacing(#"["”]$"#)
                if p[2].folded.contains("ask") { body = direct("asking " + body) }
                else if p[2].folded == "about" { body = "about " + body }
                return .message(person:p[1],body:body)
            }
            if let p = part.captures(#"^([^\s]+)(?:\s+(.+))?$"#) { return .message(person:p[1],body:p[2]) }
        }
        if left.has(#"^(ask|prompt|have|tell|use)(?:\s+.*)?$"#) || s.has(#"^ask\s+"#) || hint == .question {
            let content = s.replacing(#"^(?:ask|prompt|have|tell|use)\s*"#)
            if let p = content.captures(#"^([\p{L}\p{N}_ -]{1,24}?)\s+(?:to|for)\s+(.+)$"#),left.words.count == 1 {
                return .ask(feature:p[1], prompt:p[2])
            }
            let prompt = content.replacing(#"^(?:to|for|about|:)\s+"#)
            if !prompt.isEmpty { return .ask(feature:"", prompt:prompt) }
        }
        if s.has(#"^(?:add|create|new|make|put|log|record|save|jot down|note|task|remind me to)\b"#) || hint == .task {
            var t = s.replacing(#"^(?:add|create|new|make|put|log|record|save|jot down|remind me to)\s+"#)
            let types = "task|todo|to-do|note|item|reminder|issue|ticket|document|page|project|event|entry"
            var kind = "task"
            if let m = t.captures("^(?:a |an )?("+types+")\\s*(?::|called|named|for|to)?\\s+(.+)$") {
                kind = m[1].folded; t = m[2]
            } else if let m = t.captures("^(.+)\\s+as (?:a |an )?("+types+")$") { kind = m[2].folded; t = m[1] }
            else if let m = t.captures("^(.+)\\s+("+types+")$") { kind = m[2].folded; t = m[1] }
            if !t.isEmpty { return .add(kind:kind,text:t.replacing(#"^["“]|["”]$"#)) }
        }
        if s.has(#"^(search|look up|find|check|look for|filter|show me)\b"#) {
            let term = s.replacing(#"^(?:search|look up|find|check|look for|filter|show me)(?:\s+for)?\s*"#)
            return term.isEmpty ? .inspect : .search(term)
        }
        if s.has(#"^(?:click|choose|run|press|select|open|go to|show|activate|menu|use)\b"#) || pre.isEmpty || hint == .control {
            let target = s.replacing(#"^(?:click|choose|run|press|select|open|go to|show|activate|menu|use)\s+"#).replacing(#"^(?:the\s+)?(?:menu\s+)?(?:item\s+)?"#)
            if target.isEmpty || target.has(#"^(?:controls|actions|commands|menu|buttons)$"#) { return .inspect }
            if target.folded != "open" { return .choose(target) }
        }
        return nil
    }
}

struct Planner {
    let catalog: Catalog

    private static func launch(_ app:DesktopApp, score:Int) -> Suggestion {
        Suggestion(.open(app),score,"app"+app.url.path,app.name,app.isBrowser ? "Browser" : "Application",
                   app:app.url,completion:app.name+" ")
    }

    func suggestions(_ input: String, local:LocalQuery, hint:Route? = nil, now:Date = Date()) -> [Suggestion] {
        let raw = input.clean
        guard !raw.isEmpty else { return [] }
        let single = raw.replacing(#"^(?:open|start|launch|activate|switch to|go to)\s+(?:my |the )?"#)
        // Resolve the complete name before classifying words like "Photos" or
        // "Password" as search scopes. Keep same-name installations selectable.
        if local.path == nil, !local.isFolderShortcut, !single.contains("/"), !single.hasPrefix(":"),
           !single.has(#"(?:^|\s)[@#]"#) {
            let key = single.norm
            let bundleName = single.lowercased().hasSuffix(".app") ? single.folded : nil
            let exact = catalog.apps.compactMap { app -> Suggestion? in
                if let bundleName, app.url.lastPathComponent.folded == bundleName {
                    return Self.launch(app,score:180)
                }
                guard local.filename == nil, app.names.contains(key),
                      !local.privateQuery || app.name.folded == single.folded else { return nil }
                return Self.launch(app,score:app.key == key ? 180 : 178)
            }
            if !exact.isEmpty { return exact.sorted { $0.score > $1.score } }
        }
        if local.privateQuery {
            if let passwords = catalog.exact("Passwords") {
                return [Suggestion(.open(passwords),50,"passwords","Open Passwords","Private search · Unlock in Passwords",app:passwords.url)]
            }
            return []
        }
        if local.path != nil || local.filename != nil {return []}
        if let folder=local.location,local.isFolderShortcut {
            return [Suggestion(.file(folder,protected:false),154,"folder:"+folder.path,
                               folder.lastPathComponent,"Open folder in Finder",icon:"folder",app:folder,completion:folder.path+"/")]
        }
        var rows = [Suggestion]()
        if local.focus == .file,local.kind == "image",let phrase = local.exactPhrase, phrase.norm.count >= 3 {
            rows.append(Suggestion(.scanImages,82,"ocr","Look for “\(phrase.limited(48))” inside images",
                                   "Choose a folder · Up to 150 local images · On-device text recognition",
                                   icon:"text.viewfinder",verb:"Choose folder"))
        }
        if local.focus == nil {
            for (app,score) in catalog.matching(single) {
                rows.append(Self.launch(app,score:score+16))
            }
        }
        let cleaned = raw.replacing(#"^(?:please|can you|could you|would you|pls)\s+"#)
        // "Meet Jamie tomorrow" is a calendar command. A mention of the
        // Meet app inside a web search or a message is not.
        let meet = cleaned.has(#"^meet\s+"#) && cleaned.has(Meeting.dayPattern)
        let isEvent = meet || cleaned.has(#"\b(?:calendar|meeting|meet with|schedule|set ?up|srtup|appointment|block|hold|event|call with)\b"#) || hint == .event
        if isEvent && !cleaned.has(#"^(?:google|ask|message|msg|dm|search|find|ping|check)\b"#) {
            if let meeting = Meeting.parse(cleaned,now:now) {
                rows.append(Suggestion(.event(meeting),155,"event",meeting.title,meeting.summary,icon:"calendar.badge.plus",
                                       app:catalog.exact("Calendar")?.url,verb:"Review"))
            } else if cleaned.has(#"\b(?:tmr+w?|tomorrow|today|\d{1,2}[ap]m|meeting with|appointment)\b"#) {
                rows.append(Suggestion(.info("Specify a future date and time, like tomorrow at 10am."),115,"date-needed","Choose a future date and time","For example, tomorrow at 10am for 30 minutes",icon:"calendar",verb:"Edit"))
            }
        }
        let mentions = catalog.mentioned(in:cleaned)
        // A task or search term may itself name several apps. Prefer the explicit
        // destination in "add ... to <app>" or "search for ... in <app>".
        var destination = mentions.first
        if let target = mentions.first(where:{ !$0.app.isBrowser && Grammar.addressedRequest($0) != nil }) {
            destination = target
        } else if cleaned.has(#"^(?:add|create|new|make|put|log|record|save|jot down|remind me to|find|look for|search|filter|show me)\s+"#),
           let target = mentions.first(where:{ $0.after.isEmpty && $0.before.has(#"\b(?:in|on|into|using|via|to|with)$"#) }) {
            destination = target
        } else if cleaned.has(#"^(?:msg|message|dm|text|tell|ping|send|write|compose)\s+"#),
                  let target = mentions.first(where:{ $0.before.has(#"\b(?:in|on|via|through|using)$"#) &&
                        !$0.before.has(#"\b(?:asking|saying|that|about|ask|to say)\b"#) }) {
            destination = target
        }
        let explicitSite = cleaned.captures(#"^(?:check|search|visit|browse|look up|open)\s+(\S+)\s+.+$"#).flatMap { Website.match($0[1]) }
        let compose = cleaned.has(#"^(?:msg|message|dm|text|ping|ask|prompt|add|create|send|tell|write|compose|post)\b"#)
            || destination.map { Grammar.addressedRequest($0) != nil } == true
        if compose || (local.focus != .clipboard && local.focus != .emoji) {
            if let match = destination, match.app.isBrowser,let target = Self.browserControl(match) {
                rows.append(Self.action(.choose(target),app:match.app))
            } else if let match = destination, !match.app.isBrowser, explicitSite == nil || match.before.isEmpty,
               catalog.exact(single) != match.app || Grammar.addressedRequest(match) != nil,
               !(match.before.isEmpty && match.after.isEmpty),
               !match.before.has(#"^(?:google|search the web|look up online)\b"#),
               !(isEvent && match.app.key == "calendar" && !match.before.isEmpty),
               let action = Grammar.ui(cleaned,match:match,hint:hint) {
                if case .message(let target,let body) = action,body.isEmpty,
                   target.hasPrefix("@") || target.hasPrefix("#"),target.norm.count >= 2,Executor.validDestination(target) {
                    rows.append(.lookup(target,app:match.app,body:"",score:138))
                } else {
                    rows.append(Self.action(action, app:match.app))
                }
                if case .choose(let term) = action,match.before.isEmpty,
                    !match.after.has(#"^(click|press|choose|menu|open|show|go to|use|select|run|activate)\b"#),
                    !term.isEmpty, !Privacy.sensitive(term) {
                    rows.append(Self.action(.search(term),app:match.app,score:115))
                }
            }
        }
        if !rows.contains(where:{$0.action.route == .message}),cleaned.has(Grammar.selectionFirst) ||
           (destination?.before.isEmpty == true && destination?.after.has(Grammar.selectionFirst) == true) {
            if let unscoped = Grammar.unscopedReference(cleaned) {return [unscoped]}
            return [Suggestion(.info("Choose one person or #channel."),155,"missing-recipient",
                               "Choose one person or #channel","Include a name and app, like “send this to Alex on Messenger”",
                               icon:"person.crop.circle.badge.questionmark",verb:"Edit")]
        }
        // A time inside a task or message belongs to its text. An explicit
        // destination must win over a tentative event parsed from that text.
        if rows.contains(where:{[.task,.message,.question].contains($0.action.route)}) {
            rows.removeAll { $0.action.route == .event || $0.row.id == "date-needed" }
        }
        if (!local.isPersonal || (cleaned.has(#"^(?:google|search the web|check twitter|check x)\b"#) && local.focus != .clipboard) ||
            (cleaned.has(#"^(?:open|go to)\b"#) && local.focus == nil && Website.address(single) != nil)) && !isEvent {
            rows += webRows(cleaned,mentions:mentions,appCommand:rows.contains { $0.score > 120 })
        }
        if cleaned.has(#"^(?:settings|preferences|onebar settings|onebar preferences)$"#) {
            rows.append(Suggestion(.preferences,160,"settings","onebar Settings","Clipboard, privacy and keyboard shortcuts",icon:"gearshape"))
        }
        return rows
    }

    static func browserControl(_ match:AppMatch) -> String? {
        let left = match.before.replacing(#"(?:^|\s)(?:in|on|using|with|via)$"#)
        let request = (left+" "+match.after).clean
        let term = request.replacing(#"^(?:open|show|enter|switch to|choose|click|press|activate|go to)\s+(?:in\s+)?(?:a |the )?"#)
        if term.has(#"^(?:private|incognito)(?: mode| window| browsing)?$"#) {return "New "+term.words[0].pretty+" Window"}
        if term.has(#"^(?:(?:new|reopen closed) (?:private |incognito )?(?:tab|window)|downloads|bookmarks|history|settings|preferences|extensions|developer tools|sidebar|zoom in|zoom out|full screen)$"#) {return term}
        if request.has(#"^(?:press|click|choose|menu)\b"#) {return term.replacing(#"^menu\s+"#)}
        return nil
    }

    static func action(_ request:UIRequest,app:DesktopApp,score:Int = 143) -> Suggestion {
        let action = Command.ui(app,request)
        let title:String, detail:String, verb:String
        switch request {
        case .ask(let feature,let prompt):
            title = feature.isEmpty ? "Ask \(app.name)" : "Ask \(feature.pretty) in \(app.name)"
            detail = prompt; verb = "Compose"
        case .message(let person,let text):
            let channel = person.hasPrefix("#")
            if person == "#" || person == "@" {
                title = (channel ? "Channels in " : "People in ") + app.name
                detail = channel ? "Type a channel name" : "Type a name or handle"
                verb = "Filter"
            } else {
                title = "Message \(person.pretty) in \(app.name)"
                detail = text.isEmpty ? (channel ? "Find channel" : "Find conversation") : text
                verb = text.isEmpty ? "Find" : "Review"
            }
        case .add(let kind,let text):
            title = "New \(kind) in \(app.name)"; detail = text; verb = "Compose"
        case .search(let query):
            title = "Search \(app.name)"; detail = query; verb = "Search"
        case .choose(let target):
            title = target.pretty; detail = "Find a control in \(app.name)"; verb = "Find"
        case .inspect:
            title = "\(app.name) actions"; detail = "Available controls in the front window"; verb = "Browse"
        case .history(let phrase):
            title = "Look in older clipboard history"; detail = phrase.isEmpty ? app.name : "\(app.name) · \(phrase)"
            verb = "Search"
        }
        let id = request.recipient.map { "message:"+$0.folded.replacing(#"^@"#) } ?? title
        return Suggestion(action,score,"ui:"+app.url.path+":"+id,title,detail,app:app.url,verb:verb)
    }

    private func webRows(_ raw:String, mentions:[AppMatch], appCommand:Bool) -> [Suggestion] {
        if appCommand {return []}
        if let direct = catalog.exact(raw.replacing(#"^(?:open|launch|start|activate|switch to)\s+"#)), direct.isBrowser { return [] }
        let specified = mentions.first { match in
            match.app.isBrowser && ((match.before.isEmpty && !match.after.isEmpty) ||
                match.before.has(#"(?:\s|^)(?:use|using|on|via|in|with|through|open in|browse in|using my)(?: the)?$"#) ||
                (!match.before.isEmpty && match.after.isEmpty && match.before.has(#"^(?:google|open|search|check)\b"#)))
        }
        var s = raw
        if let m = specified {
            let a = m.before.replacing(#"(?:^|\s)(in|with|via|using|on|through|use)(?: the)?$"#)
            s = (a + " " + m.after).clean.replacing(#"^(?:to\s+|:\s*)"#)
        }
        let browser = specified?.app
        let browserName = (browser ?? catalog.defaultBrowser)?.name ?? "Default browser"
        func row(_ target:WebDestination, _ score:Int, id:String = "web", completion:String? = nil) -> Suggestion {
            var detail = browserName
            if let host = target.officialHost { detail += " · Google → " + host }
            else if let name = target.search, target.follow != nil { detail += " · " + name }
            else if target.search == nil { detail += " · " + target.url.absoluteString }
            return Suggestion(.web(target),score,id,target.display,detail,icon:"globe",app:browser?.url,verb:target.search != nil && target.follow == nil ? "Search" : "Open",completion:completion)
        }
        let clean = s.replacing(#"^(?:open|visit|go to|browse|navigate to|take me to|launch)\s+"#)
        if let url = Website.address(clean) {
            let pref = clean.contains(".") || browser != nil || catalog.exact(clean) == nil
            return [row(WebDestination(url:url,browser:browser),pref ? 128 : 74)]
        }
        var rows = [Suggestion]()
        if s.isEmpty { return rows }
        if browser != nil || s.count >= 2 {
            for site in Website.known.filter({ $0.aliases.contains(where:{ $0.hasPrefix(clean.folded) }) }).prefix(3) {
                if let url = Website.address(site.host) {
                    rows.append(row(WebDestination(url:url,browser:browser),browser == nil ? 63 : 133,id:"site."+site.host,completion:(browser.map { $0.name + " " } ?? "")+site.host))
                }
            }
        }
        let webVerb = #"^(?:google(?: search(?: for)?)?|search(?: the web)?(?: for)?|look up|search online for|find on the web|web)\s+"#
        let explicit = s.has(webVerb)
        if let m = s.captures(#"^(?:check|search|look up|on|find on|show me|open|browse)?\s*([^\s]+)\s+(?:for\s+)?(.+)$"#),
           let site = Website.match(m[1]), site.host != "google.com", (catalog.exact(m[1]) == nil || browser != nil || s.has(#"^check\b"#)) {
            let q = m[2].replacing(#"^(?:what['’]?s|what is|whats)\s+(?:happening|going on|new)(?:\s+(?:with|around|in|on|about))?\s*"#).replacing(#"[?]+$"#)
            if !q.isEmpty { rows.append(row(WebDestination(url:Website.search(q,site:site),browser:browser,search:q),143,id:"search.site")) }
        } else if let m = s.captures(#"^(?:search|find|check|google|look up)\s+(.+?)\s+(?:on|in)\s+(\S+)$"#), let site = Website.match(m[2]) {
            rows.append(row(WebDestination(url:Website.search(m[1],site:site),browser:browser,search:m[1]),143,id:"search.scope"))
        }
        var query = s.replacing(webVerb)
        var follow: String?, host: String?
        if let m = query.captures(#"^(.+?)\s*(?:,?\s+(?:and|then|&|and then)\s+|,\s*)(?:open|visit|go to|show me|click)\s+(?:the\s+)?(.+)$"#) {
            query = m[1]; follow = m[2]
            let tokens = m[2].words
            host = Website.known.first { site in site.name.count > 1 && tokens.contains(site.name.folded) }?.host
            if host == nil { host = m[2].captures(#"\b([\w.-]+\.[a-z]{2,})\b"#)?[1].lowercased() }
        }
        if !query.isEmpty && !appCommand && !s.has(#"^(?:msg|dm|ask|message|send|add|compose|task|remind|create)\b"#) {
            let extra = (host.map { " site:" + $0 } ?? "") + (follow?.has(#"\b(?:announce|announcement|launch|release)\b"#) == true ? " launch" : "")
            let url = Website.search(query + extra)
            rows.append(row(WebDestination(url:url,browser:browser,search:query,follow:follow,officialHost:host),explicit || browser != nil ? 130 : 28))
        }
        return rows
    }
}
