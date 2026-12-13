import Foundation

/// Search never walks a directory. A compact word-prefix filter skips unlikely
/// documents before the normal lexical, fuzzy and semantic checks.
actor ContentCache {
    private struct Entry {
        let source: ContentReader.Source
        let result: ContentReader.Result
        let words: SIMD4<UInt64>
        let serial: Int
        let bytes: Int

        static func bit(_ word: Substring) -> Int {
            word.prefix(3).hashValue & 255
        }
        init(_ result:ContentReader.Result,_ source:ContentReader.Source,_ serial:Int) {
            self.source=source;self.result=result;self.serial=serial
            bytes=result.cost + 384 + source.file.url.path.utf8.count*2
            var mask=SIMD4<UInt64>(repeating:0)
            for passage in result.passages {
                for word in passage.key.split(separator:" ") where word.count>1 {
                    let n=Self.bit(word)
                    mask[n >> 6] |= UInt64(1) << (n & 63)
                }
            }
            words=mask
        }
        func possible(_ needles:[Int]) -> Bool {
            var count=0
            for n in needles where words[n >> 6] & (UInt64(1) << (n & 63)) != 0 {count += 1}
            return count >= max(1,needles.count-1)
        }
    }
    private var entries=[URL:Entry]()
    private var order=[(URL,Int)]()
    private var first=0, cost=0, serial=0
    private let capacity:Int
    init(bytes:Int = 96_000_000) {capacity=bytes}
    var count:Int {entries.count}
    @discardableResult func discard(_ url:URL) -> Bool {
        guard let entry=entries.removeValue(forKey:url) else {return false}
        cost -= entry.bytes
        return true
    }
    func lookup(_ source:ContentReader.Source) -> ContentReader.Result? {
        let url=source.file.url
        guard let item=entries[url],item.source==source else {discard(url);return nil}
        return item.result
    }
    func store(_ result:ContentReader.Result, for source:ContentReader.Source) {
        guard !Task.isCancelled else {return}
        let url=source.file.url
        discard(url)
        serial &+= 1
        let item=Entry(result,source,serial)
        guard item.bytes<=capacity else {return}
        entries[url]=item
        order.append((url,serial));cost += item.bytes
        while cost>capacity,first<order.count {
            let (old,version)=order[first]
            first += 1
            if entries[old]?.serial == version {discard(old)}
        }
        if first>1024 || order.count>entries.count*2+1000 {
            order=order.dropFirst(first).filter{entries[$0.0]?.serial==$0.1}
            first=0
        }
    }
    func hits(_ query:LocalQuery, in roots:[URL]) -> [FileHit] {
        matches(query) { url in roots.contains { root in SearchLocations.contains(root,url) } }
    }
    func hits(_ query: LocalQuery, locations:SearchLocations) -> [FileHit] {
        guard locations.enabled else {return []}
        return matches(query) { locations.root(for:$0) != nil }
    }
    private func matches(_ query:LocalQuery, permitted:(URL)->Bool) -> [FileHit] {
        guard !query.contentTerms.isEmpty,let matcher=ContentQuery(query) else {return []}
        let needles=matcher.terms.map{Entry.bit($0[...])}
        var found=[FileHit](),stale=[URL]()
        for (url,entry) in entries {
            guard !Task.isCancelled else {return []}
            let source=entry.source
            guard entry.possible(needles),
                  ContentScan.accepts(url,kind:source.kind,date:source.file.modified,query:query),
                  let match=matcher.best(in:entry.result.passages),
                  permitted(url) else {continue}
            guard source.current else {stale.append(url);continue}
            found.append(ContentScan.hit(source,match:match))
        }
        for url in stale {discard(url)}
        return Spotlight.merged([],found)
    }
}

/// Bounded local content scan. Reuse the same directory walk, scope checks
/// and result model as name search. Do not read a folder just to suggest it.
struct ContentScan {
    struct Progress:Sendable {
        let checked: Int, count: Int
        let matches:[FileHit]
        let done:Bool, limited:Bool
    }
    let folder:URL
    let query:LocalQuery
    var limit = Int.max
    var seconds = 30.0
    // A queued scan has 90 seconds, including thumbnails and PDF rendering.
    // Reserve at least 20 seconds after the initial Vision model warmup.
    var warmupAllowance:TimeInterval { seconds >= 30 ? max(0,70-seconds) : 0 }
    var cache = ContentCache()
    var mediaOnly=false
    var locations=SearchLocations()

    static func accepts(_ url:URL,kind:ContentReader.Kind,date:Date,query q:LocalQuery) -> Bool {
        guard q.kind == nil || q.kind == kind.rawValue else {return false}
        if let location=q.location,!url.path.hasPrefix(location.standardizedFileURL.path+"/") {return false}
        if let age=q.age {
            let cal=Calendar.current
            guard let days=cal.dateComponents([.day],from:cal.startOfDay(for:date),to:cal.startOfDay(for:Date())).day,
                  age.contains(days) else {return false}
        }
        return true
    }
    static func hit(_ source:ContentReader.Source,match:ContentQuery.Match) -> FileHit {
        let file=source.file
        return FileHit(url:file.url,score:match.score,sensitive:false,modified:file.modified,
                       evidence:match.source+" · "+match.excerpt,source:source,time:match.time)
    }

    @discardableResult func run(update:@Sendable (Progress) async -> Void) async throws -> Progress {
        let unavailable=OnebarError("Choose a local folder outside Library and cloud storage.")
        let root=folder.standardizedFileURL
        let matcher=ContentQuery(query)
        let allMedia=mediaOnly && query.contentTerms.isEmpty && query.keywords.isEmpty && query.exactPhrase == nil
        guard !query.privateQuery,(allMedia || (!query.contentTerms.isEmpty && matcher != nil)),ContentReader.validFolder(root) else {throw unavailable}
        var deadline=Date().addingTimeInterval(seconds)
        var firstMedia=true
        var scan=Spotlight.enumerate([root],depth:.max,limit:.max,seconds:min(seconds,3),locations:locations,forDecoding:true) {url,info in
            guard info.isRegularFile == true,let kind=ContentReader.Kind(url),
                  !mediaOnly || kind == .image || kind == .movie,
                  (info.fileSize ?? Int.max) <= kind.byteLimit,
                  Self.accepts(url,kind:kind,date:info.contentModificationDate ?? .distantPast,query:query) else {return nil}
            let words=Set(url.lastPathComponent.words)
            let nameHits=query.keywords.filter(words.contains).count
            return nameHits*5 + (kind == .text ? 2 : kind == .movie ? 0 : 1)
        }
        try Task.checkCancellation()
        guard scan.openedFolder else {throw unavailable}
        scan.matches.sort { a,b in a.score != b.score ? a.score>b.score : (a.modified ?? .distantPast)>(b.modified ?? .distantPast) }
        let count=min(max(0,limit),scan.matches.count)
        var limited=scan.limited || scan.matches.count>count
        var hits=[FileHit]()
        var checked=0
        var lastReport=Date.distantPast
        for item in scan.matches.prefix(count) {
            try Task.checkCancellation()
            guard Date()<deadline else {limited=true;break}
            checked += 1
            guard let source=ContentReader.Source(item.url,under:root) else {continue}
            if allMedia {
                var hit=item
                hit.source=source
                hits.append(hit)
                continue
            }
            let result:ContentReader.Result
            if let ready=await cache.lookup(source) {result=ready}
            else {
                let started=Date()
                let warmup=firstMedia && source.kind != .text ? warmupAllowance : 0
                result=try await ContentReader.read(source,until:deadline.addingTimeInterval(warmup))
                // On a fresh install Vision may compile its on-device models
                // for longer than the entire ordinary folder budget.
                if warmup>0 && -started.timeIntervalSinceNow>2 {
                    firstMedia=false
                    deadline.addTimeInterval(min(warmup,-started.timeIntervalSinceNow))
                }
                try Task.checkCancellation()
                guard source == ContentReader.Source(item.url,under:root) else {continue}
                if Date()<deadline {await cache.store(result,for:source)}
            }
            limited = limited || result.limited
            if let match=matcher?.best(in:result.passages) {
                var hit=Self.hit(source,match:match)
                if !mediaOnly && (source.kind == .image || source.kind == .movie) && hits.count<12 {
                    if source.kind == .movie && match.source.hasPrefix("Subtitles") {
                        hit.preview=try await source.preview(at:hit.time,size:720)?.0
                    } else if let image=try await ContentReader.still(source,at:hit.time,size:112)?.0,source.current {
                        hit.preview=image
                    }
                }
                hits.append(hit)
            }
            if -lastReport.timeIntervalSinceNow > 0.16 {
                try Task.checkCancellation()
                await update(Progress(checked:checked,count:count,matches:Spotlight.merged([],hits),done:false,limited:limited))
                lastReport=Date()
            }
        }
        try Task.checkCancellation()
        let final=Progress(checked:checked,count:count,matches:Spotlight.merged([],hits),done:true,limited:limited || hits.count>LocalQuery.matchLimit)
        await update(final)
        return final
    }
}
