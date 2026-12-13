import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

/// A contact sheet is another view of the same local media matches. There is
/// no timeline adapter and no project, source file or clipboard is changed.
struct SheetRequest:Sendable {
    let query:LocalQuery
    let filter:String
    init?(_ raw:String,catalog:Catalog) {
        guard raw.utf8.count<=480,!Privacy.sensitive(raw),
              let match=raw.captures(#"^(?:(?:make|build|generate|create|show|give me)(?: me)?\s+)?(?:a |an |the )?(?:pdf )?(?:contact|proof)\s*sheet\b(.*)$"#) ??
                    raw.captures(#"^(?:find |show )?(.+?)\s+(?:and |then )+(?:make|create|build) (?:a )?contact sheet[.!]?$"#) else {return nil}
        var tail=match[1].replacing(#"^(?:of|for|from|with)\s+"#)
        let kind=tail.captures(#"^(?:(?:the|all|my|these|those|matching|every) )*(shots?|clips?|videos?|movies?|recordings?|frames?|stills?|photos?|images?|screenshots?|pictures?|files?|media|footage)\b(.*)$"#)
        if let kind {tail=kind[2]}
        tail=tail.replacing(#"^(?:(?:where|that|with|showing|show|shows|containing|matching|about|from|with the words|featuring|of|saying|says|for) )+"#)
        if let literal=tail.captures(#"^(?:(?:the )?(?:slate|sign|text|frame|title|caption|screen) )?(?:says?|shows?|reads?|saying|has|contains?)\s+(.+)$"#)?[1] {
            tail=literal
        }
        if tail.has(#"^(?:in |from )?(?:this |a |the |my |selected )?(?:folder|directory)$"#) {tail=""}
        var q=LocalQuery("file containing "+tail,catalog:catalog)
        q.focus = .file
        if let kind {
            if kind[1].has(#"^(?:shots?|clips?|videos?|movies?|recordings?|footage)$"#) {q.kind="movie"}
            else if kind[1].has(#"^(?:stills?|photos?|images?|screenshots?|pictures?)$"#) {q.kind="image"}
        }
        guard !q.privateQuery,q.path==nil,q.filename==nil else {return nil}
        filter=tail
        query=q
    }
    var canSearch:Bool {filter.isEmpty || !query.contentTerms.isEmpty}
    var suggestion:Suggestion {
        let scope=query.kind=="movie" ? "videos" : query.kind=="image" ? "images" : "images and videos"
        let detail=filter.isEmpty ? "One frame per file · Up to 24 local "+scope : "Find “"+filter+"” in local "+scope+" · Up to 24 files"
        return Suggestion(.sheet(self),190,"media-sheet","Make a contact sheet",detail,icon:"rectangle.grid.3x2",verb:"Choose folder")
    }
}

struct ContactSheet:Sendable {
    let pdf:Data
    let count:Int
    let limited:Bool
    var label:String {
        "\(count) "+(count==1 ? "frame" : "frames")+" · \(Int(ceil(Double(count)/9))) "+(count<=9 ? "page" : "pages")+(limited ? " · Sample limit reached" : "")
    }

    static func make(_ hits:[FileHit],under root:URL,limited:Bool) async throws -> Self {
        guard ContentReader.validFolder(root) else {throw OnebarError("The folder is no longer available.")}
        let data=NSMutableData()
        var page=CGRect(x:0,y:0,width:1080,height:824)
        let problem=OnebarError("Couldn’t create a contact sheet from these files.")
        guard let consumer=CGDataConsumer(data:data as CFMutableData),
              let ctx=CGContext(consumer:consumer,mediaBox:&page,nil) else {throw problem}
        var count=0
        let muted=CGColor(gray:0.68,alpha:1),white=CGColor(gray:0.96,alpha:1)
        func text(_ value:String,_ x:CGFloat,_ y:CGFloat,_ size:CGFloat,_ color:CGColor,bold:Bool=false,maxWidth:CGFloat=800) {
            let font=CTFontCreateWithName((bold ? "HelveticaNeue-Medium" : "HelveticaNeue") as CFString,size,nil)
            let attr:[NSAttributedString.Key:Any]=[NSAttributedString.Key(kCTFontAttributeName as String):font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String):color]
            let line=CTLineCreateWithAttributedString(NSAttributedString(string:value,attributes:attr))
            let dots=CTLineCreateWithAttributedString(NSAttributedString(string:"…",attributes:attr))
            ctx.textPosition=CGPoint(x:x,y:y)
            CTLineDraw(CTLineCreateTruncatedLine(line,maxWidth,.middle,dots) ?? line,ctx)
        }
        var seen=Set<URL>()
        let columns=hits.count==1 ? 1 : hits.count<=4 ? 2 : 3
        let cellWidth=(1008-CGFloat(columns-1)*18)/CGFloat(columns)
        let cellHeight=round(cellWidth*9/16)
        let strideY=columns==3 ? 236 : cellHeight+54
        for hit in hits {
            try Task.checkCancellation()
            guard count<24 else {break}
            guard !hit.sensitive,let source=hit.source,seen.insert(hit.url).inserted,
                  source.file.url==hit.url,source.folder==root.standardizedFileURL,
                  let (frame,seconds)=try await source.preview(at:hit.time,size:columns==1 ? 1280 : 720) else {continue}
            try Task.checkCancellation()
            if count%9 == 0 {
                if count>0 {ctx.endPDFPage()}
                ctx.beginPDFPage(nil)
                ctx.setFillColor(CGColor(gray:0.069,alpha:1));ctx.fill(page)
                text("Contact sheet",36,773,28,white,bold:true)
                text(String(format:"onebar     /     %02d",count/9+1),926,776,15,muted)
            }
            let x:CGFloat=36+CGFloat(count%columns)*(cellWidth+18)
            let y:CGFloat=746-cellHeight-CGFloat((count%9)/columns)*strideY
            let box=CGRect(x:x,y:y,width:cellWidth,height:cellHeight)
            ctx.setFillColor(CGColor(gray:0.02,alpha:1));ctx.fill(box)
            let ratio=min(box.width/CGFloat(frame.width),box.height/CGFloat(frame.height))
            let w=ratio*CGFloat(frame.width),h=ratio*CGFloat(frame.height)
            let imageBox=CGRect(x:box.midX-w/2,y:box.midY-h/2,width:w,height:h)
            // Keep thumbnails compact in the in-memory PDF.
            let jpeg=NSMutableData()
            if let dest=CGImageDestinationCreateWithData(jpeg,UTType.jpeg.identifier as CFString,1,nil) {
                CGImageDestinationAddImage(dest,frame,[kCGImageDestinationLossyCompressionQuality:0.86] as CFDictionary)
                if CGImageDestinationFinalize(dest),let provider=CGDataProvider(data:jpeg as CFData),
                   let image=CGImage(jpegDataProviderSource:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent) {
                    ctx.draw(image,in:imageBox)
                } else {throw problem}
            } else {throw problem}
            text(hit.url.lastPathComponent,x,y-22,15,white,bold:true,maxWidth:seconds==nil ? cellWidth:cellWidth-82)
            if let seconds {text(ContentReader.timestamp(seconds),x+cellWidth-71,y-22,14,muted)}
            count += 1
        }
        if count>0 {ctx.endPDFPage()}
        ctx.closePDF()
        try Task.checkCancellation()
        guard count>0 else {throw OnebarError("No matching frames in this folder. Try different words or a shorter clip.")}
        guard data.length<8_000_000 else {throw OnebarError("Choose fewer files for this sheet.")}
        return Self(pdf:data as Data,count:count,limited:limited || hits.count>24)
    }
    func save(to url:URL) throws {
        guard url.isFileURL,url.pathExtension.lowercased()=="pdf",!FileManager.default.fileExists(atPath:url.path)
        else {throw OnebarError("Choose a new PDF name. Existing files stay untouched.")}
        try pdf.write(to:url,options:.withoutOverwriting)
    }
}
