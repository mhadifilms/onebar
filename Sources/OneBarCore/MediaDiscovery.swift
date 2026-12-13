import Foundation
import UniformTypeIdentifiers

/// The query delivers paths on its own serial queue. It never opens files,
/// enumerates the user's home directory or runs Vision on the main thread.
final class MediaDiscovery: @unchecked Sendable {
    private let query=NSMetadataQuery()
    private let operations=OperationQueue()
    private var observers=[NSObjectProtocol]()
    private let locations:SearchLocations
    private let emit:@Sendable ([URL],Bool,Bool)->Void
    private var previewed=false
    private let lock=NSLock()
    private var cancelled=false
    private var stopped:Bool {lock.withLock {cancelled}}

    init(locations:SearchLocations,emit:@escaping @Sendable ([URL],Bool,Bool)->Void) {
        self.locations=locations
        self.emit=emit
        operations.name="onebar.media.discovery"
        operations.maxConcurrentOperationCount=1
        operations.qualityOfService = .utility
    }

    func start() {
        operations.addOperation { [weak self] in
            guard let self,!self.stopped else {return}
            let query=self.query
            query.operationQueue=self.operations
            query.notificationBatchingInterval=0.8
            query.searchScopes=[self.locations.home]
            // A broad content-type tree includes hundreds of thousands of
            // unsupported objects on some Macs. Ask Spotlight for the exact
            // locally registered types that the reader can handle.
            let types=Set(SearchLocations.media.flatMap { ext in
                let registered=UTType.types(tag:ext,tagClass:.filenameExtension,conformingTo:nil)
                return registered.isEmpty ? [UTType(filenameExtension:ext)?.identifier].compactMap{$0}
                                          : registered.map(\.identifier)
            })
            query.predicate=NSCompoundPredicate(orPredicateWithSubpredicates:types.sorted().map {
                NSPredicate(format:"kMDItemContentType == %@", $0)
            })
            query.sortDescriptors=[NSSortDescriptor(key:"kMDItemFSContentChangeDate",ascending:false)]
            for name in [Notification.Name.NSMetadataQueryGatheringProgress,.NSMetadataQueryDidFinishGathering,.NSMetadataQueryDidUpdate] {
                self.observers.append(NotificationCenter.default.addObserver(forName:name,object:query,queue:nil) { [weak self] note in
                    self?.receive(note)
                })
            }
            if !query.start() {self.emit([],false,true)}
        }
    }
    func stop() {
        lock.withLock {cancelled=true}
        operations.addOperation { [self] in
            for item in observers {NotificationCenter.default.removeObserver(item)}
            observers.removeAll()
            query.stop()
        }
    }
    private func receive(_ note: Notification) {
        guard !stopped else {return}
        var batch=[URL]()
        func add(_ path: String?) {
            guard let path else {return}
            let file=URL(fileURLWithPath:path,isDirectory:false)
            if locations.root(for:file) != nil {batch.append(file)}
        }
        if note.name == .NSMetadataQueryDidUpdate {
            for key in [NSMetadataQueryUpdateAddedItemsKey,NSMetadataQueryUpdateChangedItemsKey,NSMetadataQueryUpdateRemovedItemsKey] {
                for item in note.userInfo?[key] as? [NSMetadataItem] ?? [] {
                    add(item.value(forAttribute:"kMDItemPath") as? String)
                }
            }
            if !batch.isEmpty || note.userInfo?[NSMetadataQueryUpdateRemovedItemsKey] != nil {emit(batch,true,false)}
            return
        }
        let partial=note.name == .NSMetadataQueryGatheringProgress
        if partial && previewed {return}
        query.disableUpdates()
        defer {query.enableUpdates()}
        let end=partial ? min(query.resultCount,256) : query.resultCount
        if partial && end>0 {previewed=true}
        for start in stride(from:0,to:end,by:256) {
            if stopped {return}
            autoreleasepool {
                for index in start..<min(end,start+256) {
                    // value(ofAttribute:forResultAt:) can be NSNull even
                    // when the metadata item has a live, readable path.
                    if let item=query.result(at:index) as? NSMetadataItem {
                        add(item.value(forAttribute:"kMDItemPath") as? String)
                    }
                }
            }
            if !batch.isEmpty {emit(batch,false,false);batch.removeAll(keepingCapacity:true)}
        }
        if !partial {emit([],false,true)}
    }
}
