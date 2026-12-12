import AppKit
import Vision
import ImageIO
import UniformTypeIdentifiers

/// Locally decoded thumbnails only. No Photos library, image database or cloud downloads.
enum ImageText {
    static func thumbnail(_ source:CGImageSource, size:Int) -> CGImage? {
        let opts:[CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:size,
            kCGImageSourceShouldCacheImmediately:true]
        return CGImageSourceCreateThumbnailAtIndex(source,0,opts as CFDictionary)
    }
    static func fromData(_ data:Data,size:Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData,nil) else {return nil}
        return thumbnail(src,size:size)
    }
    static func read(_ image:CGImage,labels:Bool = false) -> String? {
        let text = VNRecognizeTextRequest()
        text.recognitionLevel = .accurate
        text.usesLanguageCorrection = false
        let classify = VNClassifyImageRequest()
        let handler = VNImageRequestHandler(cgImage:image)
        do {try handler.perform([text])} catch { return nil }
        var context = text.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator:" ") ?? ""
        guard !Privacy.sensitive(context) else {return nil}
        if labels {
            try? handler.perform([classify])
            let names = (classify.results ?? []).filter { $0.confidence >= 0.38 }.prefix(6).map { $0.identifier.replacingOccurrences(of:"_",with:" ") }
            if !names.isEmpty { context += " " + names.joined(separator:" · ") }
        }
        return context.clean
    }
    static let fileKeys:Set<URLResourceKey> = [.isRegularFileKey,.isSymbolicLinkKey,.isAliasFileKey,.isPackageKey,.isDirectoryKey,.fileSizeKey,
        .contentModificationDateKey,.isUbiquitousItemKey,.ubiquitousItemDownloadingStatusKey,.isHiddenKey,.volumeIsLocalKey]
    static func eligible(_ url:URL, info:URLResourceValues) -> Bool {
        guard info.isRegularFile == true,info.isAliasFile != true,info.isSymbolicLink != true,info.isHidden != true,
              info.volumeIsLocal != false,(info.fileSize ?? Int.max) <= 25_000_000,
              info.isUbiquitousItem != true || info.ubiquitousItemDownloadingStatus == .current || info.ubiquitousItemDownloadingStatus == .downloaded,
              ["jpg","jpeg","png","heic","heif","webp","tif","tiff","gif","avif"].contains(url.pathExtension.lowercased()),
              !url.path.contains("/Library/CloudStorage/"), !Privacy.sensitive(url.lastPathComponent),
              Spotlight.allowed(url) else {return false}
        return true
    }
    static func thumbnail(_ url:URL,size:Int) -> CGImage? {
        guard let info = try? url.resourceValues(forKeys:fileKeys),eligible(url,info:info),
              url.standardizedFileURL.path == url.resolvingSymlinksInPath().standardizedFileURL.path,
              let source = CGImageSourceCreateWithURL(url as CFURL,[kCGImageSourceShouldCache:false] as CFDictionary) else {return nil}
        return thumbnail(source,size:size)
    }
    static func caption(in text:String, query:String) -> Bool {
        let phrase = query.norm
        guard phrase.count >= 3,!Privacy.sensitive(text) else {return false}
        return (" "+text.norm+" ").contains(" "+phrase+" ")
    }
}

struct ImageScan {
    struct Progress {
        let checked: Int, count: Int
        let matches:[FileHit]
        let done:Bool, limited:Bool
    }
    let folder:URL
    let query:LocalQuery
    var limit = 150
    var seconds = 30.0

    func run(update:@Sendable (Progress) async -> Void) async throws {
        guard !query.privateQuery, let exact = query.exactPhrase, exact.norm.count >= 3,query.kind == "image",
              folder.isFileURL,folder.standardizedFileURL.path == folder.resolvingSymlinksInPath().standardizedFileURL.path,
              let info = try? folder.resourceValues(forKeys:ImageText.fileKeys),
              info.isDirectory == true,info.isPackage != true,info.volumeIsLocal != false,
              !folder.path.contains("/Library/CloudStorage/"),Spotlight.allowed(folder),
              let iterator = FileManager.default.enumerator(at:folder,includingPropertiesForKeys:Array(ImageText.fileKeys),
                 options:[.skipsHiddenFiles,.skipsPackageDescendants]) else { throw OnebarError("Choose a local folder of images.") }
        var start = Date()
        var pool = [(url:URL,date:Date,score:Int)]()
        var checked = 0, entries = 0
        var limited = false
        while let url = iterator.nextObject() as? URL {
            try Task.checkCancellation()
            entries += 1
            if entries > 2500 || -start.timeIntervalSinceNow >= seconds { limited = true;break }
            guard let info = try? url.resourceValues(forKeys:ImageText.fileKeys) else {continue}
            if info.isDirectory == true {
                if iterator.level >= 4 || info.isSymbolicLink == true || info.isPackage == true ||
                  info.isUbiquitousItem == true || !Spotlight.allowed(url) || Privacy.sensitive(url.lastPathComponent) {
                    iterator.skipDescendants()
                }
                continue
            }
            guard ImageText.eligible(url,info:info) else { continue }
            let words = Set(url.lastPathComponent.words)
            let score = query.keywords.filter(words.contains).count + (words.contains("meme") ? 1 : 0)
            pool.append((url,info.contentModificationDate ?? .distantPast,score))
        }
        if pool.count > limit {limited = true}
        pool.sort { $0.score == $1.score ? $0.date > $1.date : $0.score > $1.score }
        var hits = [FileHit]()
        let total = min(pool.count,limit)
        for entry in pool.prefix(limit) {
            try Task.checkCancellation()
            if -start.timeIntervalSinceNow >= seconds { limited = true;break }
            let recognizing = Date()
            let match:FileHit? = autoreleasepool {
                guard let image = ImageText.thumbnail(entry.url,size:1440),let text = ImageText.read(image),
                      ImageText.caption(in:text,query:exact) else { return nil }
                return FileHit(url:entry.url,score:152,sensitive:false,modified:entry.date,preview:ImageText.thumbnail(entry.url,size:100))
            }
            // The first Vision request can include device-specific compilation.
            // Do not let that one-time delay consume the entire folder search.
            if checked == 0 && -recognizing.timeIntervalSinceNow > 2 {
                start = start.addingTimeInterval(-recognizing.timeIntervalSinceNow)
            }
            checked += 1
            if let match {hits.append(match)}
            if hits.count >= LocalQuery.matchLimit {limited = checked < total || limited;break}
            if checked == 1 || checked % 5 == 0 || match != nil {
                await update(Progress(checked:checked,count:total,matches:hits,done:false,limited:limited))
            }
        }
        try Task.checkCancellation()
        await update(Progress(checked:checked,count:total,matches:hits,done:true,limited:limited))
    }
}
