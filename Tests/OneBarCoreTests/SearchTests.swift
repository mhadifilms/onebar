#if !ONEBAR_PORTABLE_TESTS
import XCTest
#endif
import Foundation
import AppKit
import CryptoKit
import Security
@testable import onebar

private actor ProgressRecorder {
    var last: ContentScan.Progress?
    func record(_ p:ContentScan.Progress) { last = p }
}
private func localSearch(_ s:String) -> LocalQuery { LocalQuery(s,catalog:sampleCatalog) }
private func makeDirectory() throws -> URL {
    let path = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("onebar-test-"+UUID().uuidString,isDirectory:true)
    try FileManager.default.createDirectory(at:path,withIntermediateDirectories:false)
    return path
}

final class SearchTests:XCTestCase {
    func testEmoji() throws {
        let index = EmojiIndex.shared
        XCTAssertGreaterThan(index.entries.count,3700)
        for (text,expected) in [("cipyright emoji","©️"),("emoji woman astronaut","👩‍🚀"),("service dog emoji","🐕‍🦺"),
                                ("emoji thumbs up dark skin tone","👍🏿"),("emoji flag pakistan","🇵🇰"),
                                ("emoji fire","🔥"),(":salute:","🫡"),("emoji heart on fire","❤️‍🔥"),
                                ("emoji command","⌘"),("emoji check","✅"),("emoji red heart","❤️")] {
            let result=index.search(localSearch(text))
            XCTAssertEqual(result.first?.0.glyph,expected,text)
        }
        XCTAssertEqual(index.search(localSearch("emoji")).count,5)
        XCTAssertTrue(index.search(localSearch("emoji yxzyyyy")).isEmpty)
        for (query,glyph) in [("emoji jyo","😂"),("joyy emjoi","😂"),("copy laughing crying emoji","😂"),
                            ("emoji red flag","🚩"),("sobbing emoji","😭"),("mind blowing emoji","🤯"),
                            ("emoji film reel","🎞️"),("emoji up side down","🙃"),("keyboard command symbol","⌘"),
                            ("copyright symbol","©️"),("degree symbol","°"),("emoji clipboard","📋"),
                            (":thumbsup::skin-tone-3:","👍🏼"),("emoji infinity","♾️"),("emoji input symbols","🔣"),
                            ("emoji transgender symbol","⚧️"),("©","©️"),("🫡","🫡")] {
            let q = localSearch(query)
            XCTAssertEqual(q.focus,.emoji,query)
            XCTAssertEqual(index.search(q).first?.0.glyph,glyph,query)
        }
        for text in [":waving_hand_tone1:",":smiling_face_with_3_hearts:","credit card emoji","emoji Japanese “secret” button"] {
            let q = localSearch(text)
            XCTAssertEqual(q.focus,.emoji)
            XCTAssertFalse(q.canAskJev)
            XCTAssertFalse(index.search(q).isEmpty)
        }
        for text in [":unknown_private_token_78633:", "emoji credit card number", "my recovery codes emoji", "emoji :github_pat_0123456789:"] {
            let q = localSearch(text)
            XCTAssertTrue(q.privateQuery,text)
            XCTAssertFalse(q.canAskJev)
            XCTAssertTrue(index.search(q).isEmpty)
        }
        XCTAssertEqual(index.search(localSearch("emoji keycap: *")).first?.0.glyph,"*️⃣")
        XCTAssertEqual(index.search(localSearch("emoji keycap: #")).first?.0.glyph,"#️⃣")
        XCTAssertTrue(index.search(localSearch("emoji 😂"),limit:0).isEmpty)
    }
    @MainActor func testFiles() throws {
        let plain = localSearch("parsec"), explicitFiles = localSearch("files parsec")
        for path in ["go/pkg/mod/github.com/hashicorp/testdata/FuzzParseConfig",
                     "Local Sites/work/wp-content/plugins/styles/cssparse.css",
                     "miniconda3/lib/python3.11/site-packages/argparse.py",
                     "Code/__pycache__/parsec.pyc","Code/vendor/library/Parsec.h",
                     "Scratch/FuzzParseConfig","Scratch/cssparse.css","Scratch/argparse.cpython-311.pyc"] {
            let url = URL(fileURLWithPath:"/Users/test/"+path)
            XCTAssertFalse(Spotlight.relevant(url,query:plain),path)
            XCTAssertTrue(Spotlight.relevant(url,query:explicitFiles),path)
        }
        for title in ["Parsec Notes.pdf","my-parsec.txt","MyParsecNotes.md","parsec.png"] {
            XCTAssertTrue(Spotlight.relevant(URL(fileURLWithPath:"/Users/test/"+title),query:plain),title)
        }
        XCTAssertTrue(Spotlight.relevant(URL(fileURLWithPath:"/Users/test/site-packages/cssparse.css"),query:localSearch("cssparse.css")))
        let q=localSearch("the meme from 10th grade of ari wearng sunglasses saying deal with it")
        XCTAssertEqual(q.focus,.file); XCTAssertEqual(q.kind,"image");XCTAssertEqual(q.exactPhrase,"deal with it")
        XCTAssertTrue(q.keywords.contains("ari") && q.keywords.contains("sunglasses"))
        XCTAssertFalse(Spotlight.matchesCaptionHints("visa documents and sunglasses",query:q))
        XCTAssertFalse(Spotlight.matchesCaptionHints("birthday",query:q))
        XCTAssertTrue(Spotlight.matchesCaptionHints("Ari in sunglasses",query:q))
        XCTAssertTrue(Spotlight.matchesCaptionHints("deal-with-it.png",query:q))
        XCTAssertTrue(planned(q.raw).contains(where:{$0.row.id == "ocr"}))
        XCTAssertTrue(Spotlight.recentFiles(localSearch("files ")))
        XCTAssertTrue(Spotlight.recentFiles(localSearch("find files")))
        XCTAssertTrue(Spotlight.recentFiles(localSearch("find the last file i downloaded")))
        XCTAssertTrue(Spotlight.terms(localSearch("recent files")).isEmpty)
        XCTAssertFalse(Spotlight.recentFiles(localSearch("files privacy")))
        for (term,folder) in [("Downloads","Downloads"),("open my Documents","Documents"),("show Pictures folder","Pictures"),
                              ("Applications","Applications"),("open my Desktop","Desktop")] {
            let request=localSearch(term)
            XCTAssertTrue(request.isFolderShortcut,term)
            XCTAssertEqual(request.location?.lastPathComponent,folder)
            let pick = try XCTUnwrap(planned(term).first)
            XCTAssertEqual(pick.action.route,.file,term)
            XCTAssertTrue(pick.completion?.hasSuffix(folder+"/") == true)
        }
        let scoped=localSearch("find keynote in my Downloads")
        XCTAssertEqual(scoped.location?.lastPathComponent,"Downloads")
        XCTAssertEqual(scoped.keywords,["keynote"])
        XCTAssertFalse(scoped.isFolderShortcut)
        let home = FileManager.default.homeDirectoryForCurrentUser
        let paths = Spotlight.pathMatches("~")
        XCTAssertEqual(paths.first?.url.path,home.path)
        XCTAssertEqual(paths.first?.completion,"~/")
        if FileManager.default.fileExists(atPath:home.appendingPathComponent("Downloads").path) {
            let items = Spotlight.pathMatches("~/Downloa")
            XCTAssertEqual(items.first?.url.lastPathComponent,"Downloads")
            XCTAssertEqual(items.first?.completion,"~/Downloads/")
        }
        for path in ["~/.ssh/","~/../","//","/private/","/Users/","~/Library/","~/Documents/recovery codes"] {
            XCTAssertTrue(Spotlight.pathMatches(path).isEmpty)
        }
        for text in ["~/Down","open ~/Documents","show /Applications/","/Users/Shared","~/some folder"] {
            let request=localSearch(text)
            XCTAssertEqual(request.focus,.file)
            XCTAssertNotNil(request.path)
            XCTAssertFalse(request.canAskJev)
            XCTAssertNil(Jev.shape(text,local:request,proposals:[.web],exactHistory:false))
            XCTAssertTrue(planned(text).isEmpty)
        }
        for text in ["reel.mov","open Estimate.pdf","Find Last Cut 008.MP4","budget.xlsx","my screen.png","reel.mov in Documents"] {
            let request=localSearch(text)
            XCTAssertEqual(request.focus,.file,text)
            XCTAssertNotNil(request.filename,text)
            XCTAssertFalse(request.canAskJev,text)
            XCTAssertFalse(planned(text).contains(where:{$0.action.route == .web}),text)
        }
        XCTAssertEqual(localSearch("find boards.pdf in Downloads").filename,"boards.pdf")
        XCTAssertEqual(localSearch("find boards.pdf in Downloads").location?.lastPathComponent,"Downloads")
        XCTAssertFalse(Spotlight.allowed(URL(fileURLWithPath:"/Users/example/.hidden/file.txt")))
        XCTAssertFalse(Spotlight.allowed(URL(fileURLWithPath:"/Users/example/Documents/name.command")))
        let secure = localSearch("my recovery codes for dia browser")
        XCTAssertTrue(secure.privateQuery)
        XCTAssertTrue(Spotlight.matchesPrivateName("Dia Recovery Codes",query:secure))
        XCTAssertTrue(Spotlight.matchesPrivateName("dia_browser_recovery_codes_2026",query:secure))
        XCTAssertFalse(Spotlight.matchesPrivateName("Recovery album",query:secure))
        XCTAssertFalse(Spotlight.matchesPrivateName("media recovery codes",query:secure))
        XCTAssertTrue(Spotlight.matchesPrivateName("Dia backup codes",query:secure))
        XCTAssertTrue(Spotlight.matchesPrivateName("DiaEmergencyCodes",query:secure))
        XCTAssertFalse(Spotlight.matchesPrivateName("media emergency codes",query:secure))
        XCTAssertFalse(Spotlight.terms(secure).contains("dia"))
        XCTAssertTrue(Spotlight.terms(localSearch("654321")).isEmpty)
        let protectedRow = FileHit(url:URL(fileURLWithPath:"/private/dia-recovery-codes-test-token.txt"),score:120,sensitive:true,modified:nil).row.row
        XCTAssertFalse((protectedRow.id+protectedRow.title+protectedRow.detail).contains("test-token"))
        XCTAssertNil(protectedRow.application)
        XCTAssertEqual(protectedRow.verb,"Unlock")
    }
    @MainActor func testLocalFileFallback() async throws {
        let fm = FileManager.default
        let root = try makeDirectory()
        defer {try? fm.removeItem(at:root)}
        let names = ["Onebar-Zinnia-64583.txt","zinnia.txt","zinnia.png",".zinnia-hidden.txt","zinnia.command",
                     "zinnia-running.txt","zinnia password.txt","zinnia_backup_codes.txt","zinnia linked target.txt"]
        for name in names { try Data("private fixture content".utf8).write(to:root.appendingPathComponent(name)) }
        let sample = root.appendingPathComponent(names[0])
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:root.appendingPathComponent("zinnia-running.txt").path)
        try fm.createSymbolicLink(at:root.appendingPathComponent("zinnia-link.txt"),withDestinationURL:sample)
        for dir in ["test","deep/plus/more/four/five","Library","Zinnia.app","node_modules",".hidden"] {
            let path = root.appendingPathComponent(dir,isDirectory:true)
            try fm.createDirectory(at:path,withIntermediateDirectories:true)
            try Data("test".utf8).write(to:path.appendingPathComponent("zinnia-nested.txt"))
        }
        try fm.createSymbolicLink(at:root.appendingPathComponent("linked-folder"),withDestinationURL:root.appendingPathComponent("test"))
        XCTAssertFalse(Privacy.sensitiveFilename(sample))
        XCTAssertFalse(Privacy.sensitiveFilename(URL(fileURLWithPath:"/test/IMG_20240105_screenshot.png")))
        XCTAssertTrue(Privacy.secretValue("Onebar-Zinnia-64583"))
        XCTAssertTrue(Privacy.sensitiveFilename(URL(fileURLWithPath:"/test/secret-key-123456.txt")))
        XCTAssertTrue(Privacy.sensitiveFilename(URL(fileURLWithPath:"/test/ghp_123456789abcd.txt")))
        XCTAssertTrue(Spotlight.folders(for:localSearch("my recovery codes for dia browser")).isEmpty)
        XCTAssertTrue(Spotlight.folders(for:localSearch("files")).isEmpty)
        XCTAssertTrue(Spotlight.folders(for:localSearch("find zinnia in Home")).isEmpty)
        XCTAssertTrue(Spotlight.folders(for:localSearch("zinnia")).isEmpty)
        XCTAssertEqual(Spotlight.folders(for:localSearch("zinnia.png")).map(\.lastPathComponent),["Pictures"])
        XCTAssertFalse(Spotlight.allowed(LocalQuery.folder("music").appendingPathComponent("Music",isDirectory:true)))
        XCTAssertFalse(Spotlight.allowed(root.appendingPathComponent("Archive.musiclibrary")))
        XCTAssertFalse(Spotlight.allowed(root.appendingPathComponent("Private.photoslibrary")))
        XCTAssertEqual(Spotlight.folders(for:localSearch("find zinnia in Downloads")).map(\.lastPathComponent),["Downloads"])
        func localHits(_ input:String) -> [FileHit] {
            let q = localSearch(input)
            return Spotlight.names(q,in:[root],terms:Spotlight.terms(q))
        }
        let all = localHits("find zinnia in Pictures")
        let files = all.map(\.url.lastPathComponent).sorted()
        XCTAssertEqual(files,[names[0],names[1],names[2],names[8],"zinnia-nested.txt"].sorted())
        XCTAssertEqual(localHits("zinnia images in Pictures").map(\.url.lastPathComponent),["zinnia.png"])
        XCTAssertTrue(localHits("zinnia images yesterday in Pictures").isEmpty)
        XCTAssertEqual(localHits("zinnia images today in Pictures").count,1)
        XCTAssertTrue(localHits("files private fixture content in Pictures").isEmpty)
        let first=try XCTUnwrap(localHits(names[0]).first)
        XCTAssertEqual(first.url.standardizedFileURL.path,sample.standardizedFileURL.path)
        XCTAssertEqual(Spotlight.merged([first],[first]).count,1)
        let batch = (0...55).map { FileHit(url:root.appendingPathComponent("storyboard-\($0).jpg"),score:$0,sensitive:false,modified:nil) }
        let page = Spotlight.merged(batch,batch)
        XCTAssertEqual(page.count,48)
        XCTAssertEqual(page.first?.score,55)
        XCTAssertEqual(page.last?.score,8)
        let privateQuery = localSearch("my recovery codes for dia browser")
        XCTAssertTrue(Spotlight.offersFolder(privateQuery))
        for term in ["654321","Passwords","~","/Users/Shared/","clip","apps","files","image saying hello"] {
            XCTAssertFalse(Spotlight.offersFolder(localSearch(term)),term)
        }
        let selected = Spotlight.selectedFolder(root,query:localSearch(names[0]))
        XCTAssertTrue(selected.openedFolder)
        XCTAssertEqual(selected.matches.map(\.url.lastPathComponent),[names[0]])
        let ordinary = try XCTUnwrap(selected.matches.first)
        XCTAssertFalse(ordinary.sensitive)
        for rejected in [sample,root.appendingPathComponent(".hidden"),root.appendingPathComponent("linked-folder"),
                         root.appendingPathComponent("Zinnia.app"),root.appendingPathComponent("missing")] {
            let scan = Spotlight.selectedFolder(rejected,query:privateQuery)
            XCTAssertFalse(scan.openedFolder)
            XCTAssertEqual(scan.checked,0)
            XCTAssertTrue(scan.status.contains("readable"))
        }
        let empty = root.appendingPathComponent("Recovery Codes",isDirectory:true)
        try fm.createDirectory(at:empty,withIntermediateDirectories:false)
        let initial = Spotlight.selectedFolder(empty,query:privateQuery)
        XCTAssertTrue(initial.openedFolder)
        XCTAssertEqual(initial.checked,0)
        XCTAssertTrue(initial.status.contains("No eligible"))
        try Data("Dia recovery codes".utf8).write(to:empty.appendingPathComponent("Other recovery codes.txt"))
        let other = Spotlight.selectedFolder(empty,query:privateQuery)
        XCTAssertEqual(other.checked,1)
        XCTAssertTrue(other.matches.isEmpty,"do not search file contents or other identities")
        XCTAssertTrue(other.status.contains("0 found"))
        let privateFile = empty.appendingPathComponent("Dia Backup Codes-test-only.txt")
        try Data().write(to:privateFile)
        try Data().write(to:empty.appendingPathComponent("Dia recovery codes.command"))
        try fm.createSymbolicLink(at:empty.appendingPathComponent("Dia recovery codes link.txt"),withDestinationURL:privateFile)
        let found = Spotlight.selectedFolder(root,query:privateQuery)
        XCTAssertEqual(found.matches.count,1)
        let locked = try XCTUnwrap(found.matches.first)
        XCTAssertEqual(locked.url.standardizedFileURL.path,privateFile.standardizedFileURL.path)
        XCTAssertTrue(Spotlight.safeToOpen(locked.url))
        XCTAssertTrue(locked.sensitive)
        let view = locked.row
        XCTAssertNil(view.completion)
        XCTAssertNil(view.row.application)
        XCTAssertNil(view.row.thumbnail)
        XCTAssertEqual(view.row.verb,"Unlock")
        XCTAssertFalse((view.row.title + view.row.detail + view.row.id).lowercased().contains("test-only"))
        if case .file(_,true) = view.action {} else {XCTAssertTrue(false,"private match must require authentication")}
        XCTAssertTrue(Spotlight.names(privateQuery,in:[root],terms:Spotlight.terms(privateQuery)).isEmpty)
        XCTAssertTrue(Spotlight.selectedFolder(root,query:localSearch("find dia files")).matches.isEmpty)
        let search=Spotlight()
        var q=localSearch(names[0])
        q.location=root // Private test directory outside the user's Spotlight corpus.
        var final:[FileHit]=[],completed = false
        search.search(q) { hits in
            if !search.running {final = hits; completed = true}
        }
        for _ in 0..<160 where search.running {try await Task.sleep(nanoseconds:25_000_000)}
        XCTAssertTrue(completed,"final update must be delivered")
        XCTAssertEqual(final.map(\.url.standardizedFileURL.path),[sample.standardizedFileURL.path],"local result survived metadata completion")
        var stale = false
        search.search(q) { _ in stale = true }
        search.stop()
        try await Task.sleep(nanoseconds:170_000_000)
        XCTAssertFalse(stale)
        XCTAssertFalse(search.running)
    }

    func testRecallFilters() throws {
        for (query,app,phrase) in [("what did i copy from Slack yesterday","Slack",""),
                                   ("show me everything i copied from Slack last week","Slack",""),
                                   ("link from Slack about editing","Slack","editing"),
                                   ("thing i copied in Messenger about nova","Messenger","nova"),
                                   ("search for the last copied link from Slack","Slack",""),
                                   ("links I copied in the afternoon from Google Chrome","Google Chrome","afternoon")] {
            let q = localSearch(query)
            XCTAssertEqual(q.focus,.clipboard,query)
            XCTAssertEqual(q.source,app,query)
            XCTAssertEqual(q.keyphrase,phrase,query)
        }
        let frames = localSearch("reference frames i copied some months back")
        XCTAssertEqual(frames.focus,.clipboard);XCTAssertEqual(frames.kind,"image")
        XCTAssertEqual(frames.keyphrase,"reference frames")
        let old=Clip("",kind:.image,source:"Viewer",date:Date().addingTimeInterval(-75*86400),context:"reference frames")
        let now=Clip("",kind:.image,source:"Viewer",context:"reference frames")
        let recentText=Clip("reference frames",source:"Viewer")
        XCTAssertNotNil(IndexedClip(old).score(for:frames,vector:[]))
        XCTAssertNil(IndexedClip(now).score(for:frames,vector:[]))
        let clock = Date()
        let today = ClipSearch(localSearch("clipboard today"),vector:[],now:clock)
        let yesterday = ClipSearch(localSearch("clipboard yesterday"),vector:[],now:clock)
        XCTAssertNotNil(IndexedClip(now).score(today))
        XCTAssertNil(IndexedClip(now).score(yesterday))
        let midnight = Calendar.current.startOfDay(for:clock)
        let prior = IndexedClip(Clip("Before midnight",source:"Viewer",date:midnight.addingTimeInterval(-1)))
        XCTAssertNil(prior.score(today))
        XCTAssertNotNil(prior.score(yesterday))
        XCTAssertNil(IndexedClip(recentText).score(for:frames,vector:[]))
        let films=localSearch("from slack the youtube vid i copied that was about film")
        XCTAssertEqual(films.focus,.clipboard);XCTAssertEqual(films.source,"Slack");XCTAssertEqual(films.keyphrase,"film")
        XCTAssertTrue(films.youtube); XCTAssertEqual(films.kind,"link")
        let video=Clip("https://youtu.be/example",kind:.link,source:"Slack",context:"A short film about mountains")
        let wrongSource=Clip(video.text,kind:.link,source:"Other",context:video.context)
        let otherURL=Clip("https://example.org/film",kind:.link,source:"Slack",context:video.context)
        let otherTopic=Clip("https://youtube.com/watch?v=example",kind:.link,source:"Slack",context:"Mathematics")
        let quality = try XCTUnwrap(IndexedClip(video).score(for:films,vector:[]))
        XCTAssertNil(IndexedClip(wrongSource).score(for:films,vector:[]))
        XCTAssertNil(IndexedClip(otherURL).score(for:films,vector:[]))
        XCTAssertGreaterThan(quality,IndexedClip(otherTopic).score(for:films,vector:[]) ?? 0)
        let implied=localSearch("nova 4.1 is crazy")
        XCTAssertNil(implied.focus)
        let recalled = IndexedClip(Clip("Wow! Nova 4.1 is crazy.",source:"Writer"))
        XCTAssertGreaterThan(recalled.score(for:implied,vector:[]) ?? 0,130)
        XCTAssertNil(recalled.score(for:localSearch("my recovery codes for dia browser"),vector:[]))
        XCTAssertTrue(ClipSafety.excluded(["org.nspasteboard.ConcealedType"],source:"Any"))
        XCTAssertTrue(ClipSafety.excluded(["org.nspasteboard.TransientType"],source:"Any"))
        XCTAssertTrue(ClipSafety.excluded([],source:"Password manager"))
        XCTAssertTrue(ClipSafety.excluded([],source:"onebar"))
        for value in ["123456","recovery_codes.txt","aB7$exampleValue","https://example.org/?access_token=abcdefghi",
                      "-----BEGIN RSA PRIVATE KEY-----","4444 3333 2222 1111","https://a:b@example.org/private",
                      "X_API_KEY=ABCDEFGH","github_pat_123456789abcdef","my verification code is 081234"] {
            XCTAssertFalse(ClipSafety.allowed(Clip(value,source:"Editor")),value)
        }
    }
    @MainActor func testEncryptedPasteboard() async throws {
        let root=try makeDirectory()
        defer {try? FileManager.default.removeItem(at:root)}
        // Exercise the macOS keychain round trip without using onebar's key or
        // the system clipboard. This unique test item is deleted on every exit.
        let service = "com.mhadifilms.onebar.test." + UUID().uuidString
        let key = try ClipKey.load(service:service)
        defer {
            let test:[CFString:Any] = [kSecClass:kSecClassGenericPassword,kSecAttrService:service,kSecAttrAccount:"local-v1",kSecAttrSynchronizable:false]
            XCTAssertEqual(SecItemDelete(test as CFDictionary),errSecSuccess)
        }
        let nextKey = try ClipKey.load(service:service)
        XCTAssertEqual(key.bitCount,256)
        XCTAssertTrue(key == nextKey)
        let vault=ClipboardVault(directory:root,key:key,maxCount:3,maxBytes:4_000_000)
        let board=NSPasteboard.withUniqueName()
        defer {board.releaseGlobally()}
        let suite = "onebar-tests-" + UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer {prefs.removePersistentDomain(forName:suite)}
        let watcher=ClipboardWatcher(pasteboard:board,vault:vault,defaults:prefs,sourceName:{"Test Editor"})
        watcher.paused = false
        let text="nova 4.1 is crazy"
        board.clearContents();board.setString(text,forType:.string)
        watcher.tick(manual:true)
        let query=localSearch(text)
        var found = [(IndexedClip,Int)]()
        for _ in 0..<35 {
            try await Task.sleep(nanoseconds:30_000_000)
            found = try await vault.search(query)
            if !found.isEmpty {break}
        }
        let first=try XCTUnwrap(found.first)
        XCTAssertEqual(first.0.source,"Test Editor")
        XCTAssertGreaterThan(first.1,130)
        let file=root.appendingPathComponent(first.0.id.uuidString+".clip")
        let stored=try Data(contentsOf:file)
        XCTAssertNil(stored.range(of:Data(text.utf8)))
        let permissions=try FileManager.default.attributesOfItem(atPath:file.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue,384)
        let reopened=ClipboardVault(directory:root,key:nextKey)
        let opened=try await reopened.search(query)
        XCTAssertEqual(opened.first?.0.id,first.0.id)
        let clip=try await reopened.fetch(first.0.id)
        watcher.copy("test")
        XCTAssertTrue(watcher.restore(clip))
        XCTAssertEqual(board.string(forType:.string),text)
        let wrong=ClipboardVault(directory:root,key:SymmetricKey(size:.bits256))
        let inaccessible=try await wrong.search(query)
        XCTAssertTrue(inaccessible.isEmpty)
        watcher.paused = true
        board.clearContents();board.setString("will not be saved",forType:.string)
        watcher.tick(manual:true)
        watcher.paused = false
        board.clearContents();board.setString("temporarily hidden",forType:.string)
        board.setString("1",forType:.init("org.nspasteboard.TransientType"))
        watcher.tick(manual:true)
        try await Task.sleep(nanoseconds:85_000_000)
        let after=try await vault.search(localSearch("clipboard"))
        XCTAssertEqual(after.count,1)
        try await vault.insert(clip)
        let insertedTwice=try await vault.fetch(clip.id)
        XCTAssertEqual(insertedTwice.text,text)
        for n in 0..<5 {try await vault.insert(Clip("example message \(n)",source:"Test"))}
        let recent=try await vault.search(localSearch("clipboard"))
        XCTAssertEqual(recent.count,3)
        XCTAssertEqual(recent.first?.0.title,"example message 4")
        try await vault.remove(recent[0].0.id)
        let updates=try await vault.search(localSearch("clipboard"))
        XCTAssertEqual(updates.count,2)
        try await vault.clear()
        let empty=try await vault.search(localSearch("clipboard"))
        XCTAssertTrue(empty.isEmpty)
    }

    @MainActor func testVision() async throws {
        let dir = try makeDirectory()
        defer {try? FileManager.default.removeItem(at:dir)}
        let image = NSImage(size:NSSize(width:860,height:300))
        image.lockFocus()
        NSColor.white.setFill();NSRect(x:0,y:0,width:860,height:300).fill()
        ("DEAL WITH IT" as NSString).draw(at:NSPoint(x:74,y:98),withAttributes:[.font:NSFont.boldSystemFont(ofSize:88),.foregroundColor:NSColor.black])
        image.unlockFocus()
        let png=try XCTUnwrap(NSBitmapImageRep(data:image.tiffRepresentation!)?.representation(using:.png,properties:[:]))
        let file=dir.appendingPathComponent("untitled.png")
        try png.write(to:file)
        for i in 1...6 {try png.write(to:dir.appendingPathComponent("extra-\(i).png"))}
        try png.write(to:dir.appendingPathComponent("my recovery codes.png"))
        try FileManager.default.createSymbolicLink(at:dir.appendingPathComponent("linked.png"),withDestinationURL:file)
        XCTAssertNotNil(ImageText.thumbnail(file,size:64))
        XCTAssertFalse(ImageText.caption(in:"unrelated text",query:"deal with it"))
        XCTAssertTrue(ImageText.caption(in:"HELLO – Deal with it!",query:"deal with it"))
        let query=localSearch("the meme from 10th grade of ari wearng sunglasses saying deal with it")
        let progress=ProgressRecorder()
        try await ContentScan(folder:dir,query:query).run { p in await progress.record(p) }
        let state = await progress.last
        let last=try XCTUnwrap(state)
        XCTAssertTrue(last.done)
        XCTAssertEqual(last.checked,7)
        XCTAssertEqual(last.matches.count,7)
        XCTAssertTrue(last.matches.contains(where:{$0.url.lastPathComponent == "untitled.png"}))
        XCTAssertNotNil(last.matches.first?.preview)
        let vault=ClipboardVault(directory:dir.appendingPathComponent("Saved"),key:SymmetricKey(size:.bits256))
        let copiedImage=Clip("",kind:.image,source:"Editor",payload:png,format:NSPasteboard.PasteboardType.png.rawValue)
        try await vault.insert(copiedImage)
        let results=try await vault.search(localSearch("image i copied saying deal with it"))
        XCTAssertEqual(results.first?.0.id,copiedImage.id)
        let preview=await vault.preview(copiedImage.id)
        XCTAssertNotNil(preview)
    }
}
