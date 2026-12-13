import Foundation
import Combine

/// Only paths explicitly selected by the user get a direct walk. Stream
/// batches, including files Spotlight hasn't indexed, independently of typing.
private struct FolderDiscovery {
    let locations: SearchLocations
    func walk(_ root:URL, emit:([URL])->Void) -> Bool {
        let fm=FileManager.default
        guard !Task.isCancelled,!locations.isExcluded(root),ContentReader.validFolder(root),
              let files=fm.enumerator(at:root,includingPropertiesForKeys:Array(ImageText.fileKeys),
                                      options:[.skipsHiddenFiles,.skipsPackageDescendants]) else {return false}
        var batch=[URL]()
        while let file=files.nextObject() as? URL {
            if Task.isCancelled {return false}
            guard !locations.isExcluded(file),
                  let attrs=try? file.resourceValues(forKeys:ImageText.fileKeys),
                  attrs.isAliasFile != true,attrs.isSymbolicLink != true,attrs.isHidden != true,
                  attrs.isPackage != true,attrs.volumeIsLocal==true,attrs.isUbiquitousItem != true else {
                files.skipDescendants();continue
            }
            if attrs.isDirectory == true {
                if !Spotlight.allowed(file) || Privacy.sensitiveFilename(file) ||
                    SearchLocations.skipsDirectory(file.lastPathComponent) {files.skipDescendants()}
                continue
            }
            guard attrs.isRegularFile == true,let kind=ContentReader.Kind(file),
                  (attrs.fileSize ?? Int.max)<=kind.byteLimit,locations.root(for:file) != nil else {continue}
            batch.append(file.standardizedFileURL)
            if batch.count>=64 {emit(batch);batch.removeAll(keepingCapacity:true)}
        }
        if !batch.isEmpty {emit(batch)}
        return true
    }
}

@MainActor final class ContentIndex: ObservableObject {
    private(set) var cache=ContentCache()
    private(set) var locations:SearchLocations
    private let memo:MediaMemo?
    private let live:Bool
    private var discovery:MediaDiscovery?
    private var monitor:FolderMonitor?
    private var resets:Task<Void,Never>?
    private var changedDirectories=Set<URL>()
    private var folders:Task<Void,Never>?
    private var worker:Task<Void,Never>?
    private var pending=[URL](), urgent=[URL]()
    private var scheduled=Set<URL>(),promoted=Set<URL>()
    private var next=0
    private var generation=0
    private var gathering=false, walking=false
    private var unreadable=0
    private var count=0
    private var lastReport=Date.distantPast
    private var report:Task<Void,Never>?
    @Published private(set) var status="Spotlight is ready"
    private(set) var revision=0
    var onResults:()->Void = {}
    var working:Bool {gathering || walking || worker != nil}

    init(live:Bool,locations:SearchLocations,memo:MediaMemo? = nil) {
        self.live=live;self.locations=locations;self.memo=memo
    }
    deinit {
        discovery?.stop()
        folders?.cancel();worker?.cancel();report?.cancel()
    }
    func stop() {
        generation &+= 1
        discovery?.stop();discovery=nil
        folders?.cancel();folders=nil
        worker?.cancel();worker=nil
        report?.cancel();report=nil
        monitor=nil
        changedDirectories.removeAll()
        promoted.removeAll()
        lastReport = .distantPast
        gathering=false;walking=false
        pending=[];urgent=[];scheduled=[];next=0;count=0;unreadable=0
    }
    func start(_ scope:SearchLocations,clear:Bool=false) {
        stop()
        locations=scope
        cache=ContentCache()
        revision &+= 1
        let token=generation
        if let memo {
            let previous=resets
            resets=Task {
                await previous?.value
                await memo.reset(clear:clear || !scope.enabled)
            }
        }
        guard scope.enabled else {status="Spotlight only";return}
        gathering=live
        if live {
            let discovery=MediaDiscovery(locations:scope) { [weak self] urls,changed,done in
                Task { @MainActor in
                    guard let self,self.generation==token else {return}
                    if done {self.gathering=false}
                    if changed {self.receiveFiles(urls)}
                    else {self.offer(urls,priority:false)}
                }
            }
            self.discovery=discovery
            discovery.start()
            if !scope.included.isEmpty {
                monitor=FolderMonitor(locations:scope) { [weak self] change in
                    Task { @MainActor in
                        guard let self,self.generation==token else {return}
                        switch change {
                        case .files(let urls): self.receiveFiles(urls)
                        case .directories(let urls):
                            self.changedDirectories.formUnion(urls)
                            self.scanSelected(token:token)
                            self.changed(self.count,token:token)
                        }
                    }
                }
            }
        }
        changedDirectories.formUnion(scope.included)
        scanSelected(token:token)
        updateStatus()
    }
    private func receiveFiles(_ urls:[URL]) {
        var related=[URL]()
        for url in urls where ["srt","vtt"].contains(url.pathExtension.lowercased()) {
            for ext in ["mov","mp4","m4v"] {
                related.append(url.deletingPathExtension().appendingPathExtension(ext))
            }
        }
        offer(related+urls,priority:true)
        if urls.isEmpty {changed(count,token:generation)}
    }
    private func scanSelected(token:Int) {
        guard !walking,!changedDirectories.isEmpty else {return}
        let roots=changedDirectories,scope=locations
        changedDirectories.removeAll()
        walking=true
        folders=Task.detached(priority:.utility) { [weak self] in
            let source=FolderDiscovery(locations:scope)
            var missed=0
            for root in roots where !scope.isExcluded(root) {
                if Task.isCancelled {return}
                if !source.walk(root,emit:{ [weak self] batch in
                    Task { @MainActor in
                        guard let self,self.generation==token else {return}
                        self.offer(batch,priority:true)
                    }
                }) {missed+=1}
            }
            if !Task.isCancelled {await self?.finishWalk(missed,token:token)}
        }
    }
    private func finishWalk(_ missed:Int,token:Int) {
        guard generation==token else {return}
        unreadable=missed;walking=false;folders=nil
        scanSelected(token:token)
        updateStatus()
    }
    /// A new or modified item takes precedence over the initial backlog.
    func offer(_ urls:[URL],priority:Bool) {
        guard locations.enabled else {return}
        for url in urls {
            if priority {
                if promoted.insert(url).inserted {urgent.append(url)}
            } else if !promoted.contains(url),scheduled.insert(url).inserted {pending.append(url)}
        }
        guard worker==nil, !scheduled.isEmpty || !urgent.isEmpty else {updateStatus();return}
        let token=generation,cache=cache,scope=locations,memo=memo,ready=resets,live=live
        worker=Task.detached(priority:.utility) { [weak self] in
            await ready?.value
            while !Task.isCancelled,let url=await self?.take(token) {
                do {
                    let change=try await Self.inspect(url,scope:scope,cache:cache,memo:memo,live:live)
                    try Task.checkCancellation()
                    if change {
                        let total=await cache.count
                        await self?.changed(total,token:token)
                    }
                } catch is CancellationError {return} catch {continue}
            }
        }
        updateStatus()
    }
    private nonisolated static func inspect(_ url:URL,scope:SearchLocations,cache:ContentCache,memo:MediaMemo?,live:Bool) async throws -> Bool {
        try Task.checkCancellation()
        guard let root=scope.root(for:url),ContentReader.validSourceRoot(root,file:url),
              let source=ContentReader.Source(url,under:root) else {
            return await cache.discard(url)
        }
        if await cache.lookup(source) != nil {return false}
        let automatic = !scope.included.contains {SearchLocations.contains($0,url)}
        // A scans-only memo cannot replace full PDF text in an extra folder.
        let reusable=automatic || source.kind != .pdf
        var saved:ContentReader.Result?
        if let memo,reusable {saved=await memo.load(source)}
        let result:ContentReader.Result
        if let saved {result=saved}
        else {
            // Cached hits and plain text can flow immediately. Keep expensive
            // recognition serial, and defer it when the machine is hot.
            if live,source.kind != .text {
                try await Task.sleep(nanoseconds:livePauseNeeded() ? 2_000_000_000 : 50_000_000)
            }
            // Spotlight already handles document text. Only read ordinary
            // PDF text for a location the user chose to supplement directly.
            result=try await ContentReader.read(source,until:Date().addingTimeInterval(90),supplement:automatic)
        }
        try Task.checkCancellation()
        guard source.current else {return true}
        if saved == nil,reusable,let memo {await memo.store(result,for:source)}
        try Task.checkCancellation()
        await cache.store(result,for:source)
        return true
    }
    private func take(_ token:Int) -> URL? {
        guard token==generation else {return nil}
        if let file=urgent.popLast() {
            promoted.remove(file)
            scheduled.remove(file)
            return file
        }
        while next<pending.count {
            let file=pending[next]
            next += 1
            if scheduled.remove(file) != nil {return file}
        }
        worker=nil;pending=[];next=0
        updateStatus()
        return nil
    }
    private func changed(_ total:Int,token:Int) {
        guard token==generation else {return}
        count=total
        revision &+= 1
        updateStatus()
        guard report==nil else {return}
        report=Task { @MainActor [weak self] in
            do {try await Task.sleep(nanoseconds:300_000_000)} catch {return}
            guard let self, self.generation==token else {return}
            self.report=nil
            self.onResults()
        }
    }
    private func updateStatus() {
        let justStarted=worker != nil && count==0 && status=="Finding local media…"
        if working && !justStarted && -lastReport.timeIntervalSinceNow<0.6 {return}
        lastReport=Date()
        if !locations.enabled {status="Spotlight only"}
        else if working {
            status=count == 0 ? (worker == nil ? "Finding local media…" : "Recognizing text on this Mac…") : "\(count.formatted()) checked · Indexing…"
        } else {
            status=count==0 ? "Spotlight is ready" : count == 1 ? "Spotlight + 1 file checked" : "Spotlight + \(count.formatted()) files checked"
            if unreadable>0 {status += " · \(unreadable) unavailable"}
        }
    }
}

private func livePauseNeeded() -> Bool {
    let info=ProcessInfo.processInfo
    return info.isLowPowerModeEnabled || info.thermalState == .serious || info.thermalState == .critical
}
