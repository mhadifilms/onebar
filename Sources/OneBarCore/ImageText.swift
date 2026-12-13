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
    static let fileKeys:Set<URLResourceKey> = [.isRegularFileKey,.isExecutableKey,.isSymbolicLinkKey,.isAliasFileKey,.isPackageKey,.isDirectoryKey,.fileSizeKey,
        .contentModificationDateKey,.isUbiquitousItemKey,.ubiquitousItemDownloadingStatusKey,.isHiddenKey,.volumeIsLocalKey]
    static func eligible(_ url:URL, info:URLResourceValues) -> Bool {
        var file=stat()
        guard lstat(url.path,&file)==0, file.st_flags & UInt32(SF_DATALESS)==0,
              info.isRegularFile == true,info.isAliasFile != true,info.isSymbolicLink != true,info.isHidden != true,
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
