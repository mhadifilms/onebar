import AppKit
import CryptoKit
import Security
import Vision
import ImageIO

struct Clip: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case text, link, image, file }
    let id: UUID
    let date: Date
    let source: String
    let kind: Kind
    let text: String
    var context: String
    var payload: Data?
    var format: String?
    var fileList: [URL]?
    init(_ text: String, kind: Kind = .text, source: String, date: Date = Date(), context: String = "",
         payload: Data? = nil, format: String? = nil, fileList: [URL]? = nil) {
        self.id = UUID(); self.text = text; self.kind = kind; self.source = source
        self.date = date; self.context = context; self.payload = payload; self.format = format; self.fileList = fileList
    }
    var title: String {
        if kind == .link, !context.isEmpty { return String(context.prefix(180)).replacing(#"\s+"#,with:" ") }
        if kind == .image { return context.isEmpty ? "Image" : String(context.prefix(180)).replacing(#"\s+"#,with:" ") }
        return String(text.prefix(180)).replacing(#"\s+"#,with:" ")
    }
    var digest: String {
        let data = payload ?? Data((fileList?.map(\.path).joined(separator:"\n") ?? text).utf8)
        return Data(SHA256.hash(data:data)).base64EncodedString()
    }
}

/// Normalize once for the whole index. Avoid per-item calendar work on date searches.
struct ClipSearch {
    let local: LocalQuery
    let phrase: String
    let source: String?
    let vector: Vector
    let interval: DateInterval?
    let imageQuery: ContentQuery?
    init(_ local: LocalQuery, vector: Vector, now: Date = Date()) {
        self.local = local; self.vector = vector
        phrase = local.keyphrase.norm
        source = local.source?.norm
        imageQuery = local.kind == "image" || local.exactPhrase != nil ? ContentQuery(local) : nil
        if let age = local.age {
            let calendar = Calendar.current
            let today = calendar.startOfDay(for:now)
            if let start = calendar.date(byAdding:.day,value:-age.upperBound,to:today),
               let end = calendar.date(byAdding:.day,value:1-age.lowerBound,to:today) {
                interval = DateInterval(start:start,end:end)
                return
            }
        }
        interval = nil
    }
}

struct IndexedClip {
    let id: UUID, digest: String
    let date: Date
    let title: String, source: String
    private let sourceKey: String, titleKey: String
    let category: Clip.Kind
    let index: String
    private let imageText: ContentPassage?
    var vector: Vector
    let bytes: Int
    init(_ item: Clip, size: Int = 0) {
        id = item.id; date = item.date; title = item.title; source = item.source; category = item.kind; bytes = size; digest = item.digest
        sourceKey = item.source.norm; titleKey = title.norm
        let type = item.kind.rawValue
        index = (String(item.text.prefix(4096)) + " " + item.context + " " + type).norm
        imageText = item.kind == .image ? ContentPassage(item.context,source:"Image") : nil
        vector = Potion.shared?.encode(index) ?? []
    }
    func displayTitle(for query:LocalQuery) -> String {
        guard let imageText else {return title}
        if imageText.text.count <= 80 {return title.isEmpty ? "Copied image" : title}
        return ContentQuery(query)?.best(in:[imageText])?.excerpt ?? title
    }
    func score(for q: LocalQuery, vector queryVector: Vector, now: Date = Date()) -> Int? {
        score(ClipSearch(q,vector:queryVector,now:now))
    }
    func score(_ search:ClipSearch) -> Int? {
        let q = search.local
        guard !q.privateQuery else { return nil }
        let pref = q.focus == .clipboard
        if q.searchesCopiedImages && category != .image {return nil}
        var points = 0
        if let src = search.source {
            guard !src.isEmpty,!sourceKey.isEmpty,sourceKey.contains(src) || src.contains(sourceKey) else { return nil }
            points += 19
        }
        if let age = search.interval {
            guard date >= age.start && date < age.end else { return nil }
            points += 14
        }
        if q.youtube {
            guard index.contains("youtube com") || index.contains("youtu be") || index.contains("youtube ") else { return nil }
            points += 30
        }
        if let kind = q.kind {
            let match = kind == category.rawValue || (category == .file && (kind == "image" ? index.has(#"\b(png|jpg|jpeg|heic|tiff|webp)\b"#) : index.contains(kind)))
            if match { points += 17 }
            else if pref { return nil }
        }
        if let query=search.imageQuery,let imageText {
            if let hit=query.best(in:[imageText]) {return hit.score+points}
            // An explicit phrase, unlike a broad request for old frames,
            // must match even if the source and copy date are right.
            let browsingFrames = pref && (q.age != nil || q.source != nil) &&
                q.keyphrase.has(#"^(?:reference )?frames?$"#)
            if !browsingFrames && (q.exactPhrase != nil || q.searchesCopiedImages || q.wantsContents && !q.keywords.isEmpty) {return nil}
        }
        let phrase = search.phrase
        if !phrase.isEmpty && index.contains(phrase) {
            // A word inside an old paragraph is a weaker match than an app prefix.
            // Keep verbatim sentences and explicit clipboard requests at the top.
            if !pref && !phrase.contains(" ") && titleKey != phrase {return 72 + points}
            return 146 + points
        }
        if !pref && phrase.count < 5 {return nil}
        let matched = q.keywords.reduce(0) { $0 + (index.contains($1) ? 1 : 0) }
        if matched > 0 && matched == q.keywords.count { return (pref ? 120 : 104) + points }
        let relevance = Weights.dot(search.vector,vector)
        let usefulFilter = q.age != nil || q.source != nil || q.youtube
        if pref && (usefulFilter || phrase.isEmpty || matched > 0 || relevance >= 0.34) {
            return 66 + points + matched*6 + Int(20*max(0,relevance))
        }
        if !pref && phrase.count >= 5 && matched >= 2 && matched*2 >= q.keywords.count { return 67 + matched }
        if !pref && phrase.count >= 5 && relevance > 0.57 { return 52 + Int(15*relevance) }
        return nil
    }
}

enum ClipSafety {
    static func excluded(_ formats: [String], source: String) -> Bool {
        if source.folded.has(#"password|bitwarden|keychain|authenticator|keepass|lastpass|dashlane|proton pass|^onebar$"#) { return true }
        return formats.contains { format in
            let f = format.lowercased()
            return ["concealed","transient","autogenerated","org.nspasteboard.private","password","sensitive","remote-clipboard","onebar.ignore"].contains(where:f.contains)
        }
    }
    static func allowed(_ c: Clip) -> Bool {
        guard c.source.utf8.count <= 512, c.text.utf8.count <= 96_000, (c.payload?.count ?? 0) <= 20_000_000,
              c.fileList?.contains(where:{!$0.isFileURL || Privacy.sensitive($0.lastPathComponent.norm)}) != true else { return false }
        let s = c.text + (c.context.isEmpty ? "" : "\n"+c.context)
        return !excluded([],source:c.source) && !Privacy.sensitive(s) && !s.has(#"\b(?:token|secret|access_token|signature|sig|auth|password|key|sessionid|code|X-Amz-Credential)=[^&\s]{6,}|(?:\b\d{4}[-\s]){2,}\d{4}\b|(?:\b(?:[a-z0-9]{4,6}-){1,2}[a-z0-9]{4,6}\b\s*){3,}"#)
    }
}

enum ClipKey {
    static func load(service:String = "com.mhadifilms.onebar.history") throws -> SymmetricKey {
        let query: [CFString:Any] = [kSecClass:kSecClassGenericPassword,kSecAttrService:service,
                                    kSecAttrAccount:"local-v1",kSecAttrSynchronizable:false]
        var fetch = query
        fetch[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(fetch as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, data.count == 32 { return SymmetricKey(data:data) }
        guard status == errSecItemNotFound else { throw OnebarError("Unlock your login keychain to use clipboard history.") }
        let key = SymmetricKey(size:.bits256)
        var add = query
        add[kSecValueData] = key.withUnsafeBytes { Data($0) }
        add[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(add as CFDictionary,nil) == errSecSuccess else { throw OnebarError("Clipboard key unavailable. No history was written.") }
        return key
    }
}

actor ClipboardVault {
    static let shared = ClipboardVault()
    static let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/onebar/History",isDirectory:true)
    private let directory: URL
    private var key: SymmetricKey?
    private var items = [IndexedClip]()
    private var loaded = false
    private var revision = 0
    private let maxCount: Int, maxBytes: Int
    init(directory: URL = ClipboardVault.directory, key: SymmetricKey? = nil, maxCount: Int = 3000, maxBytes: Int = 512_000_000) {
        self.directory = directory; self.key = key; self.maxCount = maxCount; self.maxBytes = maxBytes
    }
    private func url(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".clip") }
    private func getKey() throws -> SymmetricKey {
        if let key { return key }
        let k = try ClipKey.load()
        key = k
        return k
    }
    private func decode(_ data:Data) throws -> Clip {
        let box = try AES.GCM.SealedBox(combined:data)
        return try PropertyListDecoder().decode(Clip.self,from:AES.GCM.open(box,using:getKey()))
    }
    private func readIndex() throws {
        guard !loaded else { return }
        let fm = FileManager.default
        guard fm.fileExists(atPath:directory.path) else { loaded = true; return }
        let files = try fm.contentsOfDirectory(at:directory, includingPropertiesForKeys:[.fileSizeKey],options:.skipsHiddenFiles)
        for file in files where file.pathExtension == "clip" {
            guard let id = UUID(uuidString:file.deletingPathExtension().lastPathComponent),
                  let size = try? file.resourceValues(forKeys:[.fileSizeKey]).fileSize, size < 22_000_000 else { continue }
            _ = try getKey()
            autoreleasepool {
                if let data = try? Data(contentsOf:file), let item = try? decode(data), item.id == id, ClipSafety.allowed(item) {
                    items.append(IndexedClip(item,size:data.count))
                }
            }
        }
        items.sort { $0.date > $1.date }
        loaded = true
    }
    func insert(_ item: Clip) async throws {
        guard ClipSafety.allowed(item) else { return }
        try readIndex()
        var item = item
        if item.kind == .image, item.context.isEmpty, let image = item.payload {
            // The first Vision request can compile a device model. Release the vault
            // while it runs so other copies and searches remain responsive.
            let current = revision
            let recognized = await Task.detached(priority:.utility) { () -> String? in
                guard let thumb = ImageText.fromData(image,size:1600) else {return nil}
                return ImageText.read(thumb,labels:true)
            }.value
            guard let text = recognized, revision == current, !Task.isCancelled else { return }
            item.context = String(text.prefix(32_000))
            guard ClipSafety.allowed(item) else { return }
        }
        let hash = item.digest
        if items.contains(where:{ $0.digest == hash && $0.source == item.source && $0.date > item.date }) {return}
        let fm = FileManager.default
        try fm.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        var resource = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? resource.setResourceValues(values)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let box = try AES.GCM.seal(encoder.encode(item),using:getKey())
        guard let encrypted = box.combined, encrypted.count < maxBytes else { return }
        let path = url(item.id)
        try encrypted.write(to:path,options:.atomic)
        try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:path.path)
        let index = IndexedClip(item,size:encrypted.count)
        if let old = items.firstIndex(where:{$0.digest == index.digest && $0.source == index.source}) {
            let priorID = items.remove(at:old).id
            if priorID != item.id { try? fm.removeItem(at:url(priorID)) }
        }
        let position = items.firstIndex { $0.date <= index.date } ?? items.count
        items.insert(index,at:position)
        var bytes = items.reduce(0) { $0+$1.bytes }
        while items.count > maxCount || bytes > maxBytes {
            let old = items.removeLast()
            bytes -= old.bytes
            try? fm.removeItem(at:url(old.id))
        }
    }
    func preview(_ id:UUID) -> CGImage? {
        guard let c = try? fetch(id), c.kind == .image, let data = c.payload else {return nil}
        return ImageText.fromData(data,size:96)
    }
    func search(_ q:LocalQuery, limit: Int = 5) throws -> [(IndexedClip,Int)] {
        guard limit > 0, !q.privateQuery, !q.raw.isEmpty, q.focus != .emoji else { return [] }
        try Task.checkCancellation()
        try readIndex()
        guard !items.isEmpty else { return [] }
        let search = ClipSearch(q,vector:Potion.shared?.encode(q.keyphrase) ?? [])
        var candidates = [(IndexedClip,Int)]()
        for (i,item) in items.enumerated() {
            if i % 64 == 0 { try Task.checkCancellation() }
            guard let score = item.score(search) else {continue}
            // Items already arrive newest first. Keep only the best few matches.
            if candidates.count == limit && (candidates.last?.1 ?? score) >= score {continue}
            let index = candidates.firstIndex { $0.1 < score } ?? candidates.count
            candidates.insert((item,score),at:index)
            if candidates.count > limit {candidates.removeLast()}
        }
        return candidates
    }
    func fetch(_ id: UUID) throws -> Clip {
        let c = try decode(Data(contentsOf:url(id)))
        guard c.id == id else { throw OnebarError("Clipboard entry unavailable.") }
        return c
    }
    func remove(_ id: UUID) throws {
        try FileManager.default.removeItem(at:url(id)); items.removeAll { $0.id == id }
    }
    func clear() throws {
        revision &+= 1
        let fm = FileManager.default
        if fm.fileExists(atPath:directory.path) {
            for file in try fm.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil)
                where file.pathExtension == "clip" && UUID(uuidString:file.deletingPathExtension().lastPathComponent) != nil {
                try fm.removeItem(at:file)
            }
        }
        items = []
        loaded = true
    }
}

@MainActor final class ClipboardWatcher {
    private let pasteboard: NSPasteboard
    let vault:ClipboardVault
    var needsAccess:Bool { pasteboard.accessBehavior != .alwaysAllow }
    private let defaults:UserDefaults
    private let sourceName: () -> String
    init(pasteboard:NSPasteboard = .general,vault:ClipboardVault = .shared,defaults:UserDefaults = .standard,
         sourceName:@escaping () -> String = {NSWorkspace.shared.frontmostApplication?.localizedName ?? "Mac"}) {
        self.pasteboard = pasteboard; self.vault = vault; self.defaults = defaults; self.sourceName = sourceName
    }
    private var last = -1
    private var timer: Timer?
    private var asked = false
    var enteringKey=false {
        didSet {last=pasteboard.changeCount}
    }
    var problem: String?
    var paused: Bool {
        get { defaults.bool(forKey:"pauseHistory") }
        set { defaults.set(newValue,forKey:"pauseHistory"); last = pasteboard.changeCount }
    }
    var status: String {
        if paused { return "Clipboard history paused" }
        if let problem { return problem }
        switch pasteboard.accessBehavior {
        case .alwaysDeny, .ask: return "Allow pasting for onebar in System Settings"
        case .alwaysAllow: return "Clipboard history on"
        default: return "Allow pasting on your next copy"
        }
    }
    func start() {
        last = pasteboard.changeCount
        let t = Timer(timeInterval:0.55,repeats:true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        t.tolerance = 0.15
        RunLoop.main.add(t,forMode:.common)
        timer = t
    }
    func tick(manual: Bool = false) {
        let count = pasteboard.changeCount
        guard manual || count != last else { return }
        last = count
        guard !paused,!enteringKey else { return }
        if !manual && (pasteboard.accessBehavior == .alwaysDeny ||
                       (pasteboard.accessBehavior != .alwaysAllow && asked)) { return }
        let source = sourceName()
        let formats = (pasteboard.types ?? []).map(\.rawValue)
        guard !ClipSafety.excluded(formats,source:source) else { return }
        asked = true
        var entry: Clip?
        if formats.contains(NSPasteboard.PasteboardType.fileURL.rawValue),
           let files = pasteboard.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL], !files.isEmpty {
            entry = Clip(files.map(\.lastPathComponent).joined(separator:" · "),kind:.file,source:source,fileList:files)
        } else if let type = pasteboard.availableType(from:[.png,.init("public.jpeg"),.tiff]),
                  let bytes = pasteboard.data(forType:type), bytes.count <= 20_000_000,
                  CGImageSourceCreateWithData(bytes as CFData,nil) != nil {
            // Many browsers offer an image and its alt text together. Preserve
            // the actual image, but honor privacy signals in either flavor.
            for type in [NSPasteboard.PasteboardType.string,.URL] where pasteboard.types?.contains(type) == true {
                if let alt = pasteboard.string(forType:type),!ClipSafety.allowed(Clip(alt,source:source)) {return}
            }
            entry = Clip("",kind:.image,source:source,payload:bytes,format:type.rawValue)
        } else if let raw = pasteboard.string(forType:.string) ?? pasteboard.string(forType:.URL),
                  raw.utf8.count <= 96_000, !raw.clean.isEmpty {
            let text = raw.clean
            let link = text.has(#"^https?://\S+$"#)
            var title = link ? pasteboard.string(forType:.init("public.url-name")) ?? "" : ""
            if link && title.isEmpty,let html = pasteboard.string(forType:.html),html.utf8.count < 30_000,
               let anchor = html.captures(#"(?si)<a\b[^>]*>(.*?)</a>"#)?[1] {
                let display = anchor.replacing(#"<[^>]{0,500}>"#).replacingOccurrences(of:"&amp;",with:"&")
                if !display.has(#"^https?://"#) { title = display }
            }
            entry = Clip(raw,kind:link ? .link : .text,source:source,context:String(title.prefix(300)))
        }
        guard pasteboard.changeCount == count, let entry else { return }
        asked = false
        Task {
            do { try await vault.insert(entry); problem = nil }
            catch { problem = "Couldn’t save recent copies" }
        }
    }
    @discardableResult func restore(_ clip:Clip) -> Bool {
        pasteboard.clearContents()
        let success: Bool
        if let files = clip.fileList { success = pasteboard.writeObjects(files.map { $0 as NSURL }) }
        else if let data = clip.payload, let format = clip.format { success = pasteboard.setData(data,forType:.init(format)) }
        else { success = pasteboard.setString(clip.text,forType:.string) }
        last = pasteboard.changeCount
        return success
    }
    func copy(_ text:String) { _ = restore(Clip(text,source:"onebar")) }
    func currentCopyForPreview() throws -> SelectionContent { try SelectionContent.currentCopy(pasteboard) }
}
