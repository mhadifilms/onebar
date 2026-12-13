import Foundation
import AppKit
import UniformTypeIdentifiers
import CryptoKit

struct FileHit {
    let url: URL
    let score: Int
    let sensitive: Bool
    let modified: Date?
    var preview: CGImage? = nil
    var completion:String? = nil
    var evidence:String? = nil
    var source:ContentReader.Source? = nil
    var time:Double? = nil
    var row: Suggestion {
        if sensitive {
            let id = Data(SHA256.hash(data:Data(url.path.utf8))).base64EncodedString()
            let stamp = modified.map { " · " + $0.formatted(date:.abbreviated,time:.shortened) } ?? ""
            return Suggestion(.file(url,protected:true),score,"private:"+id,"Private file" + stamp,
                              "Authenticate to reveal in Finder",icon:"lock.fill",verb:"Unlock")
        }
        let folder = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        let date = modified.map { " · " + $0.formatted(.relative(presentation:.named)) } ?? ""
        var item = Suggestion(.file(url,protected:false),score,"file:"+url.path,url.lastPathComponent,
                              evidence ?? (folder+date),icon:"doc",app:url,completion:completion)
        item.contentSource=source
        if source?.file.revealOnly == true {item.row.verb="Reveal"}
        if source?.kind == .movie, let time {
            item.previewTime=time
            item.row.verb="Preview"
        }
        if let preview { item.row.thumbnail = NSImage(cgImage:preview,size:.zero) }
        return item
    }
}

struct FolderScan {
    var matches = [FileHit]()
    var openedFolder = false, limited = false
    var checked = 0
    var status: String {
        guard openedFolder else {return "Choose a readable local folder outside iCloud and Library."}
        let suffix = limited ? " · Limit reached" : ""
        guard checked > 0 else {return "No eligible filenames checked" + suffix}
        let label = checked == 1 ? "name" : "names"
        return "\(matches.count) found · \(checked) \(label) checked" + suffix
    }
}

@MainActor final class Spotlight {
    private var active: NSMetadataQuery?
    private var observers = [NSObjectProtocol]()
    private var deadline: Task<Void,Never>?
    private var fallback: Task<Void,Never>?
    private var generation = 0
    private(set) var running = false
    func stop() {
        generation &+= 1
        fallback?.cancel(); fallback = nil
        deadline?.cancel(); deadline = nil
        finishMetadata()
        running = false
    }
    private func finishMetadata() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        active?.stop(); active = nil
    }

    nonisolated static func terms(_ q: LocalQuery) -> [String] {
        if !q.privateQuery, let name = q.filename {return [name]}
        if recentFiles(q) {return []}
        var terms = q.keywords
        if let phrase = q.exactPhrase { terms = [phrase] + terms.filter { !phrase.words.contains($0) } }
        if q.privateQuery {
            // Never pass an actual secret to the metadata service, even on the local machine.
            let safe = q.raw.words.filter { ["recovery","codes","backup","password","passwords","security","emergency","credentials","keys","authenticator","rescue"].contains($0) }
            guard !safe.isEmpty else { return [] }
            terms = Array(Set([safe.joined(separator:" "), safe.first!])).sorted { $0.count > $1.count }
            if safe.contains("codes") && safe.contains(where:{["recovery","rescue","backup","emergency"].contains($0)}) {
                terms += ["backup","recovery","emergency","rescue"].filter { !terms.contains($0) }
            }
        }
        return Array(terms.filter { $0.utf8.count >= 2 && $0.utf8.count <= 90 }.prefix(6))
    }

    nonisolated static func recentFiles(_ q:LocalQuery) -> Bool {
        !q.privateQuery && q.focus == .file && (q.raw.has(#"^(?:(?:find|my|recent|show|show my) )?(?:recent )?(?:files?|docs?|documents?)$"#) ||
           (q.kind == nil && q.keywords.isEmpty && q.raw.has(#"\b(?:last|most recent|latest) (?:files?|documents?|downloads?)\b"#)) ||
           (q.location != nil && q.keywords.isEmpty && q.kind == nil))
    }

    nonisolated static func matchesPrivateName(_ name:String, query q:LocalQuery, descriptors:[String]? = nil) -> Bool {
        let safeTerms = descriptors ?? terms(q)
        let compact = name.norm.replacingOccurrences(of:" ",with:"")
        guard q.privateQuery,!safeTerms.isEmpty,
              safeTerms.contains(where:{ compact.contains($0.replacingOccurrences(of:" ",with:"")) }) else {return false}
        // Identity qualifiers never leave this process. A search for a named app
        // must not turn into a page of unrelated recovery documents.
        let more = q.keywords.filter { word in
            word.count > 1 && !["the","for","browser","account","mac","app","code","my"].contains(word)
                && !safeTerms.contains(where:{$0.words.contains(word)})
        }
        if more.isEmpty { return true }
        let words = name.words
        return more.allSatisfy { id in
            words.contains(id) || safeTerms.contains { descriptor in
                let suffix = descriptor.replacingOccurrences(of:" ",with:"")
                return words.contains { $0.hasPrefix(id+suffix) || $0.hasSuffix(suffix+id) }
            }
        }
    }

    nonisolated static func matchesCaptionHints(_ metadata:String, query q:LocalQuery) -> Bool {
        guard q.kind == "image", let caption = q.exactPhrase else {return true}
        let words = Set(metadata.words)
        if !caption.norm.isEmpty && metadata.norm.contains(caption.norm) {return true}
        let hints = q.keywords.filter { !caption.words.contains($0) && $0.count >= 3 }
        return !hints.isEmpty && hints.allSatisfy(words.contains)
    }

    // Spotlight can match across punctuation, e.g. "parsec" in "cssparse.css".
    // Apply these relevance rules only while blending files into general search.
    nonisolated static func relevant(_ url:URL, query q:LocalQuery) -> Bool {
        guard q.focus == nil, q.path == nil, q.location == nil, q.filename == nil else { return true }
        let path = url.path.lowercased()
        if ["/pkg/mod/","/site-packages/","/dist-packages/","/__pycache__/",
            "/wp-content/plugins/","/vendor/","/build/intermediates/"].contains(where:path.contains) { return false }
        if ["pyc","pyo","o","dylib","swiftmodule","class"].contains(url.pathExtension.lowercased()) { return false }
        guard q.keywords.count == 1, let term = q.keywords.first, term == q.raw.folded else { return true }
        let name = url.deletingPathExtension().lastPathComponent
        if name.words.contains(where:{ $0.hasPrefix(term) }) { return true }
        // Preserve word starts in CamelCase filenames.
        return name.replacingOccurrences(of:#"([a-z])([A-Z])"#,with:"$1 $2",options:.regularExpression)
            .words.contains(where:{ $0.hasPrefix(term) })
    }

    nonisolated static func allowed(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let p = url.standardizedFileURL.path
        if p.split(separator:"/").contains(where:{$0.hasPrefix(".")}) { return false }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let library = home+"/Library/"
        if p.hasPrefix(library) && !p.hasPrefix(library+"CloudStorage/") && !p.hasPrefix(library+"Mobile Documents/") { return false }
        if ["app","kext","bundle","pkg","command","dmg","sh","scpt","workflow","terminal","webloc","inetloc","url","tool","action","shortcut","mobileconfig","applescript","zsh","bash","fish","exe",
            "musiclibrary","photoslibrary","tvlibrary","imovielibrary","fcpbundle","photolibrary","aplibrary","keychain","keychain-db","p12","pem"].contains(url.pathExtension.lowercased()) {return false}
        // No media-library permission is needed for ordinary Finder documents.
        if p.hasPrefix(home+"/Music/Music/") || p == home+"/Music/Music" || p.hasPrefix(home+"/Music/iTunes/") {return false}
        return !["/node_modules/","/DerivedData/","/Caches/","/Contents/",".photoslibrary/","/Pods/","/vendor/bundle/"].contains(where:p.contains)
    }
    nonisolated static func safeToOpen(_ url:URL) -> Bool {
        guard allowed(url),url.resolvingSymlinksInPath().standardizedFileURL.path == url.standardizedFileURL.path,
              let attrs = try? url.resourceValues(forKeys:[.isRegularFileKey,.isAliasFileKey,.isDirectoryKey,.isPackageKey,.isExecutableKey]),
              attrs.isAliasFile != true else { return false }
        if attrs.isDirectory == true { return attrs.isPackage != true }
        var st=stat()
        return attrs.isRegularFile == true && attrs.isExecutable != true &&
            lstat(url.path,&st)==0 && st.st_mode & S_IFMT == S_IFREG && st.st_mode & 0o6111 == 0
    }
    static func predicate(_ q:LocalQuery, terms:[String]) -> NSPredicate {
        if !q.privateQuery,let name = q.filename {
            return NSPredicate(format:"kMDItemFSName LIKE[cd] %@", "*"+name.replacing(#"[*?\\]"#)+"*")
        }
        let kind: [String:String] = ["image":"public.image","movie":"public.movie","pdf":"com.adobe.pdf","folder":"public.folder"]
        var all = [NSPredicate]()
        if recentFiles(q) {
            all.append(NSPredicate(format:"kMDItemContentTypeTree == %@", "public.content"))
            all.append(NSPredicate(format:"kMDItemFSContentChangeDate >= %@",Date().addingTimeInterval(-31*86400) as NSDate))
        }
        else if let type = kind[q.kind ?? ""] { all.append(NSPredicate(format:"kMDItemContentTypeTree == %@",type)) }
        else { all.append(NSPredicate(format:"kMDItemContentTypeTree != %@", "com.apple.application-bundle")) }
        if !terms.isEmpty {
            let attributes = q.privateQuery ? ["kMDItemFSName","kMDItemDisplayName"] :
                ["kMDItemFSName","kMDItemDisplayName","kMDItemTitle","kMDItemKeywords","kMDItemDescription"]
            let strict = terms.map { term -> NSPredicate in
                NSCompoundPredicate(orPredicateWithSubpredicates:attributes.map {
                    NSPredicate(format:"%K LIKE[cd] %@",$0,"*" + term.replacing(#"[*?\\]"#) + "*")
                })
            }
            var branches: [NSPredicate] = [strict.count == 1 ? strict[0] : NSCompoundPredicate(andPredicateWithSubpredicates:strict)]
            if !q.privateQuery {
                if !q.contentTerms.isEmpty {
                    // Spotlight indexes tokens. A single wildcarded sentence misses
                    // remembered words on different lines, or in a different order.
                    let words=q.contentTerms.flatMap(\.words)
                    let body=words.prefix(10).map { NSPredicate(format:"kMDItemTextContent ==[cd] %@", $0) }
                    if !body.isEmpty {branches.append(body.count == 1 ? body[0] : NSCompoundPredicate(andPredicateWithSubpredicates:body))}
                }
                if q.exactPhrase != nil { branches.append(strict[0]) }
                if q.kind == "image",terms.count >= 2 {
                    let hints = terms.filter { $0.count >= 3 && $0 != "grade" }
                    for hint in hints.prefix(3) {
                        branches.append(NSPredicate(format:"kMDItemFSName LIKE[cd] %@", "*"+hint.replacing(#"[*?\\]"#)+"*"))
                    }
                }
            } else { branches = strict }
            all.append(branches.count == 1 ? branches[0] : NSCompoundPredicate(orPredicateWithSubpredicates:branches))
        }
        if let age = q.age {
            let start = Calendar.current.startOfDay(for:Date())
            let from = Calendar.current.date(byAdding:.day,value:-age.upperBound,to:start)!
            let through = Calendar.current.date(byAdding:.day,value:1-age.lowerBound,to:start)!
            all.append(NSPredicate(format:"kMDItemFSContentChangeDate >= %@ AND kMDItemFSContentChangeDate < %@",from as NSDate,through as NSDate))
        }
        return all.count == 1 ? all[0] : NSCompoundPredicate(andPredicateWithSubpredicates:all)
    }

    /// Shared by interactive path completion and filename search. Reading directory
    /// entries does not require opening the files or building a second file index.
    nonisolated static func enumerate(_ roots:[URL],depth:Int,limit:Int,seconds:Double,protectedNames:Bool = false,locations:SearchLocations = SearchLocations(),forDecoding:Bool=false,
                                              match:(URL,URLResourceValues)->Int?) -> FolderScan {
        let keys:Set<URLResourceKey> = [.isRegularFileKey,.isDirectoryKey,.isSymbolicLinkKey,.isAliasFileKey,
            .isPackageKey,.contentModificationDateKey,.isExecutableKey,.isHiddenKey,.volumeIsLocalKey,.isUbiquitousItemKey,.fileSizeKey]
        let started = ProcessInfo.processInfo.systemUptime
        var left = limit, scan = FolderScan()
        let options:FileManager.DirectoryEnumerationOptions = depth == 1
           ? [.skipsHiddenFiles,.skipsPackageDescendants,.skipsSubdirectoryDescendants]
           : [.skipsHiddenFiles,.skipsPackageDescendants]
        for directory in roots {
            let root = directory.standardizedFileURL
            guard !Task.isCancelled, left > 0, root.isFileURL, !locations.isExcluded(root), allowed(root),
                  FileManager.default.isReadableFile(atPath:root.path),
                  root.resolvingSymlinksInPath().path == root.path,
                  let info = try? root.resourceValues(forKeys:keys),info.isDirectory == true,info.isAliasFile != true,
                  info.isPackage != true,info.isHidden != true,info.volumeIsLocal != false,
                  depth == 1 || (info.isUbiquitousItem != true && !root.path.contains("/Library/") &&
                    !["/","/Users","/Applications",FileManager.default.homeDirectoryForCurrentUser.path].contains(root.path)),
                  let iterator = FileManager.default.enumerator(at:root,includingPropertiesForKeys:Array(keys),options:options) else { continue }
            scan.openedFolder = true
            while let file = iterator.nextObject() as? URL {
                if Task.isCancelled {return FolderScan()}
                if left <= 0 || ProcessInfo.processInfo.systemUptime - started > seconds {scan.limited = true;left = 0;break}
                left -= 1
                guard !locations.isExcluded(file),let attributes = try? file.resourceValues(forKeys:keys),attributes.isSymbolicLink != true,
                      attributes.isAliasFile != true,attributes.isHidden != true,attributes.isPackage != true,
                      attributes.volumeIsLocal != false,depth == 1 || attributes.isUbiquitousItem != true else {
                    iterator.skipDescendants();continue
                }
                let folder = attributes.isDirectory == true
                if folder {
                    if iterator.level >= depth { iterator.skipDescendants() }
                    if !allowed(file) || (!protectedNames && Privacy.sensitiveFilename(file)) ||
                        (depth > 1 && ["library","node_modules","deriveddata","pods","caches","contents",".git"].contains(file.lastPathComponent.lowercased())) {
                        iterator.skipDescendants(); continue
                    }
                    if protectedNames {continue}
                } else {
                    guard attributes.isRegularFile == true else {continue}
                    if attributes.isExecutable == true {
                        guard forDecoding,let kind=ContentReader.Kind(file),kind == .image || kind == .movie else {continue}
                    }
                }
                guard allowed(file) else {continue}
                scan.checked += 1
                guard let score = match(file,attributes), protectedNames || folder || !Privacy.sensitiveFilename(file) else {continue}
                let next = folder ? (file.path as NSString).abbreviatingWithTildeInPath + "/" : nil
                scan.matches.append(FileHit(url:file,score:score,sensitive:protectedNames,modified:attributes.contentModificationDate,completion:next))
            }
        }
        return scan
    }

    nonisolated static func pathMatches(_ path:String,locations:SearchLocations = SearchLocations()) -> [FileHit] {
        guard !path.hasPrefix("//"),!path.split(separator:"/").contains(".."),!Privacy.sensitive(path) else {return []}
        let url = URL(fileURLWithPath:(path as NSString).expandingTildeInPath,isDirectory:path.hasSuffix("/"))
        guard !locations.isExcluded(url) else {return []}
        let permitted = [FileManager.default.homeDirectoryForCurrentUser.path,"/Users/Shared","/Volumes","/Applications"]
        if path == "~" {return [FileHit(url:url,score:165,sensitive:false,modified:nil,completion:"~/")]}
        let trailing = path.hasSuffix("/")
        let parent = trailing ? url : url.deletingLastPathComponent()
        let p = parent.standardizedFileURL.path
        guard permitted.contains(where:{p == $0 || p.hasPrefix($0+"/")}) else {return []}
        let fragment = trailing ? "" : url.lastPathComponent.folded
        let hits = enumerate([parent],depth:1,limit:2000,seconds:0.6,locations:locations) { file,_ in
            let name = file.lastPathComponent.folded
            guard fragment.isEmpty || name.contains(fragment) else {return nil}
            return name == fragment ? 170 : name.hasPrefix(fragment) ? 122 : 90
        }
        return Array(hits.matches.sorted {a,b in
            if a.score != b.score {return a.score > b.score}
            return a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
        }.prefix(LocalQuery.matchLimit))
    }

    nonisolated static func folders(for q:LocalQuery) -> [URL] {
        guard !q.privateQuery,q.focus == .file,q.path == nil,!q.isFolderShortcut else {return []}
        if let location = q.location {
            let path = location.standardizedFileURL.path
            guard ![FileManager.default.homeDirectoryForCurrentUser.path,"/Applications","/"].contains(path) else {return []}
            return [location]
        }
        guard q.filename != nil else {return []}
        // Recursing over ~/Music can prompt for Apple Music access on some OS
        // versions even before a match. Only Pictures is searched implicitly.
        return [LocalQuery.folder("pictures")]
    }

    nonisolated static func names(_ q:LocalQuery,in folders:[URL],terms:[String],locations:SearchLocations = SearchLocations()) -> [FileHit] {
        guard !q.privateQuery,!terms.isEmpty,!folders.isEmpty else {return []}
        return scanNames(q,in:folders,terms:terms,locations:locations).matches
    }

    nonisolated static func offersFolder(_ q:LocalQuery) -> Bool {
        guard q.focus == .file, q.path == nil, !q.isFolderShortcut, !terms(q).isEmpty else {return false}
        if q.privateQuery {return !q.raw.has(#"^(?:open )?passwords?$"#)}
        return q.kind != "image" || (q.exactPhrase?.norm.count ?? 0) < 3
    }

    /// Only called after an explicit folder choice. The normal fallback above
    /// never visits private matches. These are always locked, including ⌥Return.
    nonisolated static func selectedFolder(_ folder:URL,query q:LocalQuery,locations:SearchLocations = SearchLocations()) -> FolderScan {
        guard offersFolder(q) else {return FolderScan()}
        var result = scanNames(q,in:[folder],terms:terms(q),locations:locations)
        if result.matches.count > LocalQuery.matchLimit {result.limited = true}
        result.matches = merged([],result.matches)
        return result
    }

    nonisolated private static func scanNames(_ q:LocalQuery,in folders:[URL],terms:[String],locations:SearchLocations) -> FolderScan {
        let now = Calendar.current.startOfDay(for:Date())
        let wanted = q.keyphrase.norm
        let type: UTType? = ["image":UTType.image,"movie":.movie,"pdf":.pdf,"folder":.folder][q.kind ?? ""]
        let words = terms.map(\.norm).filter { !$0.isEmpty }
        guard !words.isEmpty else {return FolderScan()}
        return enumerate(folders,depth:4,limit:2500,seconds:0.6,protectedNames:q.privateQuery,locations:locations) { file,info in
            if q.privateQuery {
                let stem = file.deletingPathExtension().lastPathComponent
                guard matchesPrivateName(stem,query:q,descriptors:terms) else {return nil}
                return 150
            }
            let name = file.lastPathComponent.folded
            if let filename = q.filename {
                guard name.contains(filename) else {return nil}
            } else {
                let norm = name.norm
                if q.exactPhrase != nil && q.kind == "image" {
                    guard matchesCaptionHints(norm,query:q) else {return nil}
                } else if !words.allSatisfy(norm.contains) {return nil}
                if let type {
                    let actual:UTType? = info.isDirectory == true ? .folder : UTType(filenameExtension:file.pathExtension)
                    guard actual?.conforms(to:type) == true else {return nil}
                }
            }
            if let age = q.age {
                guard let date = info.contentModificationDate,
                      let days = Calendar.current.dateComponents([.day],from:Calendar.current.startOfDay(for:date),to:now).day,age.contains(days) else {return nil}
            }
            if name == q.filename {return 168}
            let stem = file.deletingPathExtension().lastPathComponent.norm
            return stem == wanted ? 143 : stem.hasPrefix(wanted) ? 119 : 94
        }
    }

    nonisolated static func merged(_ system:[FileHit],_ direct:[FileHit]) -> [FileHit] {
        var seen = Set<String>()
        let hits = (direct + system).sorted {
            $0.score == $1.score ? ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) : $0.score > $1.score
        }
        return Array(hits.filter {seen.insert($0.url.standardizedFileURL.path).inserted}.prefix(LocalQuery.matchLimit))
    }

    func search(_ q:LocalQuery, locations:SearchLocations = SearchLocations(), update:@escaping ([FileHit])->Void) {
        stop()
        if let path = q.path, !q.privateQuery {
            running = true
            deadline = Task { @MainActor in
                let job = Task.detached(priority:.userInitiated) {Self.pathMatches(path,locations:locations)}
                let items = await withTaskCancellationHandler(operation:{await job.value},onCancel:{job.cancel()})
                if Task.isCancelled {return}
                self.running = false; self.deadline = nil; update(items.filter{!locations.isExcluded($0.url)})
            }
            return
        }
        if let location=q.location,locations.isExcluded(location) {update([]);return}
        let terms = Self.terms(q)
        guard q.focus != .emoji, q.focus != .clipboard,
              (!terms.isEmpty || (!q.privateQuery && q.kind != nil) || Self.recentFiles(q)), q.raw.count >= 2 else { update([]); return }
        let query = NSMetadataQuery()
        query.notificationBatchingInterval = 0.07
        let extras=locations.included.filter { !locations.isExcluded($0) && !SearchLocations.contains(locations.home,$0) }
        query.searchScopes = q.location.map { [$0] as [Any] } ?? ([NSMetadataQueryUserHomeScope] as [Any] + extras)
        query.predicate = Self.predicate(q,terms:terms)
        query.sortDescriptors = [NSSortDescriptor(key:"kMDItemFSContentChangeDate",ascending:false)]
        self.active = query; running = true
        let stamp = generation
        let folders = terms.isEmpty ? [] : Self.folders(for:q)
        var metadata = [FileHit](), local = [FileHit]()
        var metadataDone = false, localDone = folders.isEmpty
        let publish: (Bool)->Void = { [weak self] timeout in
            guard let self,self.generation == stamp,self.running else {return}
            let matches = Self.merged(metadata,local.filter{!locations.isExcluded($0.url)})
            if timeout || (metadataDone && localDone) { self.stop() }
            update(matches)
        }
        if !folders.isEmpty {
            fallback = Task { @MainActor [weak self] in
                let job = Task.detached(priority:.utility) {Self.names(q,in:folders,terms:terms,locations:locations)}
                let hits = await withTaskCancellationHandler(operation:{await job.value},onCancel:{job.cancel()})
                guard !Task.isCancelled,let self,self.generation == stamp else {return}
                local = hits; localDone = true; self.fallback = nil
                publish(false)
            }
        }
        let read: (Bool)->Void = { [weak self,weak query] done in
            guard let self, let query,self.generation == stamp, self.active === query else { return }
            query.disableUpdates()
            var found = [FileHit]()
            var seen = Set<URL>()
            let key = q.keyphrase.norm
            let bodyTerms = q.contentTerms
            let vector = !q.privateQuery && terms.count > 1 ? Potion.shared?.encode(key) : nil
            for i in 0..<min(query.resultCount,400) {
                guard let item = query.result(at:i) as? NSMetadataItem, let path = item.value(forAttribute:"kMDItemPath") as? String else { continue }
                let url = URL(fileURLWithPath:path,isDirectory:false)
                guard !locations.isExcluded(url), Self.allowed(url), Self.relevant(url,query:q), seen.insert(url).inserted else { continue }
                let n = url.deletingPathExtension().lastPathComponent.norm
                if q.privateQuery && !Self.matchesPrivateName(n,query:q,descriptors:terms) {continue}
                // Spotlight can match a body without returning its text. Only
                // identify that branch when metadata could not explain the hit.
                var bodyMatch = false
                if !bodyTerms.isEmpty && !terms.allSatisfy({ n.contains($0) }) {
                    let visible = (n + " " + ["kMDItemDisplayName","kMDItemTitle","kMDItemDescription","kMDItemKeywords"].compactMap { k -> String? in
                        let v = item.value(forAttribute:k)
                        return (v as? String) ?? (v as? [String])?.joined(separator:" ")
                    }.joined(separator:" ")).folded
                    let hintOnly = q.kind == "image" && terms.count >= 2 && terms.contains { n.contains($0) }
                    bodyMatch = !hintOnly && !terms.allSatisfy { visible.contains($0) }
                        && !(q.exactPhrase.map { visible.contains($0) } ?? false)
                    if !bodyMatch && !Self.matchesCaptionHints(visible,query:q) {continue}
                }
                var score = q.focus == .file ? 86 : 43
                if let name=q.filename,url.lastPathComponent.folded == name.folded { score += 78 }
                else if !key.isEmpty && n == key { score += 51 }
                else if !key.isEmpty && n.contains(key) { score += 32 }
                else if n.hasPrefix(terms.first ?? "") { score += 18 }
                score += terms.filter { n.contains($0) }.count * 6
                if let vector, found.count < 48, let fileVector = Potion.shared?.encode(n) {
                    score += Int(12 * max(0,Weights.dot(vector,fileVector)))
                }
                if q.privateQuery { score += 60 }
                // Spotlight can confirm the words without exposing a passage
                // or their order. Put verified exact snippets ahead of these.
                let separateWords=bodyMatch && (q.exactPhrase?.words.count ?? 0)>1
                if bodyMatch {score = max(score,separateWords ? 91 : q.focus == .file ? 120 : 77)}
                if let phrase = q.exactPhrase, n.contains(phrase.norm) { score += 40 }
                let sensitive = q.privateQuery || Privacy.sensitiveFilename(url)
                    || Privacy.sensitive(url.deletingLastPathComponent().path.norm)
                if !q.privateQuery && sensitive {continue}
                found.append(FileHit(url:url,score:score,sensitive:sensitive,
                                     modified:item.value(forAttribute:"kMDItemFSContentChangeDate") as? Date,
                                     evidence:bodyMatch ? (separateWords ? "Contents · Matching words · " : "Contents · Spotlight · ") + url.deletingLastPathComponent().lastPathComponent : nil))
                if terms.isEmpty && found.count >= LocalQuery.matchLimit { break }
            }
            query.enableUpdates()
            metadata = found
            if done { self.finishMetadata(); metadataDone = true }
            publish(false)
        }
        for key in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryGatheringProgress] {
            let observer = NotificationCenter.default.addObserver(forName:key,object:query,queue:.main) { _ in
                Task { @MainActor in read(key == .NSMetadataQueryDidFinishGathering) }
            }
            observers.append(observer)
        }
        deadline = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds:2_800_000_000)
                if !metadataDone {read(true)}
                publish(true)
            } catch {}
        }
        if !query.start() {finishMetadata(); metadataDone = true; publish(false)}
    }
}
