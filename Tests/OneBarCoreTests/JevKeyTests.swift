#if !ONEBAR_PORTABLE_TESTS
import XCTest
#endif
import Foundation
@testable import onebar

private final class RankingStub: URLProtocol {
    static let lock=NSLock()
    static var captured:[URLRequest]=[]
    static func take() -> [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        defer {captured=[]}
        return captured
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var sent=request
        if sent.httpBody == nil, let body=sent.httpBodyStream {
            body.open()
            defer { body.close() }
            var data=Data(), chunk=[UInt8](repeating:0,count:4096)
            while data.count < 128_000 {
                let n=body.read(&chunk,maxLength:chunk.count)
                guard n>0 else {break}
                data.append(contentsOf:chunk.prefix(n))
            }
            sent.httpBody=data
        }
        Self.lock.lock()
        Self.captured.append(sent)
        Self.lock.unlock()
        let json = #"{"answers":{"action":{"type":"choice","choice":"task","confidence":0.92,"probabilities":{"task":0.99}}}}"#
        let response=HTTPURLResponse(url:request.url!,statusCode:200,httpVersion:nil,headerFields:nil)!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class JevKeyTests: XCTestCase {
    func testOwnKey() async throws {
        let suite="local.onebar.fixture."+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        let file=FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let first=UUID().uuidString, second=UUID().uuidString, ext=UUID().uuidString
        let store=JevKeyStore(service:suite,defaults:prefs,environment:{nil},file:file)
        let session=URLSessionConfiguration.ephemeral
        session.protocolClasses=[RankingStub.self]
        let router=Jev(store:store,configuration:session)
        defer {
            _=try? store.apply(.disconnect)
            prefs.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:file)
            _=RankingStub.take()
        }
        let input="add a task to call Nocturnalis"
        func route(_ text:String,explicit:Bool=false) async throws -> Decision {
            try await router.decide(text:text,local:LocalQuery(text,catalog:sampleCatalog),proposals:[.task],exactHistory:false,explicit:explicit)
        }
        XCTAssertEqual(store.read().source,.none)
        let missing=try? await route(input)
        XCTAssertNil(missing)
        XCTAssertTrue(RankingStub.take().isEmpty)
        XCTAssertNil(JevKeyStore.validated("header\ninjection"))
        XCTAssertNil(JevKeyStore.validated("Bearer "+first))
        XCTAssertNil(JevKeyStore.validated("TYPESAFE_API_KEY="+first))
        XCTAssertNil(JevKeyStore.validated("       "))
        XCTAssertNil(JevKeyStore.validated(String(repeating:"s",count:2100)))
        try ("export TYPESAFE_API_KEY='"+ext+"'\n").write(to:file,atomically:true,encoding:.utf8)
        XCTAssertEqual(store.read().source,.configuration)
        XCTAssertTrue(store.read().key==ext)
        let custom=JevKeyStore(service:suite,defaults:prefs,environment:{second},file:file)
        XCTAssertEqual(custom.read().source,.environment)
        XCTAssertTrue(custom.read().key==second)
        let saved=try await router.configure(.save("  "+first+"  "))
        XCTAssertEqual(saved,.keychain)
        XCTAssertTrue(custom.read().key==first)
        XCTAssertFalse(prefs.persistentDomain(forName:suite)?.description.contains(first)==true)
        let result=try await route(input)
        XCTAssertEqual(result.route,.task)
        let automatic=try XCTUnwrap(RankingStub.take().first)
        XCTAssertTrue(automatic.value(forHTTPHeaderField:"Authorization")=="Bearer "+first)
        let plain=String(decoding:try XCTUnwrap(automatic.httpBody),as:UTF8.self)
        XCTAssertFalse(plain.contains(first))
        XCTAssertFalse(plain.lowercased().contains("nocturnalis"))
        XCTAssertTrue(plain.contains("commandPattern"))
        let changed=try await router.configure(.save(second))
        XCTAssertEqual(changed,.keychain)
        _=try await route(input,explicit:true)
        let manual=try XCTUnwrap(RankingStub.take().first)
        XCTAssertTrue(manual.value(forHTTPHeaderField:"Authorization")=="Bearer "+second)
        XCTAssertTrue(String(decoding:manual.httpBody ?? Data(),as:UTF8.self).contains("Nocturnalis"))
        XCTAssertFalse(prefs.persistentDomain(forName:suite)?.description.contains(second)==true)
        for phrase in [second, "draft a note "+second, "clipboard notes", "screenshot showing lavender cinema", "recovery codes for a browser"] {
            let blocked=try? await route(phrase,explicit:true)
            XCTAssertNil(blocked)
        }
        XCTAssertTrue(RankingStub.take().isEmpty)
        let removed=try await router.configure(.disconnect)
        XCTAssertEqual(removed,.disconnected)
        XCTAssertNil(custom.read().key)
        let disabled=try? await route(input,explicit:true)
        XCTAssertNil(disabled)
        XCTAssertTrue(RankingStub.take().isEmpty)
        XCTAssertTrue(try String(contentsOf:file,encoding:.utf8).contains(ext))
        let connected=try await router.configure(.reconnect)
        XCTAssertEqual(connected,.configuration)
        XCTAssertTrue(store.read().key==ext)
    }
}
