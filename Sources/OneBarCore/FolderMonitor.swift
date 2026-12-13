import CoreServices
import Foundation

/// Spotlight supplies live updates in the default scope. File events cover
/// explicitly added locations even when the user has disabled Spotlight there.
final class FolderMonitor {
    enum Change:Sendable {
        case files([URL])
        case directories([URL])
    }
    private final class Handler {
        let locations:SearchLocations
        let emit:@Sendable (Change)->Void
        init(_ locations:SearchLocations,_ emit:@escaping @Sendable (Change)->Void) {
            self.locations=locations
            self.emit=emit
        }
        func receive(_ paths:[String], flags:UnsafePointer<FSEventStreamEventFlags>) {
            var files=Set<URL>(),directories=Set<URL>()
            let mustRescan=UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged)
            let moved=UInt32(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRenamed)
            for (index,path) in paths.enumerated() {
                let flag=flags[index]
                if flag & mustRescan != 0 {
                    directories.formUnion(locations.included)
                    continue
                }
                let isFolder=flag & UInt32(kFSEventStreamEventFlagItemIsDir) != 0
                let url=URL(fileURLWithPath:path,isDirectory:isFolder).standardizedFileURL
                guard locations.included.contains(where:{SearchLocations.contains($0,url)}),
                      !locations.isExcluded(url) else {continue}
                if isFolder {
                    if flag & moved != 0, !SearchLocations.skipsDirectory(url.lastPathComponent) {
                        directories.insert(url)
                    }
                } else if locations.root(for:url) != nil {
                    files.insert(url)
                }
            }
            if !files.isEmpty {emit(.files(Array(files)))}
            if !directories.isEmpty {emit(.directories(Array(directories)))}
        }
    }
    private var stream:FSEventStreamRef?
    private let queue=DispatchQueue(label:"onebar.folder.events",qos:.utility)
    init?(locations:SearchLocations,emit:@escaping @Sendable (Change)->Void) {
        let roots=locations.included.filter{!locations.isExcluded($0) && ContentReader.validFolder($0)}
        guard !roots.isEmpty else {return nil}
        let handler=Handler(locations,emit)
        var context=FSEventStreamContext(version:0,info:Unmanaged.passUnretained(handler).toOpaque(),
            retain:{ pointer in
                guard let pointer else {return nil}
                return UnsafeRawPointer(Unmanaged<Handler>.fromOpaque(pointer).retain().toOpaque())
            },release:{ pointer in
                if let pointer {Unmanaged<Handler>.fromOpaque(pointer).release()}
            },copyDescription:nil)
        let options=UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)
        let created=withExtendedLifetime(handler) {
            FSEventStreamCreate(nil,{ _,context,count,paths,flags,_ in
                guard let context,let paths=unsafeBitCast(paths,to:NSArray.self) as? [String],paths.count==count else {return}
                Unmanaged<Handler>.fromOpaque(context).takeUnretainedValue().receive(paths,flags:flags)
            },&context,roots.map(\.path) as CFArray,FSEventStreamEventId(kFSEventStreamEventIdSinceNow),0.4,options)
        }
        guard let created else {return nil}
        FSEventStreamSetDispatchQueue(created,queue)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            return nil
        }
        stream=created
    }
    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}
