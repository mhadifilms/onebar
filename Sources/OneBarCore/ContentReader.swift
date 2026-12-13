import Foundation
import AVFoundation
import PDFKit
import Darwin

/// Reads only eligible local files from Spotlight or a user-selected location. A cache
/// key includes the physical file and its caption files, not just its name.
enum ContentReader {
    enum Kind:String, Sendable {
        case text, pdf, image, movie
        init?(_ url:URL) {
            switch url.pathExtension.lowercased() {
            case "txt","text","md","mdx","markdown","rst","csv","tsv","log","json","yaml","yml","swift","py","ts","tsx","js","jsx","go","rs","c","h","cpp","css","sql","srt","vtt": self = .text
            case "pdf": self = .pdf
            case "jpg","jpeg","png","heic","heif","webp","tif","tiff","gif","avif": self = .image
            case "mov","mp4","m4v": self = .movie
            default: return nil
            }
        }
        var byteLimit:Int {
            switch self {
            case .text: return 2_000_000
            case .pdf: return 64_000_000
            case .image: return 25_000_000
            case .movie: return 8_000_000_000
            }
        }
    }
    struct Fingerprint:Equatable, Sendable {
        let url:URL
        let device:dev_t
        let inode:ino_t
        let size:Int64
        let modified:Date
        let generation:Int
        let revealOnly:Bool
        init?(_ url:URL, kind:Kind) {
            var st = stat()
            guard lstat(url.path,&st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
                  st.st_flags & UInt32(SF_DATALESS) == 0, st.st_mode & 0o6000 == 0, st.st_size > 0, st.st_size <= kind.byteLimit,
                  let values = try? url.resourceValues(forKeys:ImageText.fileKeys),
                  values.isHidden != true,values.isUbiquitousItem != true,values.isAliasFile != true,
                  values.volumeIsLocal == true,values.isPackage != true,Spotlight.allowed(url),
                  url.resolvingSymlinksInPath().path == url.path,!Privacy.sensitiveFilename(url) else {return nil}
            revealOnly = st.st_mode & 0o111 != 0 || values.isExecutable == true
            guard !revealOnly || kind == .image || kind == .movie else {return nil}
            self.url=url;device=st.st_dev;inode=st.st_ino;size=st.st_size
            modified=Date(timeIntervalSince1970:Double(st.st_mtimespec.tv_sec)+Double(st.st_mtimespec.tv_nsec)/1e9)
            generation=st.st_ctimespec.tv_sec &* 1_000_000_000 &+ st.st_ctimespec.tv_nsec
            // Transfers from other filesystems often leave +x on ordinary
            // photos and movies. Verify the container before decoding. Such
            // results are reveal-only and never passed to Launch Services.
            if revealOnly {
                guard let prefix=read(limit:64),Self.mediaHeader(prefix,extension:url.pathExtension.lowercased()) else {return nil}
            }
        }
        private static func mediaHeader(_ header:Data,extension ext:String) -> Bool {
            guard header.count >= 12 else {return false}
            let type=String(decoding:header[4..<8],as:UTF8.self)
            let brand=String(decoding:header[8..<12],as:UTF8.self)
            switch ext {
            case "jpg","jpeg":return header.starts(with:[0xff,0xd8,0xff])
            case "png":return header.starts(with:[137,80,78,71,13,10,26,10])
            case "tif","tiff":return header.starts(with:[0x49,0x49,42,0]) || header.starts(with:[0x4d,0x4d,0,42])
            case "gif":return header.starts(with:"GIF87a".utf8) || header.starts(with:"GIF89a".utf8)
            case "webp":return header.starts(with:"RIFF".utf8) && brand=="WEBP"
            case "avif","heic","heif":
                return type=="ftyp" && ["avif","avis","heic","heix","hevc","hevx","mif1","msf1"].contains(brand)
            case "mov","mp4","m4v":
                return header[0]==0 && (type=="ftyp" || (ext=="mov" && ["moov","mdat","wide"].contains(type)))
            default:return false
            }
        }
        func data() -> Data? {
            guard size <= Kind.pdf.byteLimit else {return nil}
            return read(limit:Int(size))
        }
        private func read(limit:Int) -> Data? {
            // O_NOFOLLOW_ANY also rejects system firmlinks on a split macOS
            // volume. Check the full path, then verify the open file by inode.
            guard url.resolvingSymlinksInPath().path == url.path else {return nil}
            let fd = open(url.path,O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else {return nil}
            let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
            defer {try? handle.close()}
            var st=stat()
            guard fstat(fd,&st) == 0,st.st_dev == device,st.st_ino == inode,st.st_size == size,st.st_flags & UInt32(SF_DATALESS)==0,
                  url.resolvingSymlinksInPath().path == url.path else {return nil}
            return try? handle.read(upToCount:min(limit,Int(size)))
        }
    }
    struct Source:Equatable, Sendable {
        let folder:URL
        let file:Fingerprint
        let kind:Kind
        var subtitles:[Fingerprint] = []
        init?(_ url:URL, under root:URL) {
            // Recreate the URL to discard FileManager's prefetched attributes.
            let item=URL(fileURLWithPath:url.path).standardizedFileURL
            guard url.isFileURL,item.path.hasPrefix(root.standardizedFileURL.path+"/"),
                  let kind=Kind(item),let file=Fingerprint(item,kind:kind) else {return nil}
            self.file=file;self.kind=kind;self.folder=root.standardizedFileURL
            if kind == .movie {
                subtitles=["srt","vtt"].compactMap { Fingerprint(item.deletingPathExtension().appendingPathExtension($0),kind:.text) }
            }
        }
        var current:Bool {
            ContentReader.validSourceRoot(folder, file:file.url) && self==Self(file.url,under:folder)
        }
        func preview(at time:Double?,size:Int) async throws -> (CGImage,Double?)? {
            guard current,let frame=try await ContentReader.still(self,at:time,size:size) else {return nil}
            try Task.checkCancellation()
            // A matching subtitle does not prove that the accompanying
            // frame is safe to display or export.
            guard ImageText.read(frame.0) != nil,current else {return nil}
            try Task.checkCancellation()
            return frame
        }
    }
    struct Result:Sendable {
        var passages=[ContentPassage]()
        var limited=false
        var cost:Int {passages.reduce(256) { $0 + $1.text.utf8.count + $1.key.utf8.count + 128 }}
        mutating func append(_ text:String,_ source:String,time:Double? = nil) {
            guard !text.isEmpty,!Privacy.sensitive(text) else {return}
            let part=ContentPassage(text,source:source,time:time)
            if !part.text.isEmpty {passages.append(part)}
        }
    }
    static func validSourceRoot(_ folder:URL,file:URL) -> Bool {
        if folder.path == FileManager.default.homeDirectoryForCurrentUser.path {
            return file.deletingLastPathComponent().path==folder.path
        }
        return validFolder(folder)
    }
    static func validFolder(_ folder:URL) -> Bool {
        let path=folder.standardizedFileURL.path
        let home=FileManager.default.homeDirectoryForCurrentUser.path
        guard folder.isFileURL,!["/","/Users","/Applications","/Volumes","/private","/System","/opt","/usr",home].contains(path),
              !path.hasPrefix("/System/"),!path.hasPrefix("/Applications/"),
              !path.split(separator:"/").contains(where:{["library","node_modules","caches","deriveddata","contents","pods"].contains($0.lowercased()) || Privacy.sensitive(String($0).norm)}),
              Spotlight.safeToOpen(folder),let info=try? folder.resourceValues(forKeys:ImageText.fileKeys),
              info.isDirectory == true,info.isHidden != true,info.isUbiquitousItem != true,info.volumeIsLocal == true else {return false}
        return true
    }

    private static func decode(_ file:Fingerprint) -> String? {
        guard let data=file.data() else {return nil}
        let unicode=data.starts(with:[0xfe,0xff]) || data.starts(with:[0xff,0xfe])
        guard let value=String(data:data,encoding:unicode ? .utf16 : .utf8),!value.contains("\0") else {return nil}
        return value
    }
    static func read(_ source:Source, until deadline:Date, supplement:Bool=false) async throws -> Result {
        try Task.checkCancellation()
        var result=Result()
        switch source.kind {
        case .image:
            guard let data=source.file.data(),let image=ImageText.fromData(data,size:2000),
                  let caption=ImageText.read(image,labels:true) else {return result}
            result.append(caption,"Image")
        case .text:
            guard let text=decode(source.file) else {return result}
            if ["srt","vtt"].contains(source.file.url.pathExtension.lowercased()) {
                result=try captions(text)
            } else {
                let sample=String(text.prefix(100_000))
                guard !Privacy.sensitive(sample) else {return result}
                result.limited=text.utf8.count > sample.utf8.count
                // Overlap so a quoted phrase survives a paragraph boundary.
                var tail=sample[...]
                while !tail.isEmpty {
                    try Task.checkCancellation()
                    let part=tail.prefix(2400)
                    result.append(String(part),"Text")
                    if part.endIndex == sample.endIndex {break}
                    tail=tail.dropFirst(2200)
                }
            }
        case .pdf: result=try pages(source.file,until:deadline,scansOnly:supplement)
        case .movie:
            for subtitle in source.subtitles {
                if let text=decode(subtitle) {
                    let cues=try captions(text)
                    result.passages += cues.passages
                    result.limited = result.limited || cues.limited
                }
            }
            try await frames(source.file.url,until:deadline,into:&result,throttle:supplement)
        }
        try Task.checkCancellation()
        return result
    }

    static func timestamp(_ seconds:Double) -> String {
        let n=Int(max(0,min(359999,seconds)))
        return n >= 3600 ? String(format:"%d:%02d:%02d",n/3600,(n/60)%60,n%60) : String(format:"%d:%02d",n/60,n%60)
    }
    static func captions(_ text:String) throws -> Result {
        var result=Result(), chars=0
        let blocks=String(text.prefix(300_000)).replacingOccurrences(of:"\r\n",with:"\n").components(separatedBy:"\n\n")
        result.limited=text.utf8.count > 300_000
        for block in blocks {
            try Task.checkCancellation()
            if result.passages.count >= 1200 || chars >= 90_000 {result.limited=true;break}
            guard let cue=block.captures(#"(?m)^(?:(\d{1,2}):)?(\d{1,2}):(\d\d)[.,]\d+\s*-->[^\n]*\n"#),
                  let line=block.range(of:"-->"),let end=block[line.upperBound...].firstIndex(of:"\n") else {continue}
            let secs=(Int(cue[1]) ?? 0)*3600 + (Int(cue[2]) ?? 0)*60 + (Int(cue[3]) ?? 0)
            let body=String(block[end...].prefix(1500)).replacing(#"<[^>\n]{1,100}>"#,with:" ")
            result.append(body,"Subtitles · "+timestamp(Double(secs)),time:Double(secs))
            chars += body.utf8.count
        }
        return result
    }

    private static func pages(_ file:Fingerprint,until deadline:Date,scansOnly:Bool) throws -> Result {
        var result=Result()
        guard let data=file.data(),let doc=PDFDocument(data:data),!doc.isLocked,doc.allowsCopying else {return result}
        var chars=0, scans=0
        result.limited=doc.pageCount>80
        for index in 0..<min(80,doc.pageCount) {
            try Task.checkCancellation()
            if Date() >= deadline || chars >= 100_000 {result.limited=true;break}
            autoreleasepool {
                guard let page=doc.page(at:index) else {return}
                let label="PDF · p. \(index+1)"
                let text=String((page.string ?? "").prefix(20_000)).clean
                if !text.isEmpty {
                    if scansOnly {return}
                    result.append(text,label); chars += text.utf8.count
                    return
                }
                guard scans<10 else {result.limited=true;return}
                guard let ref=page.pageRef else {return}
                let box=ref.getBoxRect(.cropBox)
                guard box.width.isFinite,box.height.isFinite,box.width>0,box.height>0 else {return}
                let scale=1800/max(box.width,box.height)
                let rotated=ref.rotationAngle % 180 != 0
                let w=Int(min(1800,(rotated ? box.height : box.width)*scale))
                let h=Int(min(1800,(rotated ? box.width : box.height)*scale))
                guard w>0,h>0,let ctx=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,
                    space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else {return}
                let canvas=CGRect(x:0,y:0,width:w,height:h)
                ctx.setFillColor(CGColor(gray:1,alpha:1));ctx.fill(canvas)
                ctx.concatenate(ref.getDrawingTransform(.cropBox,rect:canvas,rotate:0,preserveAspectRatio:true))
                ctx.drawPDFPage(ref)
                scans += 1
                if let image=ctx.makeImage(), let words=ImageText.read(image) {
                    result.append(words,label+" · Scan"); chars += words.utf8.count
                }
            }
        }
        return result
    }

    private static func media(_ url:URL) -> AVURLAsset {
        AVURLAsset(url:url,options:[AVURLAssetReferenceRestrictionsKey:AVAssetReferenceRestrictions.forbidAll.rawValue,
                                            AVURLAssetShouldSupportAliasDataReferencesKey:false])
    }
    static func still(_ source:Source,at time:Double?,size:Int) async throws -> (CGImage,Double?)? {
        try Task.checkCancellation()
        if source.kind == .image,let data=source.file.data(),let image=ImageText.fromData(data,size:size) {return (image,nil)}
        guard source.kind == .movie else {return nil}
        let asset=media(source.file.url)
        guard let duration=try? await asset.load(.duration).seconds,duration.isFinite,duration>0 else {return nil}
        let t=time ?? duration/2
        guard t>=0,t<duration else {return nil}
        let generator=AVAssetImageGenerator(asset:asset)
        generator.appliesPreferredTrackTransform=true
        generator.maximumSize=CGSize(width:size,height:size)
        generator.requestedTimeToleranceBefore=CMTime(seconds:0.20,preferredTimescale:600)
        generator.requestedTimeToleranceAfter=generator.requestedTimeToleranceBefore
        guard let (image,actual)=try? await generator.image(at:CMTime(seconds:t,preferredTimescale:600)) else {return nil}
        return (image,actual.seconds.isFinite ? actual.seconds : t)
    }
    private static func frames(_ url:URL,until deadline:Date,into result:inout Result,throttle:Bool) async throws {
        let asset=media(url)
        guard let duration=try? await asset.load(.duration).seconds,duration.isFinite,duration>0,duration<360_000 else {return}
        let generator=AVAssetImageGenerator(asset:asset)
        generator.appliesPreferredTrackTransform=true
        generator.maximumSize=CGSize(width:1440,height:1440)
        generator.requestedTimeToleranceBefore=CMTime(seconds:0.3,preferredTimescale:600)
        generator.requestedTimeToleranceAfter=generator.requestedTimeToleranceBefore
        let count=min(20,max(1,Int(ceil(duration))))
        var seen=Set<String>()
        for i in 0..<count {
            try Task.checkCancellation()
            if throttle && i>0 {try await Task.sleep(nanoseconds:35_000_000)}
            guard Date()<deadline else {result.limited=true;return}
            let t=(Double(i)+0.35)*duration/Double(count)
            let time=CMTime(seconds:t,preferredTimescale:600)
            guard let (image,actual)=try? await generator.image(at:time) else {continue}
            try Task.checkCancellation()
            if let text=autoreleasepool(invoking:{ImageText.read(image,labels:true)}),seen.insert(text).inserted {
                let seconds=actual.seconds.isFinite ? actual.seconds : t
                result.append(text,"Frame · "+timestamp(seconds),time:seconds)
            }
        }
    }
}
