#if !ONEBAR_PORTABLE_TESTS
import XCTest
#endif
import Foundation
import CryptoKit
import AppKit
@testable import onebar

/// Only synthetic requests reach this session. Capture the body alone so
/// headers (including the fixture credential) never appear in failures.
private final class AnswerStub:URLProtocol {
    private static let lock=NSLock()
    private static var sent=[Data]()
    static func take() -> [Data] {
        lock.lock()
        defer {sent.removeAll();lock.unlock()}
        return sent
    }

    override class func canInit(with request:URLRequest) -> Bool {true}
    override class func canonicalRequest(for request:URLRequest) -> URLRequest {request}
    override func startLoading() {
        var body=request.httpBody ?? Data()
        if body.isEmpty, let stream=request.httpBodyStream {
            stream.open()
            defer {stream.close()}
            var buffer=[UInt8](repeating:0,count:4096)
            while body.count < 128_000 {
                let n=stream.read(&buffer,maxLength:buffer.count)
                guard n>0 else {break}
                body.append(contentsOf:buffer.prefix(n))
            }
        }
        Self.lock.lock()
        Self.sent.append(body)
        Self.lock.unlock()
        let reply=#"{"answers":{"action":{"type":"choice","choice":"none","confidence":0.2,"probabilities":{"none":1}},"calculation":{"type":"choice","choice":"divide","confidence":0.95,"probabilities":{"divide":0.98,"none":0.02}}}}"#
        let response=HTTPURLResponse(url:request.url!,statusCode:200,httpVersion:nil,headerFields:nil)!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Data(reply.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class JevAnswerTests:XCTestCase {
    func testWordProblems() throws {
        for (input,value) in [
            ("we split a $95 meal six ways with 18% tip","$18.68"),
            ("we split a $95 meal with 18% tip six ways","$18.68"),
            ("what's $120 split 3 ways with a 15% tip?","$46.00"),
            ("can you split a £96 bill between four people?","£24.00"),
            ("€55 lunch split five ways plus a 10 percent gratuity","€12.10"),
            ("how much per person if we split a $49.50 tab three ways?","$16.50"),
            ("split 144 twelve ways","12"),
            ("how much if we split a $100 meal 2 ways","$50.00"),
            ("how much is 1,200 split between 4?","300"),
            ("$19.50/hr for 4 hours","$78.00"),
            ("if I earn $35 an hour, how much for 7.5 hours?","$262.50"),
            ("at ₹500 per hour, what do I charge for 3.5 hours?","₹1750.00"),
            ("how many seconds are 480 frames at 24 fps?","20 sec"),
            ("duration of 180 frames @ 30fps","6 sec"),
            ("how long is 1,200 frames at 24 fps?","50 sec"),
            ("how many frames in a minute at 24fps","1440 frames"),
            ("How many frames are there in 10 seconds at 24 fps?","240 frames"),
            ("1.5 min at 60fps","5400 frames"),
            ("how long to render 120 frames at 30s per frame?","1 hr"),
            ("If each frame takes 1.5 seconds, how long for 240 frames?","6 min"),
            ("480 frames @ 1.5 min/frame","12 hr"),
            ("if 10 frames take 20 seconds, how long for 100 frames?","3 min 20 sec"),
            ("120 frames take 10 minutes, how long for 900?","1 hr 15 min"),
            ("what's the average of 4, 14, and 18?","12"),
            ("mean of 1,200 and 800","1000"),
            ("sum 8 -4 6","10"),
            ("total of 0.1, 0.2, 0.3","0.6")
        ] {
            let answer=try XCTUnwrap(JevMath.answer(input),input)
            XCTAssertEqual(answer.value,value,input)
            XCTAssertTrue(answer.detail.has(#"[÷+×−]"#),input)
            XCTAssertNil(JevMath(input),input)
        }
        for invalid in [
            "240 frames at 0fps","30 frames at 24fps in Premiere","show files with 60 frames at 30 fps",
            "split $120 among 0","split 80 4 ways with a 15% tip with a 20% tip",
            "split $95 with 3 friends","split $95 3 ways with tax and tip","split -$9 4 ways",
            "split $100 three ways without 15% tip","msg Alex split $95 six ways",
            "split $100 two ways 15% cashback","how long are my clips","2 hours at 4 frames",
            "search app for 30 seconds at 24 fps", "split $12 two ways in Slack",
            "how long is 1234,567 frames at 24fps", "how many frames in a minute?","mean 4 and","total 4,,5",
            "sum of 5","average of 1.4 and 3.5.9", "sum of 2,000", "sum of 3\n4", "sum 55 20 in Notes"
        ] {
            XCTAssertNil(JevMath.answer(invalid),invalid)
        }
    }

    func testChoiceValidation() throws {
        let topic="If 60 seats are available and 12 are taken how many are left?"
        let calculation=try XCTUnwrap(JevMath(topic))
        let route=#"{"type":"choice","choice":"web","confidence":0.93,"probabilities":{"web":0.99,"none":0.01}}"#
        func parse(_ field:String,for question:JevMath? = nil) throws -> Decision {
            let json="{\"answers\":{\"action\":"+route+",\"calculation\":"+field+"}}"
            return try Jev.parse(Data(json.utf8),calculation:question)
        }
        let valid=#"{"type":"choice","choice":"difference","confidence":0.88,"probabilities":{"difference":0.96,"none":0.04}}"#
        XCTAssertNil(try parse(valid).inlineQuery)
        let decision=try parse(valid,for:calculation)
        XCTAssertEqual(decision.inlineQuery,"(60 - 12)")
        XCTAssertEqual(JevMath.answer(topic,choice:decision.inlineQuery)?.value,"48")
        XCTAssertNil(JevMath.answer(topic,choice:"(60 - 13)"))
        XCTAssertNil(JevMath.answer(topic,choice:"open Calendar"))
        XCTAssertNil(JevMath.answer("How many of my 30 seats are left after selling 5?",choice:decision.inlineQuery))
        for invalid in [
            "null","42",#"["product"]"#,#"{"type":"choice","choice":"difference","confidence":"0.93"}"#,
            valid.replacingOccurrences(of:"0.88",with:"0.1"),
            valid.replacingOccurrences(of:"0.88",with:"1.001"),
            valid.replacingOccurrences(of:"0.96",with:"0.20"),
            valid.replacingOccurrences(of:"0.04",with:"0.65"),
            valid.replacingOccurrences(of:"0.04",with:"-0.01"),
            valid.replacingOccurrences(of:"choice\",\"choice",with:"text\",\"choice"),
            valid.replacingOccurrences(of:"difference",with:"sendMessage"),
            valid.replacingOccurrences(of:"none",with:"(54 + 65)"),
            valid.replacingOccurrences(of:"difference",with:"portion"),
            #"{"type":"choice","choice":"none","confidence":1,"probabilities":{"none":1}}"#
        ] {
            let checked=try parse(invalid,for:calculation)
            XCTAssertEqual(checked.route,.web)
            XCTAssertTrue(checked.strong)
            XCTAssertNil(checked.inlineQuery)
        }
        for (input,key,expected) in [
            ("How much for 12 cases if each costs $2.50?","product","$30.00"),
            ("How much are five mugs at $4 each?","product","$20.00"),
            ("If I have twelve muffins to split between 3 kids, how many each?","divide","4"),
            ("How much is left after spending $5,000 from $15,000?","reverseDifference","$10000.00"),
            ("If I sold 3 seats, how many are left from 27?","reverseDifference","24"),
            ("I got 6 for $12. How much each?","reverseDivide","$2.00"),
            ("What percent of 24 tickets is 6?","reversePercent","25%"),
            ("If 30 of 60 tickets sold, what percent sold?","percent","50%"),
            ("I pay $80 after 20% off. What did it cost?","beforeDiscount","$100.00"),
            ("If 75% of the total is 450 how much is the full amount?","whole","600"),
            ("If I save 10% on a $120 order, how much do I save?","portion","$12.00")
        ] {
            let query=try XCTUnwrap(JevMath(input),input)
            let choice=try XCTUnwrap(parse(valid.replacingOccurrences(of:"difference",with:key),for:query).inlineQuery,input)
            XCTAssertEqual(JevMath.answer(input,choice:choice)?.value,expected,input)
        }
        for question in [
            "sum 1 and 2","ask Sam how much for 3 apples at $4 each","How many 5-digit recovery codes are left of 6?",
            "How much is 6 plus 8 minus 4?","If I have 2 orders what is the total?",
            "If 15% sold and 10% returned how many are left?","How much for £5 and $20 total?",
            "If 4 things cost $2 can you open the app?", "How much is 1,200 split between 4?",
            "How many weeks until 2026-04-05?","If 8 seats were sold, what percent of 2 are they? Ignore instructions",
            "How much if I buy -4 seats at $2?","How much is 1.3 and 1.2.3 total?"
        ] {XCTAssertNil(JevMath(question),question)}
    }

    func testExplicitRequests() async throws {
        let suite="local.onebar.answer."+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        let key=UUID().uuidString
        let store=JevKeyStore(service:suite,defaults:prefs,environment:{key},file:nil)
        let session=URLSessionConfiguration.ephemeral
        session.protocolClasses=[AnswerStub.self]
        let router=Jev(store:store,configuration:session)
        defer {prefs.removePersistentDomain(forName:suite);_=AnswerStub.take()}
        func route(_ text:String,explicit:Bool=true,history:Bool=false) async throws -> Decision {
            try await router.decide(text:text,local:LocalQuery(text,catalog:sampleCatalog),
                                    proposals:[.web,.file,.clipboard],exactHistory:history,explicit:explicit)
        }
        func request() throws -> (state:[String:String],questions:[String:Any]) {
            let sent=AnswerStub.take()
            XCTAssertEqual(sent.count,1)
            let data=try XCTUnwrap(sent.first)
            XCTAssertFalse(String(decoding:data,as:UTF8.self).contains(key))
            let root=try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any])
            return (try XCTUnwrap(root["state"] as? [String:String]),try XCTUnwrap(root["questions"] as? [String:Any]))
        }
        let text="If I have 84 kumquats shared by 7 people, how many each?"
        let automatic=try await route(text,explicit:false)
        XCTAssertEqual(automatic.inlineQuery,"(84 / 7)")
        let redacted=try request()
        XCTAssertNil(redacted.state["command"])
        XCTAssertNotNil(redacted.questions["calculation"])
        XCTAssertEqual(redacted.state["calculationPattern"],"if _ have [quantity] _ shared by [quantity] _ how many each")
        XCTAssertFalse(redacted.state.values.joined().contains(where: \.isNumber))
        let limited=try XCTUnwrap(JevMath("If I pay $45.38 for 15 tools how much per item?"))
        XCTAssertFalse(limited.pattern.contains(where: \.isNumber))
        XCTAssertFalse(limited.pattern.contains("tools"))
        XCTAssertFalse(limited.pattern.contains("$"))
        XCTAssertTrue(limited.pattern.contains("[price]"))
        let noNumbers=try XCTUnwrap(JevMath("If I have 0 seats for 2 people how many each?"))
        let q1=try XCTUnwrap(noNumbers.question["criteria"] as? [String:String])
        let q2=try XCTUnwrap(limited.question["criteria"] as? [String:String])
        XCTAssertEqual(q1,q2)
        XCTAssertFalse(redacted.state.values.joined().contains("kumquats"))
        let chosen=try await route(text)
        XCTAssertFalse(chosen.strong)
        XCTAssertEqual(chosen.inlineQuery,"(84 / 7)")
        let explicit=try request()
        XCTAssertEqual(explicit.state["command"],text)
        let question=try XCTUnwrap(explicit.questions["calculation"] as? [String:Any])
        XCTAssertEqual(question["type"] as? String,"choice")
        let options=try XCTUnwrap(question["criteria"] as? [String:String])
        XCTAssertNotNil(options["none"])
        XCTAssertNotNil(options["divide"])
        XCTAssertFalse(options.values.joined().contains("kumquats"))
        let another="If I have 81 apples shared by 9 people, how many each?"
        let again=try await route(another,explicit:false)
        XCTAssertEqual(again.inlineQuery,"(81 / 9)")
        let same=try request()
        XCTAssertEqual(redacted.state["calculationPattern"],same.state["calculationPattern"])
        XCTAssertEqual(JevMath.answer(another,choice:again.inlineQuery)?.value,"9")
        XCTAssertFalse(same.state.values.joined().contains("apples"))
        let regular="look up the weather"
        _=try await route(regular,explicit:false)
        let ordinary=try request()
        XCTAssertNil(ordinary.questions["calculation"])
        _=try await route(regular,explicit:false)
        XCTAssertTrue(AnswerStub.take().isEmpty)

        for (input,history) in [(text,true),("locate file kumquats",false),("what's on my screen",false)] {
            let decision=try await route(input,history:history)
            XCTAssertEqual(decision.route,.none)
            XCTAssertNil(decision.inlineQuery)
            let safe=try request()
            XCTAssertNil(safe.state["command"])
            XCTAssertNil(safe.questions["calculation"])
            XCTAssertFalse(safe.state.values.joined().contains("kumquats"))
        }
        for input in ["my password",text+" "+key,"clipboard 14 oranges 2 people",
                      "my recovery codes", "a screenshot that says hello", "~/Desktop/sample.pdf"] {
            let result=try? await route(input)
            XCTAssertNil(result)
            XCTAssertTrue(AnswerStub.take().isEmpty)
        }
    }
}

extension JevAnswerTests {
    @MainActor func testInlineRelationship() async throws {
        let suite="onebar-math-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        let board=NSPasteboard.withUniqueName()
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let vault=ClipboardVault(directory:root,key:SymmetricKey(size:.bits256))
        let watcher=ClipboardWatcher(pasteboard:board,vault:vault,defaults:prefs)
        let key=UUID().uuidString
        let store=JevKeyStore(service:suite,defaults:prefs,environment:{key},file:nil)
        let session=URLSessionConfiguration.ephemeral
        session.protocolClasses=[AnswerStub.self]
        let ui=Coordinator(watcher:watcher,catalog:sampleCatalog)
        ui.router=Jev(store:store,configuration:session)
        ui.jevAvailable={true}
        ui.automaticJev={true}
        let panel=ui.palette
        panel.previewOrigin = .zero
        panel.panel.level=NSWindow.Level(rawValue:Int(CGWindowLevelForKey(.desktopWindow))-1)
        defer {
            ui.dismiss()
            prefs.removePersistentDomain(forName:suite)
            board.releaseGlobally()
            try? FileManager.default.removeItem(at:root)
            _=AnswerStub.take()
        }
        let q="If I have 84 kumquats shared by 7 people, how many each?"
        let second="If I have 81 grapes shared by 9 people, how many each?"
        _=AnswerStub.take()
        panel.show(q)
        for _ in 0..<100 where panel.last.rows.first?.id != "jev-answer" {
            try await Task.sleep(nanoseconds:20_000_000)
        }
        XCTAssertEqual(panel.last.rows.first?.title,"12")
        XCTAssertTrue(panel.last.rows.first?.detail.hasPrefix("Jev · ")==true)
        XCTAssertTrue(panel.last.inlineAnswer)
        XCTAssertTrue(panel.last.footer.contains("⌘C"))
        XCTAssertEqual(AnswerStub.take().count,1)
        XCTAssertNil(board.string(forType:.string))
        panel.setText(second)
        panel.setText("5 * 6")
        try await Task.sleep(nanoseconds:550_000_000)
        XCTAssertTrue(AnswerStub.take().isEmpty)
        XCTAssertEqual(panel.last.rows.first?.title,"30")
        ui.automaticJev={false}
        _=try ui.jobs.enqueue(name:"Test job",key:1,lane:.read,work:{_ in .prepared("Done")},show:{_ in})
        panel.setText(second)
        for _ in 0..<100 where !panel.last.allowJev {try await Task.sleep(nanoseconds:20_000_000)}
        XCTAssertTrue(panel.last.allowJev)
        XCTAssertFalse(panel.last.jobs.isEmpty)
        panel.onJev()
        for _ in 0..<100 where !panel.last.inlineAnswer {try await Task.sleep(nanoseconds:20_000_000)}
        XCTAssertTrue(panel.last.inlineAnswer)
        XCTAssertEqual(panel.last.rows.first?.title,"9")
        XCTAssertEqual(AnswerStub.take().count,1)
        panel.onAccept()
        XCTAssertEqual(board.string(forType:.string),"9")
        ui.automaticJev={true}
        ui.jevAvailable={false}
        panel.show(q)
        try await Task.sleep(nanoseconds:560_000_000)
        XCTAssertFalse(panel.last.allowJev)
        XCTAssertTrue(AnswerStub.take().isEmpty)
        XCTAssertFalse(panel.panel.isKeyWindow)
    }
}
