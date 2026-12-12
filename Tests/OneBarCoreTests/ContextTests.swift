#if !ONEBAR_PORTABLE_TESTS
import XCTest
#endif
import Foundation
import AppKit
import CryptoKit
@testable import onebar

/// Simulated picker that records every requested interaction, including any
/// attempted submission. No keyboard events, account, or app access is used.
private final class DirectoryFixture: UITransport {
    var states: [UISnapshot]
    var operations = [String]()
    var step = 0
    var active:UISnapshot {states[step]}
    init(_ snapshots:[UISnapshot]) {states = snapshots}
    func read(menu:[String]) async throws -> UISnapshot {active}
    func perform(_ op:DesktopOperation,on state:UISnapshot) async throws {
        guard state.token == active.token else {throw DesktopProblem.stale}
        switch op {
        case .click(let item): operations.append("click "+item.label)
        case .type(let item,let text): operations.append("fill "+item.label+" "+text)
        case .completionLetter(_,let letter):operations.append("prefix "+letter)
        case .key(let key):operations.append("key "+key)
        }
        guard step + 1 < states.count else {throw OnebarError("Unexpected action")}
        step += 1
    }
    func executor(app:DesktopApp = sampleCatalog.exact("Messenger")!) -> Executor {
        let exec = Executor(app:app,driver:self,pid:591)
        exec.requireForeground = false
        return exec
    }
}

private func view(_ controls:[UIControl],title:String="Studio",window:String="one") -> UISnapshot {
    UISnapshot(window:window,pid:591,token:UUID().uuidString,frame:CGRect(x:0,y:0,width:760,height:800),controls:controls,label:title)
}
private func box(_ value:String = "", label:String = "To",role:String = "AXTextField") -> UIControl {
    UIControl(id:"field",role:role,label:label,value:value,rect:CGRect(x:180,y:430,width:400,height:32),
              focused:true,editable:true,expanded:!value.isEmpty && label=="To")
}
private func contact(_ title:String,_ y:Int = 380,_ role:String="AXOption") -> UIControl {
    UIControl(id:"\(title).\(y)",role:role,label:title,rect:CGRect(x:195,y:y,width:230,height:32),pressed:role=="AXOption")
}
private let newMessage = UIControl(id:"new",role:"AXButton",label:"New message")
private let tanOptions = [contact("Tansy Reed"),contact("Tanya Chen",330),contact("Tanner (away)",491)]
private func verifyNoAction(_ action:() async throws -> Execution,line:UInt = #line) async {
    do {_ = try await action();XCTAssertTrue(false,"Expected refusal",line:line)}
    catch {XCTAssertTrue(error is OnebarError || error is CancellationError,"Unexpected error",line:line)}
}

final class ContextTests:XCTestCase {
    func testReferenceOrder() throws {
        for text in ["Slack @Sam","Slack #test-team","Messenger @tay","Messenger #art"] {
            let row = try XCTUnwrap(planned(text).first)
            XCTAssertTrue(row.isLookup,text)
            XCTAssertEqual(row.row.verb,"Find",text)
            XCTAssertTrue(row.row.title.hasPrefix("Find "),text)
        }
        let requests:[(String,String,UIRequest)] = [
            ("send this to Morgan on Slack","Slack",.message(person:"Morgan",body:"this")),
            ("send this page to Morgan on Slack","Slack",.message(person:"Morgan",body:"this page")),
            ("Slack send this to #film","Slack",.message(person:"#film",body:"this")),
            ("Slack #film this","Slack",.message(person:"#film",body:"this")),
            ("share this file with @morgan on Slack","Slack",.message(person:"@morgan",body:"this file")),
            ("ask Celine Durand on Slack if she can review this","Slack",.message(person:"Celine Durand",body:"can you review this?")),
            ("ask Morgan to review this on Slack","Slack",.message(person:"Morgan",body:"can you review this?")),
            ("message this to Tansy on Slack","Slack",.message(person:"Tansy",body:"this")),
            ("msg Morgan this file on Slack","Slack",.message(person:"Morgan",body:"this file")),
            ("send this to Tansy Reed via Messenger","Messenger",.message(person:"Tansy Reed",body:"this")),
            ("Messenger send this to @tan","Messenger",.message(person:"@tan",body:"this")),
            ("ask ChatGPT Dot to summarize this","ChatGPT",.ask(feature:"Dot",prompt:"summarize this")),
            ("ChatGPT explain this","ChatGPT",.ask(feature:"",prompt:"explain this")),
            ("ask what this means in ChatGPT","ChatGPT",.ask(feature:"",prompt:"what this means")),
            ("ask Writer to summarize the selected text","Writer",.ask(feature:"",prompt:"summarize the selected text")),
            ("add this as a task in Todoist","Todoist",.add(kind:"task",text:"this")),
            ("add this link to Todoist","Todoist",.add(kind:"task",text:"this link"))
        ]
        for (q,app,action) in requests {
            let row = planned(q).first
            guard case .ui(let dest,let request) = row?.action else {XCTAssertTrue(false,q);continue}
            XCTAssertEqual(dest.name,app,q)
            XCTAssertEqual(request,action,q)
            XCTAssertTrue(row?.needsReference == true,q)
            XCTAssertFalse(LocalQuery(q,catalog:sampleCatalog).canAskJev,q)
        }
        for q in ["ask Sam to review the selected paragraph","send this page to Sam","share this with Sam"] {
            XCTAssertEqual(Grammar.unscopedReference(q)?.message?.recipient,"Sam",q)
        }
        for q in ["send this to @everyone on Slack","send this to on Slack","send this to in Messenger",
                  "send this to Jo & Morgan on Slack","send this to Jo or Morgan on Slack","send this on Slack",
                  "send this to Jo and Morgan on Slack","Messenger send this to @everyone"] {
            XCTAssertNil(planned(q).first?.message,q)
            XCTAssertEqual(planned(q).first?.row.id,"missing-recipient",q)
        }
    }

    func testDirectory() async throws {
        let page = view([box("tan")] + tanOptions)
        let picker = DirectoryFixture([view([newMessage]),view([box()]),page,view([box(label:"Message to Tansy Reed")]),
                                       view([box("sample",label:"Message to Tansy Reed")])])
        let exec = picker.executor()
        guard case .directory(let choices) = try await exec.lookup("@tan") else {XCTAssertTrue(false);return}
        XCTAssertEqual(choices.map(\.target),["Tanner","Tansy Reed","Tanya Chen"])
        XCTAssertEqual(picker.operations,["click New message","fill To tan"])
        let selected = choices[1]
        if case .prepared = try await exec.choose(selected,body:"sample") {} else {XCTAssertTrue(false)}
        XCTAssertEqual(picker.operations,["click New message","fill To tan","click Tansy Reed","fill Message to Tansy Reed sample"])
        var shifted = box("tan")
        shifted.rect.origin.x += 20
        let changed = [
            view([shifted]+tanOptions),
            view(page.controls,title:"Another workspace"),view(page.controls,window:"replacement"),
            view([box("sara")]+tanOptions),view([box("tan"),contact("Tansy Roy")]),
            view([box("tan"),contact("Tansy Reed",360)]),
            view([box("tan"),contact("Tansy Reed"),contact("Tan")]),
            view([box("tan"),contact("Tansy Reed"),contact("Tansy Reed",330)]),
            view([box("tan"),contact("Tansy Reed"),contact("Tansy Reed, Sam",380,"AXRow")]),
            view([box("tan",label:"Search"),contact("Tansy Reed")]),
            view([box("tan"),contact("Tansy Reed (external)")])
        ]
        for state in changed {
            let stale = DirectoryFixture([state])
            await verifyNoAction {try await stale.executor().choose(selected,body:"sample")}
            XCTAssertTrue(stale.operations.isEmpty)
        }
        for state in [view([box("edit in progress",label:"Message to Tansy Reed")]),view([box(label:"Message to Tanner")])] {
            let wrong = DirectoryFixture([page,state])
            if case .handoff = try await wrong.executor().choose(selected,body:"sample") {} else {XCTAssertTrue(false)}
            XCTAssertEqual(wrong.operations,["click Tansy Reed"])
        }
        let invalid = ["","@","#","@a","@everyone","#here","Sam, Pat","Jo & Alex","my recovery codes"]
        for target in invalid {
            let refused = DirectoryFixture([view([newMessage])])
            await verifyNoAction {try await refused.executor().lookup(target)}
            XCTAssertTrue(refused.operations.isEmpty)
        }
        let occupied = DirectoryFixture([view([box("Existing person"),newMessage])])
        await verifyNoAction {try await occupied.executor().lookup("tan")}
        XCTAssertTrue(occupied.operations.isEmpty)
        let ambiguous = DirectoryFixture([view([box("tan"),contact("Tan"),contact("Tan",340),contact("Tanner (external)",290),
                                                  contact("Tan, Alex",250),contact("Tanya (group)",210),contact("#tan",160)])])
        await verifyNoAction {try await ambiguous.executor().lookup("tan")}
        XCTAssertTrue(ambiguous.operations.isEmpty)
        let room = DirectoryFixture([view([box(label:"Search")]),
                                     view([box("#vi",label:"Search"),contact("#video-edit"),contact("Violet",330),contact("#vintage",300)]),
                                     view([box(label:"Message to #video-edit")])])
        guard case .directory(let rooms) = try await room.executor().lookup("#vi") else {XCTAssertTrue(false);return}
        XCTAssertEqual(rooms.map(\.target),["#video-edit","#vintage"])
        if case .opened = try await room.executor().choose(rooms[0],body:"") {} else {XCTAssertTrue(false)}
        XCTAssertEqual(room.operations,["fill Search #vi","click #video-edit"])
        let existing = DirectoryFixture([page])
        guard case .directory(let cached) = try await existing.executor().lookup("tan") else {XCTAssertTrue(false);return}
        XCTAssertTrue(existing.operations.isEmpty)
        let direct = DirectoryFixture([view([newMessage]),view([box()]),page])
        guard case .directory(let partial) = try await direct.executor().run(.message(person:"Tan",body:"sample")) else {
            XCTAssertTrue(false,"A partial first name should bring matches back to onebar");return
        }
        XCTAssertEqual(partial.map(\.target),choices.map(\.target))
        XCTAssertEqual(direct.operations,["click New message","fill To Tan"])
        let prefilled = DirectoryFixture([view([newMessage,box("someone")])])
        if case .handoff = try await prefilled.executor().run(.message(person:"Tan",body:"sample")) {} else {XCTAssertTrue(false)}
        XCTAssertTrue(prefilled.operations.isEmpty)
        let channels = DirectoryFixture([view([box(label:"Search")]),view([box("#vi",label:"Search"),contact("#video-edit")])])
        guard case .directory(let found) = try await channels.executor().run(.message(person:"#vi",body:"sample")) else {
            XCTAssertTrue(false,"A missing channel should also offer its matches");return
        }
        XCTAssertEqual(found.map(\.target),["#video-edit"])
        XCTAssertEqual(channels.operations,["fill Search #vi"])
        XCTAssertEqual(cached.map(\.target),choices.map(\.target))

        // A partial result during incremental completion must not interrupt
        // the explicit search, even if one row already looks exact.
        let combo = DirectoryFixture(["","t","ta","tan"].map { prefix in
            view([box(prefix,role:"AXComboBox")] + (prefix.isEmpty ? [] : [contact("Tan",270)] + tanOptions))
        })
        guard case .directory(let completed) = try await combo.executor().lookup("@tan") else {XCTAssertTrue(false);return}
        XCTAssertEqual(completed.first?.target,"Tan")
        XCTAssertEqual(completed.count,4)
        XCTAssertEqual(combo.operations,["prefix t","prefix a","prefix n"])
        let truncated = DirectoryFixture([view([box()]),view([box("ta")]+tanOptions)])
        await verifyNoAction {try await truncated.executor().lookup("tan")}
        XCTAssertEqual(truncated.operations,["fill To tan"])
        let duplicate = DirectoryFixture([view([newMessage,UIControl(id:"also",role:"AXButton",label:"New chat")])])
        XCTAssertFalse(Executor.canLookUp("tan",in:duplicate.active))
        await verifyNoAction {try await duplicate.executor().lookup("tan")}
        XCTAssertTrue(duplicate.operations.isEmpty)
        let unsafe = DirectoryFixture([view([box("se"),contact("Send",380,"AXButton"),contact("Send",340,"AXStaticText"),
                                             contact("Send",319),contact("Settings",280),contact("Serena",220)])])
        guard case .directory(let guarded) = try await unsafe.executor().lookup("se") else {XCTAssertTrue(false);return}
        XCTAssertEqual(guarded.map(\.target),["Serena"])
        XCTAssertTrue(unsafe.operations.isEmpty)
        let staleLabels = DirectoryFixture([view([box("#vi",label:"Search"),contact("#video",390,"AXLink"),
                                                   contact("#video-edit",325,"AXStaticText"),contact("#vintage",280)])])
        guard case .directory(let valid) = try await staleLabels.executor().lookup("#vi") else {XCTAssertTrue(false);return}
        XCTAssertEqual(valid.map(\.target),["#vintage"])
    }

    @MainActor func testSelection() async throws {
        for phrase in ["this","about this","this page","explain this text","summarize the selected paragraph","this file","the current tab"] {
            XCTAssertNotNil(SelectionReference.parse(phrase),phrase)
        }
        for phrase in ["this afternoon","show this again","about this week's cut","send this tomorrow","what is that","check these","this is fine"] {
            XCTAssertNil(SelectionReference.parse(phrase),phrase)
        }
        for text in ["ask Morgan about this","ask ChatGPT to summarize this", "msg Sam in Messenger this link", "add this to Todoist"] {
            let query=LocalQuery(text,catalog:sampleCatalog)
            XCTAssertFalse(query.canAskJev,text)
        }
        for q in ["ask Morgan about this","send this to Morgan","share this page with Morgan"] {
            XCTAssertEqual(Grammar.unscopedReference(q)?.message?.recipient,"Morgan",q)
        }
        XCTAssertNil(Grammar.unscopedReference("ask ChatGPT to summarize this"))
        let passage = try SelectionContent.checked("A scene\nfrom the cut",origin:"TextEdit")
        let page = try SelectionContent.checked("https://example.org/shot",origin:"Browser")
        XCTAssertEqual(passage.value,"A scene from the cut")
        XCTAssertEqual(try UIRequest.ask(feature:"",prompt:"explain this").including(passage).draft,"explain this — A scene from the cut")
        XCTAssertEqual(try UIRequest.message(person:"Sam",body:"this link").including(page).draft,page.value)
        XCTAssertEqual(try UIRequest.add(kind:"task",text:"this").including(passage).draft,passage.value)
        for rejected in ["", "password = fixture", "API_KEY=fixture123890", "https://user:pass@example.org/path",
                         "https://example.org/preview?token=0123456789","https://example.org/path?%74oken=0123456789",
                         String(repeating:"b",count:1201), "bad\u{202e}text", "a\u{0}b"] {
            XCTAssertNil(try? SelectionContent.checked(rejected,origin:"Test"),"Should reject guarded data")
        }
        XCTAssertNil(try? SelectionContent.checked("fixture",origin:"Passwords"))
        XCTAssertNil(try? UIRequest.message(person:"Sam",body:"this file").including(page))
        XCTAssertNil(try? UIRequest.message(person:"Sam",body:"this link").including(passage))
        let board = NSPasteboard.withUniqueName()
        defer {board.releaseGlobally()}
        let sandbox = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:sandbox,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:sandbox)}
        let source = sandbox.appendingPathComponent("scene notes.txt")
        try Data("Document contents stay out of the draft.".utf8).write(to:source)
        let path = try SelectionContent.file(source,origin:"Files")
        XCTAssertEqual(path.value,source.path)
        XCTAssertEqual(path.kind,.file)
        XCTAssertEqual(try UIRequest.message(person:"Sam",body:"this file").including(path).draft,source.path)
        XCTAssertNil(try? SelectionContent.file(sandbox,origin:"Files"))
        for name in ["recovery codes.txt",".private.txt","script.command"] {
            let file = sandbox.appendingPathComponent(name)
            try Data().write(to:file)
            XCTAssertNil(try? SelectionContent.file(file,origin:"Files"))
        }
        board.clearContents()
        board.writeObjects([source as NSURL])
        XCTAssertEqual(try SelectionContent.currentCopy(board).value,source.path)
        board.clearContents()
        board.setString("An explicit copy",forType:.string)
        let change = board.changeCount
        XCTAssertEqual(try SelectionContent.currentCopy(board).value,"An explicit copy")
        XCTAssertEqual(board.changeCount,change)
        board.setString("1",forType:.init("org.nspasteboard.ConcealedType"))
        XCTAssertNil(try? SelectionContent.currentCopy(board))
        let mock = DirectoryFixture([view([UIControl(id:"web",role:"AXWebArea",label:"Current page",
                                      rect:CGRect(x:10,y:10,width:650,height:640),link:URL(string:page.value)),
                                      UIControl(id:"other",role:"AXLink",label:"Other",link:URL(string:"https://example.org/other"))])])
        let result = try await mock.selection(.link,from:sampleCatalog.exact("Safari")!)
        XCTAssertEqual(result.value,page.value)
        let missing = try? await mock.selection(.text,from:sampleCatalog.exact("Safari")!)
        XCTAssertNil(missing)
        XCTAssertTrue(mock.operations.isEmpty)
    }

    func testHelperSelection() throws {
        XCTAssertEqual(HelperBridge.accessibleLabel("Description: To"),"To")
        XCTAssertEqual(HelperBridge.accessibleLabel("Description: To",title:"tan",fieldValue:"tan"),"To")
        XCTAssertEqual(HelperBridge.accessibleLabel("Description: Message to Sam",title:"Draft",fieldValue:"Draft"),"Message to Sam")
        XCTAssertEqual(HelperBridge.accessibleLabel("Description: People",title:"Description: Group"),"Description: Group")
        XCTAssertEqual(HelperBridge.accessibleLabel("Description: People"),"People")
        XCTAssertEqual(HelperBridge.accessibleLabel("Value: example"),"")
        XCTAssertEqual(HelperBridge.accessibleLabel("New message"),"New message")
        func confirmation(_ changes:[String:Any] = [:],ok:Bool = true,before:String = "initial") throws -> String? {
            var evidence:[String:Any] = ["exactValueMatch":true,"exactValueMatchSource":"refreshed_live_element",
                                         "afterFocusedNodeID":"input","afterTargetFocused":true]
            evidence.merge(changes) {_,new in new}
            let ack:[String:Any] = ["ok":ok,"dispatchSucceeded":true,"preStateToken":before,"postStateToken":"after",
                                    "verification":evidence]
            let response = try JSONDecoder().decode(HelperBridge.Ack.self,from:JSONSerialization.data(withJSONObject:ack))
            return response.verifiedToken(before:"initial",node:"input")
        }
        XCTAssertEqual(try confirmation(),"after")
        XCTAssertNil(try confirmation(ok:false))
        XCTAssertNil(try confirmation(before:"obsolete"))
        XCTAssertNil(try confirmation(["exactValueMatch":false,"exactSelectionMatch":true]))
        XCTAssertNil(try confirmation(["exactValueMatchSource":"preview"]))
        XCTAssertNil(try confirmation(["afterFocusedNodeID":"other"]))
        XCTAssertNil(try confirmation(["afterTargetFocused":false]))
        let browser = sampleCatalog.exact("Safari")!
        func extract(_ text:String? = nil,kind:SelectionReference = .text,role:String = "AXTextArea",
                     parent:String = "AXWindow",window:String = "active",focus:String = "field",
                     source:String = "attributed-visible-range",flags:[String] = ["focused"],
                     items:[String] = [],extras:[[String:Any]] = []) throws -> SelectionContent {
            var summary:[String:Any] = ["focusedNodeID":focus,"selectedTextSource":source,"selectedNodeIDs":items]
            if let text {summary["selectedText"] = text}
            let nodes:[[String:Any]] = [
                ["nodeID":"ancestor","index":0,"rawRole":parent],
                ["nodeID":"field","index":1,"parentIndex":0,"rawRole":role,"flags":flags,
                 "value":["preview":"Unselected text should never appear in a draft"]]
            ]
            let object:[String:Any] = ["window":["pid":93,"bundleID":browser.bundleID,"windowID":window],
                                       "tree":["nodes":nodes+extras],"selectionSummary":summary]
            let data = try JSONSerialization.data(withJSONObject:object)
            let view = try JSONDecoder().decode(HelperBridge.SelectionWindow.self,from:data)
            return try view.content(kind,from:browser,pid:93,windowID:"active")
        }
        XCTAssertEqual(try extract("Two lines\nof text").value,"Two lines of text")
        XCTAssertEqual(try extract("https://example.org/cut").kind,.link)
        XCTAssertNil(try? extract())
        XCTAssertNil(try? extract("example",window:"changed"))
        XCTAssertNil(try? extract("example",role:"AXSecureTextField"))
        XCTAssertNil(try? extract("example",parent:"AXSecureTextField"))
        XCTAssertNil(try? extract("example",focus:"other"))
        XCTAssertNil(try? extract("example",source:"value"))
        XCTAssertNil(try? extract("example",flags:["hidden"]))
        XCTAssertNil(try? extract("API_KEY=fixture123890"))
        XCTAssertNil(try? extract(String(repeating:"x",count:900)))
        XCTAssertNil(try? extract("example",kind:.file))
        XCTAssertNil(try? extract(kind:.file,items:["field","ancestor"]))
        let page:[String:Any] = ["nodeID":"page","rawRole":"AXWebArea","url":"https://example.org/video",
                                 "frameAppKit":["x":0,"y":0,"width":640,"height":460]]
        var other = page
        other["nodeID"] = "other"
        other["url"] = "https://example.org/different"
        XCTAssertEqual(try extract(kind:.link,extras:[page]).value,"https://example.org/video")
        XCTAssertNil(try? extract(kind:.link,extras:[page,other]))
        XCTAssertNil(try? extract(kind:.text,extras:[page]))
        let file = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("Scene notes \(UUID().uuidString).txt")
        try Data().write(to:file)
        defer {try? FileManager.default.removeItem(at:file)}
        let row:[String:Any] = ["nodeID":"row","index":2,"rawRole":"AXRow","parentIndex":0]
        let link:[String:Any] = ["nodeID":"file","index":3,"rawRole":"AXCell","parentIndex":2,"url":file.absoluteString]
        XCTAssertEqual(try extract(kind:.file,items:["row"],extras:[row,link]).value,file.path)
        XCTAssertNil(try? extract(kind:.file,extras:[row,link]))
    }

    @MainActor func testContextPanel() async throws {
        let board = NSPasteboard.withUniqueName()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let vault = ClipboardVault(directory:dir,key:SymmetricKey(size:.bits256))
        let ui = Coordinator(watcher:ClipboardWatcher(pasteboard:board,vault:vault),catalog:sampleCatalog,launchApp:{ _ in
            XCTAssertTrue(false,"App choices must not launch the app")
        })
        let panel = ui.palette
        panel.previewOrigin = .zero
        panel.panel.level = NSWindow.Level(rawValue:Int(CGWindowLevelForKey(.desktopWindow))-1)
        defer {ui.dismiss();board.releaseGlobally();try? FileManager.default.removeItem(at:dir)}
        func waitFor(line:UInt = #line,_ test:()->Bool) async throws {
            for _ in 0..<170 {
                if test() {return}
                try await Task.sleep(nanoseconds:20_000_000)
            }
            XCTAssertTrue(test(),"Panel timeout",line:line)
        }
        let fixture = DirectoryFixture([view([newMessage]),view([box()]),view([box("tan")]+tanOptions),
                                        view([box(label:"Message to Tansy Reed")]),view([box("sample",label:"Message to Tansy Reed")])])
        var connections=0,reads=0
        ui.connect = { app in connections += 1; return fixture.executor(app:app) }
        ui.readContext = { _ in view([newMessage]) }
        let safe = try SelectionContent.checked("Selected scene notes",origin:"TextEdit")
        ui.readSelection = {_,_ in reads += 1;return safe}
        panel.show("msg tan on Messenger sample")
        try await waitFor {panel.last.rows.contains {$0.verb=="Find"}}
        XCTAssertTrue(fixture.operations.isEmpty)
        XCTAssertEqual(connections,0)
        XCTAssertEqual(panel.last.draftBar?.recipient,"tan")
        XCTAssertEqual(panel.last.draftBar?.app,"Messenger")
        panel.onMove(1)
        XCTAssertEqual(panel.last.rows[panel.last.selected].verb,"Find")
        panel.onAccept()
        try await waitFor {panel.visible && panel.last.status.contains("Choose a match")}
        XCTAssertEqual(fixture.operations,["click New message","fill To tan"])
        XCTAssertEqual(panel.last.rows.map(\.title),["Tanner","Tansy Reed","Tanya Chen"])
        XCTAssertFalse(panel.last.allowJev)
        panel.onMove(1)
        panel.onAccept()
        XCTAssertTrue(panel.last.reviewing)
        XCTAssertEqual(panel.last.rows.first?.title,"Message Tansy Reed in Messenger")
        XCTAssertEqual(panel.last.rows.first?.detail,"sample")
        XCTAssertEqual(fixture.operations.count,2)
        panel.onCancel()
        XCTAssertEqual(panel.last.rows.count,3)
        XCTAssertEqual(panel.last.selected,1)
        panel.onAccept()
        panel.onAccept()
        try await waitFor {connections==2 && fixture.operations.count==4 && !panel.visible}
        XCTAssertEqual(fixture.operations,["click New message","fill To tan","click Tansy Reed","fill Message to Tansy Reed sample"])
        try await Task.sleep(nanoseconds:180_000_000)
        XCTAssertFalse(panel.visible)
        ui.connect = {_ in throw OnebarError("Unexpected app connection")}
        panel.show("ask Tansy on Slack where the cut is")
        panel.onComplete()
        XCTAssertEqual(panel.last.draftBar?.active,.body)
        XCTAssertEqual(panel.text,"where the cut is?")
        panel.setText("Keep THIS draft 👋")
        panel.onPrevious()
        XCTAssertEqual(panel.last.draftBar?.active,.recipient)
        XCTAssertEqual(panel.text,"Tansy")
        panel.setText("Jess Rivera")
        panel.onPrevious()
        XCTAssertEqual(panel.last.draftBar?.active,.app)
        panel.setText("messeng")
        panel.onAccept()
        XCTAssertEqual(panel.last.draftBar?.active,.recipient)
        XCTAssertEqual(panel.text,"Jess Rivera")
        panel.onComplete()
        XCTAssertEqual(panel.text,"Keep THIS draft 👋")
        XCTAssertEqual(panel.last.rows.first?.title,"Message Jess Rivera in Messenger")
        XCTAssertEqual(panel.last.rows.first?.detail,"Keep THIS draft 👋")
        panel.setText("open Calendar")
        XCTAssertEqual(panel.last.rows.first?.title,"Message Jess Rivera in Messenger")
        panel.onAccept()
        XCTAssertTrue(panel.last.reviewing)
        panel.onCancel()
        XCTAssertEqual(panel.text,"open Calendar")
        panel.onCancel()
        XCTAssertEqual(panel.text,"msg Jess Rivera on Messenger \"open Calendar\"")
        XCTAssertEqual(panel.last.rows.first?.detail,"open Calendar")
        panel.setText("ask Morgan about this")
        XCTAssertEqual(panel.last.rows.first?.title,"Choose an app for Morgan")
        panel.onAccept()
        XCTAssertEqual(panel.last.draftBar?.active,.app)
        panel.setText("Slack")
        panel.onComplete()
        panel.onComplete()
        XCTAssertEqual(panel.last.draftBar?.active,.body)
        XCTAssertEqual(panel.last.rows.first?.title,"Message Morgan in Slack")
        XCTAssertEqual(panel.last.rows.first?.verb,"Preview")
        XCTAssertEqual(reads,0)
        panel.onAccept()
        try await waitFor {panel.last.reviewing}
        XCTAssertEqual(reads,1)
        XCTAssertEqual(panel.last.previewText,"about this — Selected scene notes")
        XCTAssertFalse(panel.text.contains("Selected"))
        XCTAssertFalse(panel.last.allowJev)
        XCTAssertEqual(panel.last.rows.first?.verb,"Fill draft")
        panel.onCancel()
        XCTAssertNil(panel.last.previewText)
        panel.onCancel()
        panel.setText("ask ChatGPT to summarize this")
        XCTAssertEqual(panel.last.rows.first?.verb,"Preview")
        XCTAssertFalse(panel.last.allowJev)
        panel.onAccept()
        try await waitFor {panel.last.reviewing}
        XCTAssertEqual(panel.last.previewText,"summarize this — Selected scene notes")
        XCTAssertEqual(panel.last.rows.first?.title,"Ask ChatGPT")
        XCTAssertEqual(reads,2)
        panel.onCancel()
        ui.readSelection = {_,_ in throw SelectionContent.unavailable}
        board.clearContents();board.setString("Deliberately chosen clipboard",forType:.string)
        let change = board.changeCount
        panel.onAccept()
        try await waitFor {panel.last.rows.first?.title == "Use current copy"}
        XCTAssertNil(panel.last.previewText)
        XCTAssertFalse(panel.last.reviewing)
        panel.onAccept()
        XCTAssertEqual(panel.last.previewText,"summarize this — Deliberately chosen clipboard")
        XCTAssertEqual(board.changeCount,change)
        panel.onCancel()
        ui.readSelection = {_,_ in throw SelectionContent.protected}
        panel.onAccept()
        try await waitFor {panel.last.status.contains("Private")}
        XCTAssertNil(panel.last.previewText)
        XCTAssertTrue(panel.last.rows.isEmpty)
        panel.onCancel()
        ui.readSelection = {_,_ in
            try? await Task.sleep(nanoseconds:300_000_000)
            return safe
        }
        panel.onAccept()
        try await Task.sleep(nanoseconds:60_000_000)
        panel.setText("parsec")
        try await Task.sleep(nanoseconds:375_000_000)
        XCTAssertEqual(panel.last.rows.first?.title,"Parsec")
        XCTAssertNil(panel.last.previewText)
        XCTAssertFalse(panel.last.reviewing)
        XCTAssertFalse(panel.panel.isKeyWindow)
        XCTAssertEqual(connections,2)

        // A lookup activates the destination app. The second review must
        // show the original selection, never a new selection in that app.
        let combination = DirectoryFixture([view([newMessage]),view([box()]),view([box("tan")]+tanOptions),
                                           view([box(label:"Message to Tanya Chen")]),
                                           view([box(safe.value,label:"Message to Tanya Chen")])])
        var originalReads = 0
        ui.connect = { app in combination.executor(app:app) }
        ui.readSelection = {_,_ in originalReads += 1; return safe}
        panel.setText("msg tan on Messenger this")
        try await waitFor {panel.last.rows.count==2}
        panel.onMove(1)
        XCTAssertEqual(panel.last.rows[panel.last.selected].verb,"Preview")
        panel.onAccept()
        try await waitFor {panel.last.reviewing}
        XCTAssertEqual(panel.last.previewText,safe.value)
        XCTAssertEqual(panel.last.rows.first?.verb,"Find")
        XCTAssertTrue(combination.operations.isEmpty)
        panel.onAccept()
        try await waitFor {panel.visible && panel.last.rows.count==3}
        XCTAssertEqual(originalReads,1)
        XCTAssertFalse(panel.text.contains(safe.value))
        XCTAssertFalse(panel.last.canComplete)
        panel.onMove(2)
        panel.onAccept()
        try await waitFor {panel.last.reviewing}
        XCTAssertEqual(panel.last.previewText,safe.value)
        XCTAssertEqual(panel.last.rows.first?.title,"Message Tanya Chen in Messenger")
        XCTAssertEqual(panel.last.rows.first?.verb,"Fill draft")
        panel.onCancel()
        XCTAssertNil(panel.last.previewText)
        XCTAssertEqual(panel.last.rows.count,3)
        XCTAssertEqual(panel.last.selected,2)
        panel.onAccept()
        try await waitFor {panel.last.reviewing}
        panel.onAccept()
        try await waitFor {combination.operations.count==4 && !panel.visible}
        XCTAssertEqual(originalReads,1)
        XCTAssertEqual(combination.operations,["click New message","fill To tan","click Tanya Chen","fill Message to Tanya Chen "+safe.value])
        XCTAssertEqual(board.changeCount,change)
        try await Task.sleep(nanoseconds:180_000_000)
        XCTAssertFalse(panel.visible)
        let assistant = DirectoryFixture([view([box(label:"Prompt")]),view([box("summarize this — "+safe.value,label:"Prompt")])])
        ui.connect = { app in assistant.executor(app:app) }
        panel.show("ask ChatGPT to summarize this")
        panel.onAccept()
        try await waitFor {panel.last.reviewing}
        XCTAssertTrue(assistant.operations.isEmpty)
        panel.onAccept()
        try await waitFor {assistant.operations.count==1 && !panel.visible}
        XCTAssertEqual(assistant.operations,["fill Prompt summarize this — "+safe.value])
        try await Task.sleep(nanoseconds:180_000_000)
        XCTAssertFalse(panel.visible)
        XCTAssertEqual(board.changeCount,change)

        // Return on the first result, without manually selecting “Find”.
        // Once the app is active, a late match must not trigger a new read
        // or turn an expanded draft into part of the original query.
        let fallback = DirectoryFixture([view([newMessage]),view([box()]),view([box("tan")]+tanOptions),
                                        view([box(label:"Message to Tansy Reed")]),
                                        view([box(safe.value,label:"Message to Tansy Reed")])])
        ui.connect = {app in fallback.executor(app:app)}
        let before = originalReads
        panel.show("send this to tan on Messenger")
        XCTAssertEqual(panel.last.rows.first?.verb,"Preview")
        panel.onAccept()
        try await waitFor {panel.last.reviewing}
        XCTAssertEqual(panel.last.previewText,safe.value)
        XCTAssertEqual(originalReads,before+1)
        panel.onAccept()
        try await waitFor {panel.visible && panel.last.rows.count==3}
        XCTAssertEqual(fallback.operations,["click New message","fill To tan"])
        XCTAssertFalse(panel.text.contains(safe.value))
        panel.onMove(1)
        panel.onAccept()
        try await waitFor {panel.last.reviewing}
        XCTAssertEqual(panel.last.rows.first?.title,"Message Tansy Reed in Messenger")
        XCTAssertEqual(panel.last.previewText,safe.value)
        XCTAssertEqual(originalReads,before+1)
        panel.onAccept()
        try await waitFor {fallback.operations.count==4 && !panel.visible}
        XCTAssertEqual(fallback.operations.last,"fill Message to Tansy Reed "+safe.value)
        XCTAssertEqual(board.changeCount,change)
    }
}
