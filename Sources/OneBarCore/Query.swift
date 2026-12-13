import Foundation
import UniformTypeIdentifiers

enum Route: String, CaseIterable, Codable {
    case app, control, web, message, question, task, event, clipboard, file, emoji, none
    var name: String {
        switch self {
        case .app: return "Apps"
        case .control: return "Controls"
        case .web: return "Web"
        case .message: return "Message"
        case .question: return "Ask"
        case .task: return "Task"
        case .event: return "Calendar"
        case .clipboard: return "Clipboard"
        case .file: return "Files"
        case .emoji: return "Emoji"
        case .none: return "Search"
        }
    }
}

struct LocalQuery {
    static let matchLimit = 48
    let raw: String
    var focus: Route?
    var source: String?
    var kind: String?
    var age: ClosedRange<Int>?
    var keyphrase: String
    var keywords: [String]
    var privateQuery: Bool
    var exactPhrase: String?
    var youtube = false
    var isPersonal = false
    var path: String?
    var filename: String?
    var location: URL?
    var isFolderShortcut = false
    var wantsContents = false
    var contentTerms:[String] {
        guard !privateQuery, path == nil, filename == nil, !isFolderShortcut,
              focus == nil || focus == .file, kind != "folder", kind != "link" else {return []}
        if let literal = exactPhrase?.norm, literal.count >= 3, literal.utf8.count <= 128 {return [literal]}
        var seen = Set<String>()
        let terms = keywords.filter { $0.count >= 2 && $0.utf8.count <= 80 && seen.insert($0).inserted }
        guard terms.count >= 2 || (focus == .file && (terms.first?.count ?? 0) >= 3) else {return []}
        return Array(terms.prefix(6))
    }
    var searchesCopiedImages:Bool {
        focus == .file && kind == "image" && location == nil && filename == nil && path == nil && !privateQuery && !contentTerms.isEmpty
    }
    var canAskJev: Bool {
        !privateQuery && focus != .emoji && focus != .clipboard && !wantsContents && path == nil && filename == nil && !raw.isEmpty && raw.count <= 420 &&
            SelectionReference.parse(raw) == nil && !raw.has(#"\b(?:contact|proof)\s*sheet\b"#) &&
            !(raw.has(#"\b(?:ask|tell|msg|message|send|add|create|prompt|dm|text|ping|post|share)\b"#) &&
              raw.has(#"\b(?:this|(?:the|my) (?:selected|current))\b"#))
    }

    // A typed filename should stay on this Mac even though "reel.mov" is also a
    // syntactically valid domain name. Explicit URLs and browser searches win.
    private static func localFilename(_ input: String, catalog: Catalog) -> String? {
        guard input.contains("."), !input.contains("/"), input.utf8.count <= 255,
              !input.has(#"^(?:google|web|search the web|visit|browse|check|ask|msg|dm|message|add|send|tell|put|make|new|create)\s+"#),
              !input.has(#"\b(?:clipboard|copied|pasted)\b"#) else { return nil }
        let name = input.replacing(#"^(?:open|show|find|locate|look for|files?|search for)\s+(?:the |my )?"#)
        let ext = (name as NSString).pathExtension.folded
        guard !ext.isEmpty, !["com","org","app","io","ai","net","dev","co","me","us","to","so","in","tv","cc","xyz","info","design","is","it","gg","fm"].contains(ext),
              let type = UTType(filenameExtension:ext), !type.isDynamic,
              type.conforms(to:.data) || type.conforms(to:.package) else {return nil}
        if name.contains(" "), let m = catalog.mentioned(in:name).first, m.app.isBrowser, m.before.isEmpty {return nil}
        return name
    }

    private static let folders = ["desktop","documents","downloads","pictures","movies","music","applications","home"]
    static func folder(_ name:String) -> URL {
        if name == "applications" { return URL(fileURLWithPath:"/Applications",isDirectory:true) }
        let home=FileManager.default.homeDirectoryForCurrentUser
        return name == "home" ? home : home.appendingPathComponent(name.pretty,isDirectory:true)
    }

    init(_ raw: String, catalog: Catalog, suggested: Route? = nil) {
        self.raw = raw.clean
        let input = raw.folded.clean
        // Quoted text is data, never an app, a date, or a type filter.
        let quote = input.has(#"^(?:emoji|emoticon|symbol)\b"#) ? nil : input.captures(#"["“]([^"”]{3,})["”]"#)
        let s = quote.map { input.replacing($0[0].re,with:" ") } ?? input
        privateQuery = Privacy.sensitive(raw)
        let symbolRequest = EmojiIndex.requestsSymbol(s) &&
            !s.has(#"\b(?:screenshots?|images?|files?|videos?|pdfs?|documents?)\b.*\b(?:says?|saying|with|containing|showing|mentions?)\b"#)
        // Some long, numbered shortcodes resemble credentials. Only accept a
        // complete, bundled name or shortcode here, never an arbitrary token.
        // Explicit symbols stay local, including ones called "credit card".
        if privateQuery && symbolRequest && EmojiIndex.shared.isKnown(EmojiIndex.term(s)) {
            privateQuery = false
        }
        var content = s
        let video = s.has(#"\b(?:videos?|vids?|movies?|(?:screen )?recordings?|footage|screencasts?|mp4|mov)\b|\bclips? (?:of|where|showing|that shows)\b"#)
        let body = s.has(#"\b(?:inside|contents? of|contain(?:s|ing)?|mentions?|mentioning|mentioned|talk(?:s|ing|ed) about|reads?|says?|saying|shows|showing|caption(?:ed)?|subtitles?|on screen|words?|text in|has the (?:phrase|line))\b"#)
        let pathText = raw.clean.replacing(#"^(?:open|show|find)\s+"#)
        if pathText.hasPrefix("/") || pathText.hasPrefix("~/") || pathText == "~" {
            path = pathText
            focus = .file
        }
        else if privateQuery { focus = .file }
        else if symbolRequest { focus = .emoji }
        else if s.has(#"\b(clipboard|(?:i |we )?(?:copied|pasted)|copy history|(?:did|do) (?:i|we) (?:just )?(?:copy|paste))\b|^clip:"#) ||
            (!video && s.has(#"\bclips?\b"#)) ||
            (s.has(#"^(?:(?:show|find|get)(?: me)? )?(?:the |that |last |latest |my |recent )*(?:[\p{L}\d.-]+ ){0,3}(?:links?|urls?) from "#) &&
             !s.has(#"^(?:search|google|open|browse|look up|ask|message|send|post|add|new|create)\b"#) &&
             catalog.sourcePrefix(in:s) != nil) { focus = .clipboard }
        else if s.has(#"\b(files?|pdfs?|docs?|folders?|spreadsheet|presentation|screenshots?|pictures?|meme|photos?|images?|downloads?|documents?|on (?:my )?(?:computer|mac|desktop))\b"#) { focus = .file }
        else if video && (body || quote != nil || s.has(#"\b(?:find|my|saved|downloaded|yesterday|today|recorded|recordings?|footage|where|(?:past|last) (?:week|month)|ago)\b"#)) { focus = .file }
        else if quote != nil && (s.isEmpty || s.has(#"^(?:show|find|locate|look for|search for)(?: me)?$"#)) {focus = .file}
        else if s.has(#"\b(?:search|look|find) (?:for .+ )?(?:inside|within)\b|\bfile contents\b"#) {focus = .file}
        if path == nil, !privateQuery,focus != .clipboard,focus != .emoji {
            let folders = Self.folders.joined(separator:"|")
            if let f = s.captures("^(?:(?:show|open|go to|visit) )?(?:my )?("+folders+")(?: folder)?$"),
               catalog.exact(f[1]) == nil || s.contains("folder") || s.contains("my ") {
                location = Self.folder(f[1]); focus = .file; isFolderShortcut = true
            } else if let f = s.captures("\\b(?:in|from|on) (?:my )?("+folders+")(?: folder)?$"),
                      !s.has(#"^(?:msg|message|add|new|ask|send|create|google)\b"#) {
                location = Self.folder(f[1]);focus = .file
                content = content.replacing(f[0].re+"$")
            }
        }
        if path == nil, !privateQuery, !isFolderShortcut, focus != .clipboard, focus != .emoji, quote == nil,
           let file = Self.localFilename(content, catalog:catalog) {
            filename = file
            focus = .file
        }
        if focus == nil, let suggested, [.clipboard,.file,.emoji].contains(suggested) { focus = suggested }
        if let quote {exactPhrase = quote[1].clean}
        if s.has(#"\b(?:last|yester)day\b"#) { age = 1...1 }
        else if s.has(#"\btoday\b"#) { age = 0...0 }
        else if s.has(#"\b(?:past|last)\s+week\b"#) { age = 1...14 }
        else if s.has(#"\b(?:past|last)\s+month\b"#) { age = 14...62 }
        else if let m = s.captures(#"\b(\d+)\s+(day|week|month|year)s? (?:back|ago)"#), let count = Int(m[1]), count < 1000 {
            let days = count * (["day":1,"week":7,"month":30,"year":365][m[2]] ?? 1)
            age = max(0,days - max(days/4,1))...(days + max(days/4,1))
        } else if s.has(#"\bmonths (?:back|ago)\b"#) { age = 30...730 }
        else if s.has(#"\byears (?:back|ago)\b"#) { age = 365...36500 }
        // Folder names such as "Pictures" describe the location, not a type filter.
        if content.has(#"\b(reference frames?|frames?|screenshots?|photos?|pictures?|images?|meme|png|jpg|heic)\b"#) { kind = "image" }
        if content.has(#"\b(?:links?|urls?|websites?|youtube|youtu\.be|vimeo)\b"#) { kind = "link" }
        else if content.has(#"\b(?:videos?|vids?|movies?|mov|mp4|recordings?|footage|screencasts?)\b|\bclips? (?:of|where|showing|that shows)\b"#) { kind = "movie" }
        else if content.has(#"\bpdfs?\b"#) { kind = "pdf" }
        else if content.has(#"\bfolders?\b"#) { kind = "folder" }
        youtube = s.has(#"\byoutube\b|youtu\.be"#)
        if focus == .clipboard {
            content = content.replacing(#"\b(?:what (?:did|do) (?:i|we) (?:just )?(?:copy|paste)|(?:the )?(?:last|latest|recent|most recent|previous) (?:thing|item)|(?:everything|something|thing|stuff) (?:that )?(?=(?:i |we )?(?:copied|pasted))|clips|urls)\b"#,with:" ")
                .replacing(#"\b(?:last|latest|recent|previous|most recent|just)\s+(?=(?:links?|urls?|copies|copied|pasted|images?|screenshots?)\b)"#,with:" ")
            if let match = catalog.sourcePrefix(in:s) {
                source = match.0.name
                content = content.replacing(match.1)
            } else if let m = s.captures(#"\b(?:copied from|from) ([\w.-]+)"#), !["a","my","last","the","yesterday","today","this","some","several","past"].contains(m[1]),Int(m[1]) == nil {
                source = m[1]
                content = content.replacing(m[0].re)
            }
        }
        if focus == .file, s.has(#"\b(?:last|latest|most recent) (?:files?|downloads?|documents?)\b"#) {
            content = content.replacing(#"\b(?:last|latest|most recent|downloads?)\b"#,with:" ")
        }
        isPersonal = privateQuery || focus != nil || s.has(#"\b(?:my|saved|wrote|bookmarked|wear(?:i)?ng|grade|remember|someone|downloaded)\b"#)
        content = content.replacing(#"\b((?:i |we )?(?:copied|pasted)|clip(?:board)?(?: history)?|files?|pictures?|photos?|images?|meme|screenshot[s]?|vid(?:eo)?s?|links?|folders?|pdfs?|youtube|url|documents?|saved|downloaded|today|yesterday|(?:\d+|some|a few|last|past|several)?\s*(?:day|week|month|year)s?(?: ago| back)?|(?:\d+)(?:th|st|nd|rd) grade)\b"#, with:" ")
        content = content.replacing(#"^(?:can you |please )?(?:find|show|locate|look for|search for|search|open|give me|where(?:'s| is))(?:\s+|$)(?:me )?"#)
        if privateQuery { content = content.replacing(#"\b(?:my|for|browser)\b"#,with:" ") }
        if focus == .file || focus == .clipboard {
            if exactPhrase == nil, let m = content.captures(#"\b(?:says?|saying|reads?|text(?:ed)?|caption(?:ed)?|(?:the )?words?)\s+(?!in\b|on\b|from\b)(.+)$"#) {
                exactPhrase = m[1].replacing(#"[?!.]+$"#)
            }
            wantsContents = !privateQuery && filename == nil && path == nil && !isFolderShortcut &&
                (body || quote != nil || kind == "image" || kind == "movie" || s.has(#"\b(?:about|had|with|in it)\b"#))
            if wantsContents {
                content = content.replacing(#"\b(?:inside|within|contents?(?: of)?|contain(?:s|ing)?|mentions?|mentioning|mentioned|talk(?:s|ing|ed) about|reads?|shows?|showing|said|had|has|have|in it|on screen|(?:the )?(?:text|words?|phrase|line|caption)|(?:screen )?recordings?|movies?|footage|screencasts?|docs?|subtitles?|where (?:he|she|they|we))\b"#,with:" ")
            }
            if video {content = content.replacing(#"\bclips?\b"#,with:" ")}
            if let quote {content += " " + quote[1]}
        }
        let drop = Set(["a","to","from","my","some","was","in","of","about","i","it","is","me","the","that","an","for","on","with","and","saying","says","please","its","this","where","at","back","wearng","wearing","called","named"])
        let tokens = content.words.filter { !drop.contains($0) }
        keywords = Array(tokens.prefix(10))
        keyphrase = (filename ?? exactPhrase ?? (focus == nil ? s : tokens.joined(separator:" "))).clean
        if focus == .emoji { keyphrase = EmojiIndex.term(s) }
    }
}

extension Catalog {
    func sourcePrefix(in s: String) -> (DesktopApp,String)? {
        guard s.contains("from ") || s.contains(" in ") || s.contains(" on ") else { return nil }
        let matches = mentioned(in:s).filter { $0.before.has(#"\b(?:from|in|on)$"#) }
        guard let match = matches.first(where:{$0.before.has(#"\bfrom$"#)}) ?? matches.first else {return nil}
        let start = s.index(s.startIndex,offsetBy:match.before.count)
        let end = s.index(s.endIndex,offsetBy:-match.after.count)
        return (match.app,#"\b(?:from|in|on)\s+"# + String(s[start..<end]).clean.re + #"\b"#)
    }
}

struct EmojiEntry: Equatable {
    let glyph: String
    let name: String
    let hasTone: Bool
}

/// Build the index once. At query time only look at postings for the requested
/// words. Search never splits a glyph into its constituent emoji.
final class EmojiIndex: @unchecked Sendable {
    static let shared = EmojiIndex()
    private(set) var entries = [EmojiEntry]()
    private var glyphs = [String:Int]()
    private var codes = [String:Int]()
    private var names = [String:Int]()
    private var phrases = [String:[Int:Int]]()
    private var words = [String:[Int:Int]]()
    private var corrections = [String:[String]]()
    private var prefixes = [String:[String]]()
    // Conversational names and Mac symbols missing or ambiguous in Unicode.
    private static let common: [String:String] = [
        "©":"copyright|intellectual property|copywrite", "®":"registered|registered trademark", "™":"trademark|tm",
        "❤":"heart|love", "👍":"thumbs up|like|approve", "👎":"thumbs down|dislike",
        "🙏":"pray|praying hands|thanks|thank you|please|high five", "🔥":"fire|lit",
        "😭":"sob|bawling|sobbing", "😢":"crying|sad|unhappy", "😂":"laugh|laugh cry|crying laughing|laughing tears|tears of laughter",
        "🤣":"rofl|rolling laughing", "😀":"happy", "😳":"embarrassed", "🙄":"eye roll|rolling eyes",
        "🫡":"salute|respect", "✅":"check|green check|checkmark|done|tick", "❌":"red x|cross mark",
        "🤦":"face palm|facepalm", "💀":"dead|skull", "🤷":"shrug|idk", "😎":"sunglasses face|deal with it",
        "🤯":"mind blown|mind blowing|exploding head", "👀":"look|side eye", "😆":"laughing face|haha",
        "🤌":"chef kiss|chef's kiss", "✌":"peace sign", "🎉":"celebration|celebrate", "🎁":"present",
        "💯":"hundred|100", "👋":"wave|hello|hi|bye", "✨":"sparkles", "⚡":"lightning bolt",
        "🎂":"cake", "🏳‍🌈":"pride flag|pride", "🇺🇸":"american flag", "🇬🇧":"british flag",
        "🚩":"red flag", "🎞":"film reel|movie reel", "🙃":"up side down",
        "⌘":"command|cmd", "⌥":"option|alt", "⇧":"shift", "⌃":"control|ctrl", "↩":"return|enter",
        "⌫":"delete|backspace", "⎋":"escape|esc", "⇥":"tab", "⇪":"caps lock", "°":"degree|degrees",
        "•":"bullet|bullet point", "…":"ellipsis", "—":"em dash", "–":"en dash", "±":"plus minus", "∞":"infinity sign"
    ]

    private static let marker = #"(?:emojis?|emoticons?|smileys?|emjois?|emojies|emojii|emojy|symbols?)"#
    static func requestsSymbol(_ s:String) -> Bool {
        if s.hasPrefix(":") {return true}
        if s.count == 1, let head = s.unicodeScalars.first,
           (head.properties.isEmoji && (head.value > 127 || s.unicodeScalars.count > 1)) || common[s] != nil {return true}
        return s.has(#"\b"# + marker + #"\b"#) && !s.has(#"\b(?:copied|pasted)\b"#)
    }

    static func term(_ s:String) -> String {
        // Keep the sign in +1 and -1, underscores in shortcodes, and the
        // punctuation of literal emoji until after the exact lookup.
        if s.hasPrefix(":") {
            if let m = s.captures(#"^:([+\w-]+)::skin[-_]tone[-_]([2-6]):$"#), let tone = Int(m[2]) {
                return m[1]+"_tone"+String(tone-1)
            }
            return s.replacing(#"^:|:$"#)
        }
        let verb = #"^(?:please\s+)?(?:find|show|give|copy|get|insert|paste)(?: me)?\s+(?:(?:the|a|an)\s+)?"#
        let request = s.replacing(verb)
        let leading = request.replacing(#"^(?:(?:the|a|an)\s+)?"# + marker + #"\b\s*:?\s*(?:(?:for|of)\s+)?"#)
        let term = leading != request ? leading : request.replacing(#"\s+"# + marker + #"[?!.]*$"#)
        return term
            .replacing(#"^keyboard\s+(?=(?:command|cmd|option|alt|shift|ctrl|control|escape|enter|return|tab|delete)\b)"#)
            .replacing(#"^:|:$"#)
    }

    private static func key(_ glyph:String) -> String {
        glyph.replacingOccurrences(of:"\u{fe0f}",with:"").replacingOccurrences(of:"\u{fe0e}",with:"")
    }

    init() {
        let root = AppResources.root.appendingPathComponent("Unicode")
        if let data = try? String(contentsOf:root.appendingPathComponent("emoji-test.txt"),encoding:.utf8) {
            for row in data.split(separator:"\n") where !row.hasPrefix("#") && row.contains("; fully-qualified") {
                guard let marker = row.firstIndex(of:"#") else {continue}
                let fields = row[row.index(after:marker)...].split(separator:" ",maxSplits:2)
                if fields.count == 3 { add(String(fields[0]),name:String(fields[2])) }
            }
        }
        for (glyph,aliases) in Self.common.sorted(by:{$0.key < $1.key}) {
            if glyphs[glyph] == nil { add(glyph,name:String(aliases.split(separator:"|")[0])) }
            for alias in aliases.split(separator:"|") {
                index(String(alias).norm,at:glyphs[glyph]!,full:132,word:95)
            }
        }
        if let data = try? String(contentsOf:root.appendingPathComponent("emoji-keywords.tsv"),encoding:.utf8) {
            for row in data.split(separator:"\n") where !row.hasPrefix("# ") {
                let parts = row.split(separator:"\t",omittingEmptySubsequences:false)
                guard parts.count == 3, let id = glyphs[Self.key(String(parts[0]))] else {continue}
                for raw in parts[1].split(separator:"|") {
                    let code = String(raw)
                    codes[code] = id
                    if code != "+1" && code != "-1" { index(code.norm,at:id,full:124,word:94) }
                }
                for raw in parts[2].split(separator:"|") where raw != "+1" && raw != "-1" {
                    index(String(raw).norm,at:id,full:84,word:82)
                }
            }
        }
        for word in words.keys {
            prefixes[String(word.prefix(2)),default:[]].append(word)
            if (4...24).contains(word.count) {
                for key in Self.deletions(word) { corrections[key,default:[]].append(word) }
            }
        }
    }

    private func add(_ glyph:String,name:String) {
        let id = entries.count
        glyphs[Self.key(glyph)] = id
        names[name.folded] = id
        entries.append(EmojiEntry(glyph:glyph,name:name.pretty,hasTone:glyph.unicodeScalars.contains { (0x1f3fb...0x1f3ff).contains($0.value) }))
        index(name.norm,at:id,full:138,word:104)
    }

    private func index(_ term:String,at id:Int,full:Int,word:Int) {
        guard !term.isEmpty else {return}
        if (phrases[term]?[id] ?? 0) < full { phrases[term,default:[:]][id] = full }
        // Natural compounds vary between spaced and closed spellings.
        if full >= 120 && term.contains(" ") {
            let compact = term.replacingOccurrences(of:" ",with:"")
            if (phrases[compact]?[id] ?? 0) < 119 {phrases[compact,default:[:]][id] = 119}
        }
        for piece in term.split(separator:" ") {
            let token = String(piece)
            if (words[token]?[id] ?? 0) < word {words[token,default:[:]][id] = word}
        }
    }

    private static func deletions(_ word:String) -> Set<String> {
        Set(word.indices.map { i in var s = word; s.remove(at:i); return s })
    }

    private func nearby(_ token:String) -> [String:Int] {
        // For a three-letter query allow a swap, never "joy" -> "boy".
        if token.count == 3 {
            var options = [String:Int]()
            for i in 0..<2 {
                var letters = Array(token)
                letters.swapAt(i,i+1)
                let word = String(letters)
                if words[word] != nil {options[word] = 1}
            }
            return options
        }
        guard (4...24).contains(token.count), token.allSatisfy(\.isLetter) else {return [:]}
        // Index one-character deletions for omissions, insertions, substitutions
        // and adjacent swaps. Longer words may tolerate a second mistake.
        let limit = token.count >= 7 ? 2 : 1
        let keys = Self.deletions(token)
        var candidates = Set(corrections[token] ?? [])
        for k in keys {
            if words[k] != nil {candidates.insert(k)}
            candidates.formUnion(corrections[k] ?? [])
        }
        if limit == 2 {candidates.formUnion(prefixes[String(token.prefix(2))] ?? [])}
        var closest = [String:Int]()
        for k in candidates where k != token && abs(k.utf8.count-token.utf8.count) <= limit {
            let distance = k.edits(to:token,limit:limit)
            if distance <= limit {closest[k] = distance}
        }
        return closest
    }

    func isKnown(_ term:String) -> Bool { codes[term] != nil || names[term] != nil }

    func search(_ q: LocalQuery, limit: Int = 5) -> [(EmojiEntry,Int)] {
        guard !q.privateQuery, limit > 0 else {return []}
        let explicit = q.focus == .emoji
        let raw = q.keyphrase.folded
        if let id = glyphs[Self.key(raw)] {return [(entries[id],150)]}
        if raw.isEmpty {
            return explicit ? ["👍","😂","🙏","🔥","🫡"].prefix(max(0,limit)).compactMap { glyph in
                glyphs[glyph].map { (entries[$0],90) }
            } : []
        }
        guard raw.utf8.count <= 128, explicit || raw.count >= 3 else {return []}
        let code = codes[raw]
        if let code, q.raw.hasPrefix(":") && q.raw.hasSuffix(":") || raw == "+1" || raw == "-1" {
            return [(entries[code],150)]
        }
        let term = raw.norm
        guard !term.isEmpty else {return []}
        let all = term.split(separator:" ").map(String.init)
        let useful = all.filter { !["a","of","on","with","and","in","the","for","to"].contains($0) }
        let tokens = useful.isEmpty ? all : useful
        let wantsTone = tokens.contains { $0.hasPrefix("tone") || $0 == "skin" }
        var scores = phrases[term] ?? [:]
        // Preserve significant punctuation (for example keycap: * vs #).
        if let name = names[raw] {scores[name] = 146}
        if let code { scores[code] = max(scores[code] ?? 0,126) }

        func combine(_ approximate:Bool) -> [Int:Int] {
            var result: [Int:Int]?
            for token in tokens {
                if Task.isCancelled {return [:]}
                var found = words[token] ?? [:]
                if approximate {
                    var alternatives = nearby(token)
                    if token.count >= 2 {
                        for k in prefixes[String(token.prefix(2))] ?? [] where k != token && k.hasPrefix(token) {alternatives[k] = 0}
                    }
                    for (word,distance) in alternatives {
                        let loss = distance == 0 ? 14 : 18 + 6*distance
                        for (id,weight) in words[word] ?? [:] {
                            let points = max(weight,phrases[word]?[id] ?? 0) - loss
                            if (found[id] ?? 0) < points {found[id] = points}
                        }
                    }
                }
                if let previous = result {
                    var next = [Int:Int]()
                    for (id,value) in previous { if let points = found[id] {next[id] = value + points} }
                    result = next
                } else { result = found }
                if result?.isEmpty == true {return [:]}
            }
            return result ?? [:]
        }

        var hits = combine(false)
        if explicit && scores.isEmpty && hits.isEmpty { hits = combine(true) }
        for (id,total) in hits {
            let score = total / tokens.count
            if (scores[id] ?? 0) < score {scores[id] = score}
        }
        return scores.compactMap { id,score -> (Int,Int)? in
            if entries[id].hasTone && !wantsTone && id != code && score < 124 {return nil}
            return (id,score)
        }.sorted { a,b in
            if a.1 != b.1 {return a.1 > b.1}
            if entries[a.0].name.count != entries[b.0].name.count {return entries[a.0].name.count < entries[b.0].name.count}
            return a.0 < b.0
        }.prefix(limit).map { (entries[$0.0],$0.1) }
    }
}
