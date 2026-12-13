import Foundation
import CryptoKit

/// Avoid running Vision on the same pixels after every restart. A memo has
/// no path or thumbnail and can only be looked up from a live fingerprint.
actor MediaMemo {
    static let shared=MediaMemo()
    private let directory: URL
    private let targetBytes: Int
    private var key: SymmetricKey?
    private var disabled=false
    private var bytes: Int?
    private struct Record: Codable {
        let text:String
        let label:String
        let time:Double?
    }

    init(directory: URL = FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0]
            .appendingPathComponent("com.mhadifilms.onebar/Media-v1",isDirectory:true),
         key:SymmetricKey? = nil, targetBytes:Int=256_000_000) {
        self.directory=directory;self.key=key;self.targetBytes=targetBytes
    }
    private func openKey() throws -> SymmetricKey {
        if let key {return key}
        let key=try ClipKey.load(service:"com.mhadifilms.onebar.media")
        self.key=key
        return key
    }
    private func identity(_ source: ContentReader.Source, _ key:SymmetricKey) -> (URL,Data) {
        var message=Data()
        for file in [source.file]+source.subtitles {
            let value=[file.url.path, String(file.device), String(file.inode), String(file.size),
                       String(file.generation), String(file.modified.timeIntervalSince1970.bitPattern)]
            message.append(Data((value.joined(separator:"\0")+"\0").utf8))
        }
        let hash=Data(HMAC<SHA256>.authenticationCode(for:message,using:key))
        let name=hash.base64EncodedString().replacingOccurrences(of:"/",with:"_")
        return (directory.appendingPathComponent(name+".vision"),hash)
    }
    private func usable() -> Bool {
        directory.isFileURL && directory.standardizedFileURL.path == directory.resolvingSymlinksInPath().path
    }
    func reset(clear:Bool) {
        disabled=false
        bytes=nil
        guard usable() else {return}
        if clear {
            for url in files() {try? FileManager.default.removeItem(at:url)}
        } else {trim(reserving:0)}
    }
    private func files() -> [URL] {
        let keys:[URLResourceKey]=[.fileAllocatedSizeKey,.contentModificationDateKey,.isRegularFileKey,.isSymbolicLinkKey]
        let urls=(try? FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:keys)) ?? []
        return urls.filter { url in
            guard url.pathExtension=="vision",url.lastPathComponent.count==51,
                  let info=try? url.resourceValues(forKeys:Set(keys)) else {return false}
            return info.isRegularFile==true && info.isSymbolicLink != true
        }
    }
    private func trim(reserving:Int) {
        guard bytes == nil || (bytes ?? 0)+reserving>targetBytes else {return}
        let cutoff=Date().addingTimeInterval(-30*86400)
        var total=0, items=[(url:URL,size:Int,date:Date)]()
        for file in files() {
            guard let values=try? file.resourceValues(forKeys:[.fileAllocatedSizeKey,.contentModificationDateKey]),
                  let date=values.contentModificationDate,let size=values.fileAllocatedSize else {continue}
            if date<cutoff {try? FileManager.default.removeItem(at:file);continue}
            total += size
            items.append((file,size,date))
        }
        if total+reserving>targetBytes {
            for item in items.sorted(by:{$0.date<$1.date}) {
                try? FileManager.default.removeItem(at:item.url)
                total -= item.size
                if total+reserving <= targetBytes*9/10 {break}
            }
        }
        bytes=total
    }
    func load(_ source: ContentReader.Source) -> ContentReader.Result? {
        guard !Task.isCancelled,!disabled, source.kind != .text,usable() else {return nil}
        do {
            let key=try openKey()
            let (url,tag)=identity(source,key)
            guard let info=try? url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey,.isSymbolicLinkKey,.contentModificationDateKey]),
                  info.isRegularFile==true,info.isSymbolicLink != true,(info.fileSize ?? Int.max)<=1_000_000,
                  let date=info.contentModificationDate,-date.timeIntervalSinceNow<30*86400,
                  source.current,let data=try? Data(contentsOf:url) else {return nil}
            let raw=try AES.GCM.open(AES.GCM.SealedBox(combined:data),using:key,authenticating:tag)
            var result=ContentReader.Result()
            for entry in try PropertyListDecoder().decode([Record].self,from:raw) {
                result.append(entry.text,entry.label,time:entry.time)
            }
            return result
        } catch { return nil }
    }
    func store(_ result:ContentReader.Result,for source:ContentReader.Source) {
        guard !Task.isCancelled,!disabled,!result.limited, source.kind != .text,
              source.kind != .pdf || (!result.passages.isEmpty && result.passages.allSatisfy{$0.source.hasSuffix(" · Scan")}),
              usable() else {return}
        do {
            let key=try openKey()
            let (url,tag)=identity(source,key)
            let encoder=PropertyListEncoder()
            encoder.outputFormat = .binary
            let plain=try encoder.encode(result.passages.map{Record(text:$0.text,label:$0.source,time:$0.time)})
            guard let data=try AES.GCM.seal(plain,using:key,authenticating:tag).combined,
                  data.count <= min(1_000_000,targetBytes) else {return}
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            let reserve=((data.count+4095)/4096)*4096
            guard reserve<=targetBytes else {return}
            trim(reserving:reserve)
            guard !Task.isCancelled,usable() else {return}
            try data.write(to:url,options:.atomic)
            bytes=(bytes ?? 0)+reserve
        } catch {
            // If the Keychain or cache is unavailable, session search still works.
            disabled=true
        }
    }
}
