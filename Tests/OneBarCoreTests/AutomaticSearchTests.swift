#if !ONEBAR_PORTABLE_TESTS
import XCTest
#endif
import AppKit
import Foundation
import CryptoKit
@testable import onebar

final class AutomaticSearchTests:XCTestCase {
    private let fm=FileManager.default
    private func folder() throws -> URL {
        // A UUID ending in 15 consecutive digits across two groups can
        // trigger the payment-card detector on a legitimate test folder.
        let suffix=UUID().uuidString.map { c in
            c.wholeNumberValue.map { Character(UnicodeScalar(103+$0)!) } ?? c
        }
        let root=fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("onebar test "+String(suffix),isDirectory:true)
        try fm.createDirectory(at:root,withIntermediateDirectories:false)
        return root
    }
    private func q(_ input:String) -> LocalQuery {LocalQuery(input,catalog:sampleCatalog)}
    @MainActor private func idle(_ index:ContentIndex) async throws {
        for _ in 0..<800 {
            if !index.working {return}
            try await Task.sleep(nanoseconds:20_000_000)
        }
        XCTAssertFalse(index.working,"index did not finish")
    }

    func testScope() throws {
        let home=try folder()
        defer {try? fm.removeItem(at:home)}
        var scope=SearchLocations(home:home)
        func path(_ p:String) -> URL {home.appendingPathComponent(p,isDirectory:false)}
        for pathName in ["Pictures/ad.png","a.pdf","Movies/archive/a.mov","Movies/short.srt","Books/cover.HEIC"] {
            XCTAssertNotNil(scope.root(for:path(pathName)),pathName)
        }
        for pathName in ["Desktop/a.png","Documents/scan.pdf","downloads/v.mp4","Library/CloudStorage/x.jpeg",
                         "Pictures/Passwords/scans/r.png","Videos/recovery codes/B.mp4",".ssh/x.png","Pictures/.private.jpg",
                         "Videos/Cut.fcpbundle/a.mov","Pictures/Vault.photoslibrary/L.jpg","Photos/cache.app/a.png",
                         "web/node_modules/demo/foo.jpg","App/DerivedData/x.jpg","notes.txt","../escaped.png"] {
            XCTAssertNil(scope.root(for:path(pathName)),pathName)
        }
        XCTAssertNil(scope.root(for:home.deletingLastPathComponent().appendingPathComponent("outside.png")))
        let desktop=home.appendingPathComponent("Desktop",isDirectory:true)
        try fm.createDirectory(at:desktop,withIntermediateDirectories:false)
        XCTAssertTrue(scope.include(desktop))
        XCTAssertTrue(scope.include(desktop))
        XCTAssertEqual(scope.included.count,1)
        XCTAssertEqual(scope.root(for:path("Desktop/a.md")),desktop)
        XCTAssertFalse(scope.include(home))
        XCTAssertTrue(scope.exclude(desktop))
        XCTAssertNil(scope.root(for:path("Desktop/a.png")))
        XCTAssertTrue(scope.isExcluded(path("DESKTOP/inner/thing.md")))
        XCTAssertFalse(scope.isExcluded(path("Desktop Archive/thing.md")))
        XCTAssertFalse(scope.include(desktop))
        scope.unexclude(desktop)
        XCTAssertNotNil(scope.root(for:path("Desktop/a.png")))
        scope.forget(desktop)
        XCTAssertNil(scope.root(for:path("Desktop/a.png")))
        scope.enabled=false
        XCTAssertNil(scope.root(for:path("Pictures/ad.png")))
    }

    @MainActor func testLargeLibrary() async throws {
        let root=try folder(),suite="onebar.scope."+UUID().uuidString
        let defaults=UserDefaults(suiteName:suite)!
        var scope=SearchLocations()
        let index=ContentIndex(live:false,locations:scope)
        defer {index.stop();try? fm.removeItem(at:root);defaults.removePersistentDomain(forName:suite)}
        for n in 1...9 {
            let dir=root.appendingPathComponent("Album \(n)",isDirectory:true)
            try fm.createDirectory(at:dir,withIntermediateDirectories:false)
            XCTAssertTrue(scope.include(dir))
        }
        let deep=scope.included[8].appendingPathComponent("A/B/C/D/E/F/G/H",isDirectory:true)
        try fm.createDirectory(at:deep,withIntermediateDirectories:true)
        let excluded=scope.included[8].appendingPathComponent("Skip",isDirectory:true)
        try fm.createDirectory(at:excluded,withIntermediateDirectories:false)
        XCTAssertTrue(scope.exclude(excluded))
        let sentinel=deep.appendingPathComponent("052.md")
        let query=q("file containing midnight magnolia")
        try "A midnight magnolia on the horizon".write(to:sentinel,atomically:true,encoding:.utf8)
        try "A midnight magnolia on the horizon".write(to:excluded.appendingPathComponent("midnight magnolia.md"),atomically:true,encoding:.utf8)
        let symlink=deep.appendingPathComponent("alias.md")
        try fm.createSymbolicLink(at:symlink,withDestinationURL:sentinel)
        for n in 1...180 {
            let note=scope.included[8].appendingPathComponent("item \(n).txt")
            try "An ordinary garden with flowers.".write(to:note,atomically:false,encoding:.utf8)
        }
        scope.save(defaults)
        let saved=SearchLocations(defaults:defaults)
        XCTAssertEqual(saved,scope)
        XCTAssertEqual(saved.included.count,9)
        index.start(saved)
        try await idle(index)
        let size=await index.cache.count
        XCTAssertEqual(size,181,"all eligible files, regardless of order")
        let initial=await index.cache.hits(query,locations:saved)
        XCTAssertEqual(initial.map(\.url),[sentinel])
        let byName=Spotlight.names(q("find file midnight magnolia"),in:[scope.included[8]],
                                   terms:["midnight","magnolia"],locations:scope)
        XCTAssertFalse(byName.contains{scope.isExcluded($0.url)})
        let manual=try await ContentScan(folder:scope.included[8],query:query,locations:scope).run{_ in}
        XCTAssertEqual(manual.matches.map(\.url),[sentinel])
        let version=index.revision
        for _ in 0..<3 {
            let hits=await index.cache.hits(query,locations:saved)
            XCTAssertEqual(hits.map(\.url),[sentinel])
        }
        XCTAssertEqual(index.revision,version,"typing must not enqueue directory walks")

        try "Wine glass by a tranquil waterfall.".write(to:sentinel,atomically:true,encoding:.utf8)
        let stale=await index.cache.hits(query,locations:saved)
        XCTAssertTrue(stale.isEmpty)
        index.offer([sentinel,sentinel],priority:true)
        try await idle(index)
        let different=q("file containing tranquil waterfall")
        let changed=await index.cache.hits(different,locations:scope)
        XCTAssertEqual(changed.first?.url,sentinel)
        XCTAssertTrue(scope.exclude(deep))
        let withheld=await index.cache.hits(different,locations:scope)
        XCTAssertTrue(withheld.isEmpty)
        scope.unexclude(deep)
        try fm.removeItem(at:sentinel)
        let gone=await index.cache.hits(different,locations:scope)
        XCTAssertTrue(gone.isEmpty)

        index.start(saved)
        scope.enabled=false
        index.start(scope)
        index.offer([sentinel],priority:true)
        try await Task.sleep(nanoseconds:250_000_000)
        let afterCancel=await index.cache.count
        XCTAssertEqual(afterCancel,0)
        XCTAssertFalse(index.working)
    }

    func testEncryptedMediaMemo() async throws {
        let root=try folder(),key=SymmetricKey(size:.bits256)
        defer {try? fm.removeItem(at:root)}
        let image=root.appendingPathComponent("diagram.png")
        let note=root.appendingPathComponent("notes.txt")
        let pdf=root.appendingPathComponent("draft.pdf")
        for url in [image,note,pdf] {try Data([11,23,47]).write(to:url)}
        let directory=root.appendingPathComponent("cache",isDirectory:true)
        let memo=MediaMemo(directory:directory,key:key)
        let source=try XCTUnwrap(ContentReader.Source(image,under:root))
        var result=ContentReader.Result()
        result.append("Wisteria meadow after rain","Image")
        func records() -> [URL] {
            ((try? fm.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil)) ?? []).filter{$0.pathExtension=="vision"}
        }
        await memo.store(result,for:try XCTUnwrap(ContentReader.Source(note,under:root)))
        await memo.store(result,for:try XCTUnwrap(ContentReader.Source(pdf,under:root)))
        XCTAssertEqual(records().count,0,"ordinary document text must stay out of the memo")
        await memo.store(result,for:source)
        let path=try XCTUnwrap(records().first)
        XCTAssertFalse(path.lastPathComponent.contains("diagram"))
        let data=try Data(contentsOf:path)
        XCTAssertNil(data.range(of:Data("Wisteria".utf8)))
        let restart=MediaMemo(directory:directory,key:key)
        let loaded=await restart.load(source)
        XCTAssertEqual(loaded?.passages.first?.text,result.passages.first?.text)
        let differentKey=MediaMemo(directory:directory,key:SymmetricKey(size:.bits256))
        let wrong=await differentKey.load(source)
        XCTAssertNil(wrong)
        var corrupt=data
        corrupt[corrupt.startIndex] ^= 7
        try corrupt.write(to:path,options:.atomic)
        let damaged=await restart.load(source)
        XCTAssertNil(damaged)
        try data.write(to:path,options:.atomic)
        try fm.setAttributes([.modificationDate:Date().addingTimeInterval(-31*86400)],ofItemAtPath:path.path)
        let expired=await restart.load(source)
        XCTAssertNil(expired)
        await restart.reset(clear:false)
        XCTAssertTrue(records().isEmpty)
        await memo.store(result,for:source)
        try Data([11,23,48]).write(to:image,options:.atomic)
        let stale=await restart.load(source)
        XCTAssertNil(stale)
        let next=try XCTUnwrap(ContentReader.Source(image,under:root))
        let changed=await restart.load(next)
        XCTAssertNil(changed)
        let unrelated=directory.appendingPathComponent("other.txt")
        try Data([1,2,3]).write(to:unrelated)
        await memo.reset(clear:true)
        XCTAssertTrue(records().isEmpty)
        XCTAssertTrue(fm.fileExists(atPath:unrelated.path))
        let small=MediaMemo(directory:directory,key:key,targetBytes:1024)
        await small.store(result,for:next)
        XCTAssertTrue(records().isEmpty)
    }

    @MainActor func testLiveFolderEvents() async throws {
        let root=try folder()
        let extra=root.appendingPathComponent("Manual",isDirectory:true)
        let skip=extra.appendingPathComponent("Excluded",isDirectory:true)
        try fm.createDirectory(at:skip,withIntermediateDirectories:true)
        let scope=SearchLocations(home:root,included:[extra],excluded:[skip])
        let index=ContentIndex(live:true,locations:scope)
        defer {index.stop();try? fm.removeItem(at:root)}
        index.start(scope)
        try await idle(index)
        let file=extra.appendingPathComponent("006.md")
        let query=q("file containing coral lighthouse")
        let second=q("file containing marble plaza")
        func waitFor(_ query:LocalQuery) async throws -> [URL] {
            for _ in 0..<180 {
                let hits=await index.cache.hits(query,locations:scope)
                if !hits.isEmpty {return hits.map(\.url)}
                try await Task.sleep(nanoseconds:40_000_000)
            }
            return []
        }
        try "The marble plaza".write(to:skip.appendingPathComponent("Secret Place.txt"),atomically:true,encoding:.utf8)
        try "The coral lighthouse".write(to:file,atomically:true,encoding:.utf8)
        let first=try await waitFor(query)
        XCTAssertEqual(first,[file])
        try "The marble plaza".write(to:file,atomically:true,encoding:.utf8)
        let edited=try await waitFor(second)
        XCTAssertEqual(edited,[file])
        let missing=await index.cache.hits(query,locations:scope)
        XCTAssertTrue(missing.isEmpty)
        try fm.removeItem(at:file)
        let deleted=await index.cache.hits(second,locations:scope)
        XCTAssertTrue(deleted.isEmpty)
        index.stop()
        let rev=index.revision
        try "Another coral lighthouse".write(to:file,atomically:true,encoding:.utf8)
        try await Task.sleep(nanoseconds:700_000_000)
        XCTAssertEqual(index.revision,rev)
    }
}
