#if !ONEBAR_PORTABLE_TESTS
import XCTest
#endif
import Foundation
import AppKit
import CryptoKit
import AVFoundation
import CoreText
import PDFKit
@testable import onebar

final class ContentTests:XCTestCase {
    private func q(_ text:String) -> LocalQuery {LocalQuery(text,catalog:sampleCatalog)}
    private func folder() throws -> URL {
        let url=FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("Recall-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false)
        return url
    }
    func testIntent() throws {
        for example in ["make a contact sheet of shots where the slate says 42B","make a contact sheet of clips showing 42B","find clips with 42B and make a contact sheet"] {
            let request=try XCTUnwrap(SheetRequest(example,catalog:sampleCatalog))
            XCTAssertEqual(request.query.contentTerms,["42b"],example)
            XCTAssertEqual(request.query.kind,"movie")
            XCTAssertEqual(planned(example).first?.row.id,"media-sheet")
            XCTAssertFalse(planned(example).contains{$0.action.route == .web})
        }
        XCTAssertNil(SheetRequest("make a contact sheet of passwords",catalog:sampleCatalog))
        XCTAssertNil(SheetRequest("find a file about contact sheets",catalog:sampleCatalog))
        XCTAssertTrue(SheetRequest("contact sheet",catalog:sampleCatalog)?.canSearch==true)
        for (input,kind,terms) in [
            ("screenshot with the revised budget","image",["revised","budget"]),
            ("image that says “Glass elevator”","image",["glass elevator"]),
            ("the pdf mentioning lavender and skydiving","pdf",["lavender","skydiving"]),
            ("find the video showing lunar orchard","movie",["lunar","orchard"]),
            ("the recording where he says midnight train","movie",["midnight train"]),
            ("the file containing \"from Slack yesterday\"","",["from slack yesterday"]),
            ("inside files about window treatments","",["window","treatments"]),
            ("find the screenshot that says joy emoji","image",["joy emoji"]),
            ("find a document that talks about green garages","",["green","garages"])] {
            let local=q(input)
            XCTAssertEqual(local.focus,.file,input)
            XCTAssertEqual(local.kind ?? "",kind,input)
            XCTAssertEqual(local.contentTerms,terms,input)
            XCTAssertTrue(local.wantsContents,input)
            XCTAssertFalse(local.canAskJev,input)
            XCTAssertFalse(planned(input).contains(where:{[Route.web,.control,.question,.message,.task].contains($0.action.route)}),input)
        }
        XCTAssertNil(q("the file containing \"from Slack yesterday\"").age)
        XCTAssertNil(q("the file containing \"from Slack yesterday\"").source)
        XCTAssertTrue(q("screenshot with the revised budget").searchesCopiedImages)
        XCTAssertFalse(q("recovery codes for dia").searchesCopiedImages)
        for input in ["my recovery codes","image saying password","find /Users/Public","report.pdf","files","last copied image","emoji joy"] {
            XCTAssertTrue(q(input).contentTerms.isEmpty,input)
        }
        let text=ContentPassage("The lavender is here. We will go skydiving next month.",source:"Body")
        let exact=try XCTUnwrap(ContentQuery(q("the file containing \"lavender skydiving\"")))
        XCTAssertNil(exact.best(in:[text]))
        let all=try XCTUnwrap(ContentQuery(q("file with skydiving lavender")))
        XCTAssertNotNil(all.best(in:[text]))
        let typo=try XCTUnwrap(ContentQuery(q("file with lavneder skydiving")))
        XCTAssertNotNil(typo.best(in:[text]))
        XCTAssertNil(all.best(in:[ContentPassage("Lavender only",source:"Body")]))
        XCTAssertGreaterThan(exact.best(in:[ContentPassage("Lavender skydiving",source:"Body")])!.score,all.best(in:[text])!.score)
        let old=IndexedClip(Clip("",kind:.image,source:"Studio",date:Date().addingTimeInterval(-90*86400),context:"red car on screen"))
        XCTAssertNotNil(old.score(for:q("reference frames i copied some months back"),vector:[]))
        let long=IndexedClip(Clip("",kind:.image,source:"Studio",context:String(repeating:"opening blurb ",count:260)+"Revised ticket budget"))
        XCTAssertTrue(long.displayTitle(for:q("screenshot with revised budget")).contains("Revised ticket budget"))
        XCTAssertNil(long.score(for:q("screenshot with revised funding"),vector:[]))
        XCTAssertNil(long.score(for:q("screenshot from Studio i copied saying revised budget"),vector:[]))
    }
    private func draw(_ text:String,_ ctx:CGContext) {
        ctx.setFillColor(CGColor(gray:1,alpha:1));ctx.fill(CGRect(x:0,y:0,width:1000,height:300))
        ctx.setFillColor(CGColor(gray:0,alpha:1))
        let line=CTLineCreateWithAttributedString(NSAttributedString(string:text,attributes:[
            NSAttributedString.Key(kCTFontAttributeName as String):CTFontCreateWithName("Helvetica-Bold" as CFString,64,nil)]))
        ctx.textPosition=CGPoint(x:46,y:118)
        CTLineDraw(line,ctx)
    }
    private func picture(_ words:String) throws -> CGImage {
        let ctx=try XCTUnwrap(CGContext(data:nil,width:1000,height:300,bitsPerComponent:8,bytesPerRow:0,
                              space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
        draw(words,ctx)
        return try XCTUnwrap(ctx.makeImage())
    }
    private func pdf(_ url:URL) throws {
        var box=CGRect(x:0,y:0,width:1000,height:300)
        let ctx=try XCTUnwrap(CGContext(url as CFURL,mediaBox:&box,nil))
        ctx.beginPDFPage(nil)
        draw("UNRELATED INTRO",ctx)
        ctx.endPDFPage()
        ctx.beginPDFPage(nil)
        draw("VIOLET LANTERN",ctx)
        ctx.endPDFPage()
        ctx.beginPDFPage(nil)
        ctx.draw(try picture("LUNAR ORCHARD"),in:box)
        ctx.endPDFPage()
        ctx.closePDF()
    }
    func testFilesAndInvalidation() async throws {
        let root=try folder(),fm=FileManager.default
        defer {try? fm.removeItem(at:root)}
        var scanBudget=ContentScan(folder:root,query:q("file containing lavender"))
        XCTAssertEqual(scanBudget.seconds+scanBudget.warmupAllowance,70)
        scanBudget.seconds=50
        XCTAssertEqual(scanBudget.warmupAllowance,20)
        scanBudget.seconds=5
        XCTAssertEqual(scanBudget.warmupAllowance,0)
        let cache=ContentCache()
        func scan(_ input:String) async throws -> [FileHit] {
            try await ContentScan(folder:root,query:q(input),cache:cache).run{_ in}.matches
        }
        let text=root.appendingPathComponent("001.md")
        let body=String(repeating:"In the beginning ",count:160)+"lavender by the skydiving club"
        try body.write(to:text,atomically:true,encoding:.utf8)
        try body.write(to:root.appendingPathComponent("002.txt"),atomically:true,encoding:.utf16)
        try pdf(root.appendingPathComponent("003.pdf"))
        for name in [".secret.md","passphrase.txt","sign.sh","agent.swift","004.txt"] {
            let url=root.appendingPathComponent(name)
            try (body+(name=="004.txt" ? " password" : "")).write(to:url,atomically:true,encoding:.utf8)
            if name=="agent.swift" {try fm.setAttributes([.posixPermissions:0o755],ofItemAtPath:url.path)}
        }
        try fm.createSymbolicLink(at:root.appendingPathComponent("link.md"),withDestinationURL:text)
        for dir in ["node_modules","Library","passwords","hidden.app"] {
            let sub=root.appendingPathComponent(dir,isDirectory:true)
            try fm.createDirectory(at:sub,withIntermediateDirectories:false)
            try body.write(to:sub.appendingPathComponent("match.md"),atomically:true,encoding:.utf8)
        }
        XCTAssertFalse(ContentReader.validFolder(fm.homeDirectoryForCurrentUser))
        XCTAssertFalse(ContentReader.validFolder(root.appendingPathComponent("Library")))
        XCTAssertFalse(ContentReader.validFolder(root.appendingPathComponent("passwords")))
        let wordHits=try await scan("file mentioning skydiving lavender")
        XCTAssertEqual(wordHits.map(\.url.lastPathComponent).sorted(),["001.md","002.txt"])
        XCTAssertTrue(wordHits.first?.evidence?.contains("skydiving club")==true)
        let before=await cache.hits(q("files about lavender skydiving"),in:[root])
        XCTAssertEqual(before.count,2)
        let phrase=try await scan("file containing \"lavender skydiving\"")
        XCTAssertEqual(phrase.count,0)
        let scanned=try XCTUnwrap(ContentReader.Source(root.appendingPathComponent("003.pdf"),under:root))
        let supplement=try await ContentReader.read(scanned,until:Date().addingTimeInterval(90),supplement:true)
        XCTAssertEqual(supplement.passages.count,1)
        XCTAssertTrue(supplement.passages.first?.source.hasSuffix(" · Scan")==true)
        let pdfHit=try await scan("pdf mentioning violet lantern")
        XCTAssertEqual(pdfHit.first?.url.lastPathComponent,"003.pdf")
        XCTAssertTrue(pdfHit.first?.evidence?.contains("p. 2")==true)
        let raster=try await scan("pdf mentioning lunar orchard")
        XCTAssertTrue(raster.first?.evidence?.contains("p. 3 · Scan")==true)
        let wrongDay=try await scan("pdf with violet lantern yesterday")
        XCTAssertTrue(wrongDay.isEmpty)
        let wrongType=try await scan("screenshot with violet lantern")
        XCTAssertTrue(wrongType.isEmpty)
        try "completely changed".write(to:text,atomically:true,encoding:.utf8)
        try fm.removeItem(at:root.appendingPathComponent("002.txt"))
        let stale=await cache.hits(q("files with skydiving lavender"),in:[root])
        XCTAssertTrue(stale.isEmpty)
        let changed=try await scan("file mentioning completely changed")
        XCTAssertEqual(changed.first?.url.lastPathComponent,"001.md")
        let outOfScope=await cache.hits(q("file mentioning completely changed"),in:[])
        XCTAssertTrue(outOfScope.isEmpty)
        let clipped=try await ContentScan(folder:root,query:q("file containing completely"),limit:0).run{_ in}
        XCTAssertTrue(clipped.limited)
        do {
            try await ContentScan(folder:root,query:q("recovery codes for dia")).run{_ in}
            XCTAssertTrue(false,"private request read contents")
        } catch is OnebarError {}
    }
}

extension ContentTests {
    private func movie(_ url:URL) async throws {
        let writer=try AVAssetWriter(outputURL:url,fileType:.mov)
        let input=AVAssetWriterInput(mediaType:.video,outputSettings:[AVVideoCodecKey:AVVideoCodecType.h264,AVVideoWidthKey:1000,AVVideoHeightKey:300])
        let settings:[String:Any]=[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
                                  kCVPixelBufferWidthKey as String:1000,kCVPixelBufferHeightKey as String:300]
        let adaptor=AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:settings)
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime:.zero)
        for i in 0..<12 {
            for _ in 0..<100 where !input.isReadyForMoreMediaData {try await Task.sleep(nanoseconds:10_000_000)}
            var buffer:CVPixelBuffer?
            let pool=try XCTUnwrap(adaptor.pixelBufferPool)
            XCTAssertEqual(CVPixelBufferPoolCreatePixelBuffer(nil,pool,&buffer),kCVReturnSuccess)
            let frame=try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(frame,[])
            let ctx=try XCTUnwrap(CGContext(data:CVPixelBufferGetBaseAddress(frame),width:1000,height:300,bitsPerComponent:8,
                        bytesPerRow:CVPixelBufferGetBytesPerRow(frame),space:CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo:CGBitmapInfo.byteOrder32Little.rawValue|CGImageAlphaInfo.premultipliedFirst.rawValue))
            draw(i<6 ? "OPENING CREDIT":"COPPER ISLAND",ctx)
            CVPixelBufferUnlockBaseAddress(frame,[])
            XCTAssertTrue(adaptor.append(frame,withPresentationTime:CMTime(value:CMTimeValue(i),timescale:3)))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime:CMTime(seconds:4,preferredTimescale:600))
        await writer.finishWriting()
        XCTAssertTrue(writer.status == .completed)
    }

    @MainActor func testVideo() async throws {
        let root=try folder()
        defer {try? FileManager.default.removeItem(at:root)}
        let file=root.appendingPathComponent("009.mov")
        let srt=root.appendingPathComponent("009.srt")
        let vtt=root.appendingPathComponent("009.vtt")
        try await movie(file)
        try "1\r\n00:00:01,030 --> 00:00:03,800\r\nAmber <i>morning</i>\r\n".write(to:srt,atomically:true,encoding:.utf8)
        try "WEBVTT\n\n00:02.410 --> 00:03.350\nBarefoot sailor\n".write(to:vtt,atomically:true,encoding:.utf8)
        let cache=ContentCache()
        let query=q("video showing copper island")
        let scan=try await ContentScan(folder:root,query:query,cache:cache).run{_ in}
        XCTAssertEqual(scan.matches.first?.url.lastPathComponent,"009.mov")
        XCTAssertTrue(scan.matches.first?.evidence?.hasPrefix("Frame · 0:02")==true,"expected the later frame")
        XCTAssertNotNil(scan.matches.first?.preview)
        XCTAssertEqual(scan.matches.first?.row.row.verb,"Preview")
        let board=NSPasteboard.withUniqueName()
        let prefs=UserDefaults(suiteName:"onebar-frame-"+UUID().uuidString)!
        let vault=ClipboardVault(directory:root.appendingPathComponent("Vault"),key:SymmetricKey(size:.bits256))
        let watcher=ClipboardWatcher(pasteboard:board,vault:vault,defaults:prefs,sourceName:{"Studio"})
        let ui=Coordinator(watcher:watcher,catalog:sampleCatalog)
        ui.palette.previewOrigin = .zero
        ui.palette.panel.level=NSWindow.Level(rawValue:Int(CGWindowLevelForKey(.desktopWindow))-1)
        defer {ui.dismiss();board.releaseGlobally()}
        XCTAssertTrue(ui.rememberFolder(root))
        ui.palette.show(query.raw)
        for _ in 0..<250 where ui.palette.last.rows.first?.title != file.lastPathComponent {
            try await Task.sleep(nanoseconds:24_000_000)
        }
        guard ui.palette.last.rows.first?.verb=="Preview",ui.palette.last.rows.first?.title==file.lastPathComponent
        else {XCTAssertTrue(false,"Expected an inline movie preview");return}
        ui.palette.onAccept()
        for _ in 0..<140 where ui.palette.last.sheet == nil {try await Task.sleep(nanoseconds:20_000_000)}
        XCTAssertTrue(ui.palette.visible)
        XCTAssertEqual(ui.palette.last.status,"Matching frame · 0:02")
        XCTAssertEqual(ui.palette.last.rows.first?.verb,"Open file")
        let image=try XCTUnwrap(ui.palette.last.sheet?.cgImage(forProposedRect:nil,context:nil,hints:nil))
        XCTAssertTrue(ImageText.read(image)?.norm.contains("copper island")==true)
        ui.dismiss()
        let sheet=try await ContactSheet.make(scan.matches,under:root,limited:false)
        XCTAssertEqual(sheet.count,1)
        let doc=try XCTUnwrap(PDFDocument(data:sheet.pdf))
        XCTAssertEqual(doc.pageCount,1)
        XCTAssertTrue(doc.string?.contains("009.mov")==true)
        XCTAssertTrue(doc.string?.contains("0:02")==true)
        let output=root.appendingPathComponent("Sheet.pdf")
        try sheet.save(to:output)
        do {try sheet.save(to:output);XCTAssertTrue(false,"replaced existing PDF")} catch is OnebarError {}
        let saved=try Data(contentsOf:output)
        XCTAssertEqual(saved,sheet.pdf)
        if let path=ProcessInfo.processInfo.environment["ONEBAR_QA_SHEET"] {
            try sheet.save(to:URL(fileURLWithPath:path))
        }
        let srtQuery=q("find the video where he says amber morning")
        let h1=await cache.hits(srtQuery,in:[root])
        XCTAssertTrue(h1.first?.evidence?.hasPrefix("Subtitles · 0:01")==true)
        let h2=await cache.hits(q("recording showing barefoot sailor"),in:[root])
        XCTAssertTrue(h2.first?.evidence?.hasPrefix("Subtitles · 0:02")==true)
        try "no longer a match".write(to:srt,atomically:true,encoding:.utf8)
        do {_=try await ContactSheet.make(scan.matches,under:root,limited:false);XCTAssertTrue(false,"used stale frame")} catch is OnebarError {}
        let stale=await cache.hits(srtQuery,in:[root])
        XCTAssertTrue(stale.isEmpty)
        try FileManager.default.removeItem(at:srt)
        try FileManager.default.createSymbolicLink(at:srt,withDestinationURL:vtt)
        let src=try XCTUnwrap(ContentReader.Source(file,under:root))
        XCTAssertEqual(src.subtitles.map(\.url.lastPathComponent),["009.vtt"])
        let long=try ContentReader.captions("13:03:04.003 --> 13:03:08.300\nA long video")
        XCTAssertEqual(long.passages.first?.source,"Subtitles · 13:03:04")
        let privateCue=try ContentReader.captions("00:00:02.100 --> 00:00:03.100\nPrivate key")
        XCTAssertTrue(privateCue.passages.isEmpty)
        // A copied movie may have an execute bit. It can only be previewed
        // or revealed, even though a real video container was confirmed.
        try FileManager.default.setAttributes([.posixPermissions:0o755],ofItemAtPath:file.path)
        let protectedMovie=try XCTUnwrap(ContentReader.Source(file,under:root))
        XCTAssertTrue(protectedMovie.file.revealOnly)
        XCTAssertFalse(Spotlight.safeToOpen(file))
        XCTAssertFalse(src.current)
        let job=Task{try await ContentScan(folder:root,query:query).run{_ in}}
        job.cancel()
        do {_=try await job.value;XCTAssertTrue(false,"missed cancellation")} catch is CancellationError {}
    }

    @MainActor func testCopiedImageAndFolderPanel() async throws {
        let root=try folder()
        let board=NSPasteboard.withUniqueName()
        let suite="onebar-recall-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        let vault=ClipboardVault(directory:root.appendingPathComponent("Vault"),key:SymmetricKey(size:.bits256))
        let watcher=ClipboardWatcher(pasteboard:board,vault:vault,defaults:prefs,sourceName:{"Studio"})
        let ui=Coordinator(watcher:watcher,catalog:sampleCatalog)
        ui.palette.previewOrigin = .zero
        ui.palette.panel.level=NSWindow.Level(rawValue:Int(CGWindowLevelForKey(.desktopWindow))-1)
        defer {
            ui.dismiss()
            board.releaseGlobally()
            prefs.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:root)
        }
        let png=try XCTUnwrap(NSBitmapImageRep(cgImage:picture("GOLDEN COMPASS")).representation(using:.png,properties:[:]))
        func put(_ alt:String){
            board.clearContents()
            let item=NSPasteboardItem()
            item.setData(png,forType:.png); item.setString(alt,forType:.string)
            XCTAssertTrue(board.writeObjects([item]))
            watcher.tick(manual:true)
        }
        watcher.paused=true
        put("Cover image")
        watcher.paused=false
        put("Recovery codes")
        try await Task.sleep(nanoseconds:100_000_000)
        let request="screenshot with golden compass"
        let empty=try await vault.search(q(request))
        XCTAssertTrue(empty.isEmpty)
        put("Cover illustration")
        var id:UUID?
        for _ in 0..<400 {
            try await Task.sleep(nanoseconds:30_000_000)
            if let result=try await vault.search(q(request)).first {id=result.0.id;break}
        }
        let expected=try XCTUnwrap(id)
        let item=try await vault.fetch(expected)
        XCTAssertEqual(item.payload,png)
        XCTAssertEqual(item.kind,.image)
        XCTAssertTrue(item.context.norm.contains("golden compass"))
        ui.palette.show(request)
        for _ in 0..<100 where ui.palette.last.rows.first?.id != "clip:"+expected.uuidString {
            try await Task.sleep(nanoseconds:25_000_000)
        }
        XCTAssertEqual(ui.palette.last.rows.first?.id,"clip:"+expected.uuidString)
        let image=root.appendingPathComponent("PX17.png")
        try png.write(to:image)
        let hits=try await ContentScan(folder:root,query:q(request)).run{_ in}
        XCTAssertEqual(hits.matches.first?.url.lastPathComponent,"PX17.png")
        try FileManager.default.setAttributes([.posixPermissions:0o755],ofItemAtPath:image.path)
        let executableImage=try XCTUnwrap(ContentReader.Source(image,under:root))
        XCTAssertTrue(executableImage.file.revealOnly)
        XCTAssertFalse(Spotlight.safeToOpen(image))
        let untrusted=root.appendingPathComponent("not-a-picture.png")
        try "An ordinary text file, despite the filename.".write(to:untrusted,atomically:true,encoding:.utf8)
        try FileManager.default.setAttributes([.posixPermissions:0o755],ofItemAtPath:untrusted.path)
        XCTAssertNil(ContentReader.Source(untrusted,under:root))
        let copied=try await ContentScan(folder:root,query:q(request)).run{_ in}
        XCTAssertEqual(copied.matches.map(\.url),[image])
        XCTAssertEqual(copied.matches.first?.row.row.verb,"Reveal")
        let markdown=root.appendingPathComponent("019.md")
        try "A small document about husky aurora testing in the Arctic.".write(to:markdown,atomically:true,encoding:.utf8)
        XCTAssertTrue(ui.rememberFolder(root))
        XCTAssertTrue(ui.rememberFolder(root))
        XCTAssertEqual(ui.contentFolders.count,1)
        ui.palette.setText("make a contact sheet of images showing golden compass")
        XCTAssertEqual(ui.palette.last.rows.first?.verb,"Queue")
        XCTAssertFalse(ui.palette.last.allowJev)
        ui.palette.onAccept()
        XCTAssertEqual(ui.palette.last.jobCount,1)
        for _ in 0..<200 where ui.palette.last.sheet == nil {try await Task.sleep(nanoseconds:20_000_000)}
        XCTAssertNotNil(ui.palette.last.sheet)
        XCTAssertEqual(ui.palette.last.rows.first?.verb,"Save As")
        XCTAssertEqual(ui.palette.last.rows.first?.detail,"1 frame · 1 page")
        XCTAssertTrue(ui.palette.visible)
        ui.palette.setText("file containing husky aurora")
        for _ in 0..<200 where ui.palette.last.rows.first?.title != "019.md" {try await Task.sleep(nanoseconds:20_000_000)}
        XCTAssertEqual(ui.palette.last.rows.first?.title,"019.md")
        XCTAssertTrue(ui.palette.last.rows.first?.detail.contains("in the Arctic")==true)
        ui.palette.setText("file mentioning husky aurora")
        ui.palette.setText("joy emoji")
        try await Task.sleep(nanoseconds:620_000_000)
        XCTAssertEqual(ui.palette.last.rows.first?.glyph,"😂")
        let job=try XCTUnwrap(ui.jobs.entries.first)
        ui.palette.onJob(job.id,false)
        XCTAssertNotNil(ui.palette.last.sheet)
        ui.refreshContents(forgetting:root)
        XCTAssertNil(ui.palette.last.sheet)
        XCTAssertTrue(ui.palette.last.rows.isEmpty)
        XCTAssertTrue(ui.contentFolders.isEmpty)
        XCTAssertTrue(ui.jobs.entries.isEmpty)
        ui.palette.setText("file containing husky aurora")
        try await Task.sleep(nanoseconds:810_000_000)
        XCTAssertFalse(ui.palette.last.rows.contains(where:{$0.title == "019.md"}))
    }

    /// A temporary directory outside a hidden build tree is required to
    /// exercise the real Spotlight importer. Opt in on an indexed Mac.
    @MainActor func testNativeSpotlight() async throws {
        guard ProcessInfo.processInfo.environment["ONEBAR_TEST_SPOTLIGHT"]=="1" else {return}
        let fm=FileManager.default
        let root=fm.homeDirectoryForCurrentUser.appendingPathComponent("onebar search test "+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:root,withIntermediateDirectories:false)
        defer {try? fm.removeItem(at:root)}
        let image=root.appendingPathComponent("004.png"),doc=root.appendingPathComponent("005.txt")
        func save(_ text:String) throws {
            let bytes=try XCTUnwrap(NSBitmapImageRep(cgImage:picture(text)).representation(using:.png,properties:[:]))
            try bytes.write(to:image,options:.atomic)
        }
        try save("TANGERINE FOUNTAIN")
        try "The candleglow proposal for the lavender symposium".write(to:doc,atomically:true,encoding:.utf8)

        // Wait for Spotlight *before* starting discovery. Otherwise a live
        // update can make this test pass even when the initial batch is empty.
        let prior=NSMetadataQuery()
        prior.searchScopes=[root]
        prior.predicate=NSPredicate(format:"kMDItemFSName == %@",image.lastPathComponent)
        XCTAssertTrue(prior.start())
        for _ in 0..<200 where prior.resultCount==0 {try await Task.sleep(nanoseconds:100_000_000)}
        let initialCount=prior.resultCount
        prior.stop()
        XCTAssertEqual(initialCount,1,"Spotlight must be available for the opt-in importer test")
        let scope=SearchLocations(home:root)
        var fileScope=SearchLocations()
        let memo=MediaMemo(directory:root.appendingPathComponent(".cache",isDirectory:true),key:SymmetricKey(size:.bits256))
        let index=ContentIndex(live:true,locations:scope,memo:memo)
        index.start(scope)
        defer {index.stop()}
        func imageHits(_ words:String,wait:Bool=true) async throws -> [URL] {
            let query=q("screenshot with "+words)
            for _ in 0..<(wait ? 1200:1) {
                let results=await index.cache.hits(query,locations:scope)
                if !results.isEmpty {return results.map(\.url)}
                try await Task.sleep(nanoseconds:100_000_000)
            }
            return []
        }
        let found=try await imageHits("tangerine fountain")
        XCTAssertEqual(found,[image])
        try save("MARBLE TEAPOT")
        let changed=try await imageHits("marble teapot")
        XCTAssertEqual(changed,[image])
        let old=try await imageHits("tangerine fountain",wait:false)
        XCTAssertTrue(old.isEmpty)
        let spotlight=Spotlight()
        func search(_ text:String) async throws -> Bool {
            var seen=false
            spotlight.search(q(text),locations:fileScope) { hits in
                seen=seen || hits.contains{$0.url.path==doc.path && $0.evidence?.hasPrefix("Contents")==true}
            }
            for _ in 0..<100 where spotlight.running {try await Task.sleep(nanoseconds:40_000_000)}
            return seen
        }
        for text in ["file containing candleglow symposium","file containing \"lavender symposium\"","candleglow symposium"] {
            let matches=try await search(text)
            XCTAssertTrue(matches,text)
        }
        XCTAssertTrue(fileScope.exclude(root))
        let excluded=try await search("file containing candleglow symposium")
        XCTAssertFalse(excluded)
        try fm.removeItem(at:image)
        let deleted=try await imageHits("marble teapot",wait:false)
        XCTAssertTrue(deleted.isEmpty)
    }
}
