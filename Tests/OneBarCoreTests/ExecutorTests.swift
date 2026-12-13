#if !ONEBAR_PORTABLE_TESTS
import XCTest
#endif
import Foundation
@testable import onebar

/// A small, stateful control tree. Any activation beyond a prepared text field fails the test.
private final class TestTransport:UITransport {
    var states:[UISnapshot]
    var index = 0
    var attempts = [String]()
    var stateOnSecondRead:UISnapshot?
    private var reads = 0
    init(_ states:[UISnapshot]) {self.states = states}
    func read(menu:[String]) async throws -> UISnapshot {
        reads += 1
        if reads == 2, let stateOnSecondRead { states[index] = stateOnSecondRead }
        return states[index]
    }
    func perform(_ op:DesktopOperation,on state:UISnapshot) async throws {
        guard states[index].token == state.token else {throw DesktopProblem.stale}
        switch op {
        case .click(let n): attempts.append("press:"+n.label)
        case .type(let n,let t): attempts.append("fill:"+n.label+"="+t)
        case .refineSearch:throw DesktopProblem.unavailable
        case .completionLetter(let n,let t): attempts.append("prefix:"+n.label+"="+t)
        }
        guard index+1 < states.count else {throw DesktopProblem.unverified}
        index += 1
    }
}

private func button(_ label:String,id:String? = nil) -> UIControl {
    UIControl(id:id ?? label,role:"AXButton",label:label,rect:CGRect(x:20,y:50,width:100,height:26),pressed:true)
}

private func field(_ label:String,value:String = "",role:String = "AXTextArea",expanded:Bool = false) -> UIControl {
    UIControl(id:"field:"+label,role:role,label:label,value:value,rect:CGRect(x:45,y:400,width:350,height:36),
              focused:true,editable:true,expanded:expanded)
}

private func row(_ label:String,_ position:Int = 1) -> UIControl {
    UIControl(id:"row:"+label+String(position),role:"AXStaticText",label:label,rect:CGRect(x:50,y:400-position*34,width:165,height:22),pressed:true)
}

private func snapshot(_ elements:[UIControl],pid:Int32=123)-> UISnapshot {
    UISnapshot(window:"panel",pid:pid,token:UUID().uuidString,frame:CGRect(x:0,y:0,width:500,height:500),
               controls:elements,label:"Workspace")
}
private func executor(_ transport:TestTransport) -> Executor {
    let picker = Executor(app:DesktopApp("A completely new app"),driver:transport,pid:123)
    return picker
}
final class ExecutorTests:XCTestCase {
    func testBoundedMessage() async throws {
        let outline = ConversationScope.none.children(role:"AXOutline",label:"Channels and direct messages",expanded:false)
        let contacts = outline.children(role:"AXRow",label:"Direct messages",expanded:true)
        let channels = outline.children(role:"AXRow",label:"Channels",expanded:true)
        let section = outline.children(role:"AXRow",label:"Studio",expanded:true)
        XCTAssertEqual(contacts,.people)
        XCTAssertEqual(channels,.channels)
        XCTAssertEqual(section,.section)
        XCTAssertEqual(ConversationScope.none.children(role:"AXList",label:"Messages",expanded:false),.none)
        func option(_ name:String,_ kind:ConversationScope,_ n:Int = 1) -> UIControl {
            var item = row(name,n); item.role = "AXRow"; item.scope = kind; item.pressed=false
            return item
        }
        let person = option("Alex Roy (away)",contacts)
        let room = option("release-notes (private, starred, last message preview)",section,2)
        let context = snapshot([person,room,option("#release-notes-archive",channels,3),option("Alex Roy",.none,4),
                                row("Alex Roy"),button("Alex Roy"),option("Add people",contacts),option("Sam, Pat",contacts),
                                option("Alex Roy (external)",contacts),option("Preview: sample content",contacts)])
        XCTAssertEqual(Grounding.conversations("alex",in:context).map(\.target),["Alex Roy"])
        XCTAssertEqual(Grounding.conversations("@",in:context).map(\.target),["Alex Roy"])
        XCTAssertEqual(Grounding.conversations("#release",in:context).map(\.target),["#release-notes","#release-notes-archive"])
        XCTAssertTrue(Grounding.conversations("release",in:context,peopleOnly:true).isEmpty)
        XCTAssertTrue(Grounding.conversations("message preview",in:context).isEmpty)
        XCTAssertTrue(Grounding.conversations("alex",in:snapshot([person,option("Alex Roy",contacts,2)])).isEmpty)
        XCTAssertFalse(Grounding.canOffer(room))
        let composer = field("Message to release-notes")
        let header = UIControl(id:"bar",role:"AXTabGroup",label:"#release-notes tabs")
        let channel = snapshot([composer,header,room])
        XCTAssertNil(Executor.addressed(channel,to:"release-notes"))
        XCTAssertNil(Executor.addressed(snapshot([composer]),to:"#release-notes"))
        XCTAssertNil(Executor.addressed(snapshot([field("Message to #release-notes")]),to:"release-notes"))
        XCTAssertNil(Executor.addressed(snapshot([field("Message to #release-notes-archive")]),to:"#release-notes"))
        XCTAssertNil(Executor.addressed(snapshot([field("Message to #release.notes")]),to:"#release-notes"))
        XCTAssertNotNil(Executor.addressed(channel,to:"#release-notes"))
        XCTAssertNotNil(Executor.addressed(snapshot([field("Message to #release-notes")]),to:"#release-notes"))
        let sentry=TestTransport([context,channel,snapshot([field("Message to release-notes",value:"test"),header,button("Send")])])
        if case .prepared = try await executor(sentry).run(.message(person:"#release-notes",body:"test")) {} else {XCTAssertTrue(false)}
        XCTAssertEqual(sentry.attempts,["press:"+room.label,"fill:Message to release-notes=test"])
        let dm=TestTransport([context,snapshot([field("Message to Alex Roy")]),snapshot([field("Message to Alex Roy",value:"test")])])
        if case .prepared = try await executor(dm).run(.message(person:"Alex Roy",body:"test")) {} else {XCTAssertTrue(false)}
        XCTAssertEqual(dm.attempts,["press:"+person.label,"fill:Message to Alex Roy=test"])
        let changed=TestTransport([context,snapshot([field("Message to #release-notes-archive")])])
        if case .handoff = try await executor(changed).run(.message(person:"#release-notes",body:"test")) {} else {XCTAssertTrue(false)}
        XCTAssertEqual(changed.attempts,["press:"+room.label])
        var hidden = room; hidden.rect = .zero
        let find = TestTransport([snapshot([hidden,field("Search",role:"AXTextField")]),
                                  snapshot([field("Search",value:"#release-notes",role:"AXTextField")])])
        if case .handoff(_,let original) = try await executor(find).run(.message(person:"#release-notes",body:"test")) {
            XCTAssertEqual(original,"test")
        } else {XCTAssertTrue(false)}
        XCTAssertEqual(find.attempts,["fill:Search=#release-notes"])
        var risky=button("Delete");risky.scope = .people
        XCTAssertNil(Grounding.conversation(risky))
        for state in [snapshot([field("Message to #release-notes",value:"already here")]),
                      snapshot([room,option("#release-notes",channels,2)]),snapshot([field("Message to release-notes")]),
                      snapshot([option("#release-notes-archive",channels)])] {
            let stop = TestTransport([state])
            if case .handoff = try await executor(stop).run(.message(person:"#release-notes",body:"test")) {} else {XCTAssertTrue(false)}
            XCTAssertTrue(stop.attempts.isEmpty)
        }
        let name="Sam", body="test message"
        let new = button("New message")
        let stateA=snapshot([new])
        let stateB=snapshot([new,field("To:",role:"AXComboBox")])
        let stateC=snapshot([new,field("To:",value:"s",role:"AXComboBox",expanded:true),row("Sam Away Sam Smith"),row(name),row("Sam, Alex",2)])
        let stateD=snapshot([new,field("To:",value:name,role:"AXComboBox"),field("Message to Sam")])
        let stateE=snapshot([new,field("Message to Sam",value:body),button("Send")])
        let driver=TestTransport([stateA,stateB,stateC,stateD,stateE])
        let result=try await executor(driver).run(.message(person:name,body:body))
        if case .prepared = result {} else {XCTAssertTrue(false,"message should be prepared")}
        XCTAssertEqual(driver.attempts,["press:New message","prefix:To:=s","press:Sam","fill:Message to Sam=test message"])
        let existing=TestTransport([snapshot([field("Message to Sam",value:"current user draft")])])
        if case .handoff = try await executor(existing).run(.message(person:name,body:body)) {} else {XCTAssertTrue(false)}
        XCTAssertTrue(existing.attempts.isEmpty)
        for short in ["to","search","message","find people","task name","Type a message"] {
            let editor = field("Message to Sam",value:short)
            XCTAssertFalse(editor.isBlank,short)
            let active = TestTransport([snapshot([editor])])
            if case .handoff = try await executor(active).run(.message(person:name,body:body)) {} else {XCTAssertTrue(false,short)}
            XCTAssertTrue(active.attempts.isEmpty,short)
        }
        let wrong=TestTransport([snapshot([field("Message to Sam and 1 other")])])
        if case .handoff = try await executor(wrong).run(.message(person:name,body:body)) {} else {XCTAssertTrue(false)}
        XCTAssertTrue(wrong.attempts.isEmpty)
    }

    func testSafety() throws {
        let recipient = field("To:",value:"sam",role:"AXComboBox",expanded:true)
        let original = snapshot([field("To:",role:"AXComboBox")])
        XCTAssertNil(Executor.recipient("Sam",in:snapshot([recipient,row("Sam"),row("Sam",2)]),previous:original))
        XCTAssertNil(Executor.recipient("Sam",in:snapshot([recipient,row("Sam"),row("Sam, Taylor")]),previous:original))
        XCTAssertNil(Executor.recipient("Sam",in:snapshot([recipient,row("Sam Lee")]),previous:original))
        XCTAssertNil(Executor.recipient("Sam",in:snapshot([recipient,row("Sam",0)]),previous:original))
        var passive=row("Sam")
        passive.pressed=false
        XCTAssertNil(Executor.recipient("Sam",in:snapshot([recipient,passive]),previous:original))
        XCTAssertNil(Executor.addressed(snapshot([field("To:",value:"Sam, Riley",role:"AXComboBox"),field("Message to Sam")]),to:"Sam"))
        XCTAssertNil(Executor.addressed(snapshot([field("Message to Sam, Riley")]),to:"Sam"))
        XCTAssertNil(Executor.addressed(snapshot([field("Message to Sameer")]),to:"Sam"))
        XCTAssertNil(Executor.addressed(snapshot([recipient,field("Message to Sam")]),to:"Sam"))
        XCTAssertNotNil(Executor.addressed(snapshot([field("Message to Sam")]),to:"Sam"))
        for input in ["\n","\r","line\ntwo","\u{2028}","abc\t123",""] { XCTAssertFalse(Grounding.transferable(input)) }
        for action in ["Delete","Reset password","Send message","Post","Start huddle","Buy now","Share file","Install","Quit Application","Empty trash","All Clear","Paste","Confirm","Save"] {
            XCTAssertFalse(Grounding.canOffer(button(action)),action)
        }
        XCTAssertTrue(Grounding.canOffer(button("New chat")))
        XCTAssertNil(Executor.primary(snapshot([button("Delete")]),["^Delete$"]))
        XCTAssertFalse(Grounding.canOffer(field("Query")))
        let editor=field("Message",value:"Send a message")
        XCTAssertTrue(editor.isBlank)
        XCTAssertFalse(field("Message",value:"Message").isBlank)
        XCTAssertFalse(field("To:",value:"to",role:"AXComboBox").isBlank)
        XCTAssertTrue(field("Task name",value:"Task name",role:"AXTextField").isBlank)
        var explicit = field("Editor",value:"Your caption")
        explicit.placeholder = "Your caption"
        XCTAssertTrue(explicit.isBlank)
        explicit.value = "Message"
        XCTAssertFalse(explicit.isBlank)
        XCTAssertTrue(Executor.verifiedInput(snapshot([field("Message",value:"helloSend a message")]),text:"hello",expected:editor))
        XCTAssertFalse(Executor.verifiedInput(snapshot([field("Message",value:"helloworld")]),text:"hello",expected:editor))
        XCTAssertFalse(Executor.verifiedInput(snapshot([field("Other",value:"hello")]),text:"hello",expected:editor))
        XCTAssertFalse(Executor.verifiedInput(snapshot([field("Message",value:"hello")]),text:"hello there",expected:editor))
        let rows = [button("Zoom to Fit"),button("Settings"),button("Notes"),button("Search")]
        let ranks = Grounding.rank("settings",from:rows,frame:CGRect(x:0,y:0,width:600,height:600))
        XCTAssertEqual(ranks.first?.node.label,"Settings")
        XCTAssertEqual(ranks.count,1)
        XCTAssertEqual(ranks.first?.model,0)
        let fuzzy=Grounding.rank("setings",from:rows,frame:CGRect(x:0,y:0,width:600,height:600))
        XCTAssertEqual(fuzzy.first?.node.label,"Settings")
        XCTAssertTrue(fuzzy.contains(where:{$0.model != 0}))
    }

    func testSearchDialog() async throws {
        let group = UIControl.searchChildren(role:"AXGroup",label:"Search",inherited:false)
        XCTAssertTrue(group)
        XCTAssertTrue(UIControl.searchChildren(role:"AXGroup",label:"",inherited:group))
        XCTAssertFalse(UIControl.searchChildren(role:"AXList",label:"",inherited:group))
        XCTAssertFalse(UIControl.searchChildren(role:"AXGroup",label:"Filters",inherited:group))
        XCTAssertFalse(UIControl.searchChildren(role:"AXButton",label:"Search",inherited:false))
        XCTAssertFalse(UIControl.searchChildren(role:"AXGroup",label:"Search results",inherited:false))

        var query = field("Query",value:"\n",role:"AXComboBox")
        query.inSearchGroup = group
        var filled = query
        filled.value = "rough cut"
        let opened = TestTransport([snapshot([button("Search")]),snapshot([query]),snapshot([filled])])
        if case .handoff(let message,let original) = try await executor(opened).run(.search("rough cut")) {
            XCTAssertTrue(message.contains("didn’t expose results"))
            XCTAssertNil(original)
        } else {XCTAssertTrue(false,"A filled field alone must never count as a successful search")}
        XCTAssertEqual(opened.attempts,["press:Search","fill:Query=rough cut"])

        let existing = TestTransport([snapshot([query]),snapshot([filled])])
        existing.stateOnSecondRead = snapshot([query])
        if case .handoff(let message,let original) = try await executor(existing).run(.search("rough cut")) {
            XCTAssertTrue(message.contains("didn’t expose results"))
            XCTAssertNil(original)
        } else {XCTAssertTrue(false,"A filled field alone must never count as a successful search")}
        XCTAssertEqual(existing.attempts,["fill:Query=rough cut"])

        var unscoped = query, blurred = query, offscreen = query, other = query, disabled = query
        unscoped.inSearchGroup = false
        blurred.focused = false
        offscreen.rect = CGRect(x:700,y:700,width:100,height:20)
        other.label = "Message"
        disabled.enabled = false
        let invalid = [[unscoped],[blurred],[offscreen],[filled],[other],[disabled],
                       [query,field("To")],[field("Query")]]
        for controls in invalid {
            let unsafe = TestTransport([snapshot(controls)])
            if case .handoff = try await executor(unsafe).run(.search("rough cut")) {} else {XCTAssertTrue(false)}
            XCTAssertTrue(unsafe.attempts.isEmpty)
        }

        var different = query, newWindow = snapshot([query])
        different.id = "replacement"
        newWindow.window = "another window"
        for next in invalid.map({snapshot($0)}) + [snapshot([different]),newWindow,snapshot([query],pid:999)] {
            let changed = TestTransport([snapshot([query])])
            changed.stateOnSecondRead = next
            if case .handoff = try await executor(changed).run(.search("rough cut")) {} else {XCTAssertTrue(false)}
            XCTAssertTrue(changed.attempts.isEmpty)
        }
    }

    func testAppActions() async throws {
        let add=button("Add task")
        let t=TestTransport([snapshot([add]),snapshot([field("Task name")]),snapshot([field("Task name",value:"xyzTask name"),add])])
        if case .prepared = try await executor(t).run(.add(kind:"task",text:"xyz")) {} else {XCTAssertTrue(false,"task not prepared")}
        XCTAssertEqual(t.attempts,["press:Add task","fill:Task name=xyz"])
        let editor=field("Message",value:"Send a message")
        let dot=TestTransport([snapshot([button("Dot controls"),editor]),snapshot([field("Message",value:"questionSend a message"),button("Send")])])
        if case .prepared = try await executor(dot).run(.ask(feature:"Dot",prompt:"question")) {} else {XCTAssertTrue(false,"chat not prepared")}
        XCTAssertEqual(dot.attempts,["fill:Message=question"])
        let wrong=TestTransport([snapshot([editor])])
        if case .handoff = try await executor(wrong).run(.ask(feature:"Dot",prompt:"question")) {} else {XCTAssertTrue(false)}
        XCTAssertTrue(wrong.attempts.isEmpty)
        let other=TestTransport([snapshot([field("Search")]),snapshot([field("Search",value:"project")])])
        if case .handoff(let message,let original) = try await executor(other).run(.search("project")) {
            XCTAssertTrue(message.contains("didn’t expose results"))
            XCTAssertNil(original)
        } else {XCTAssertTrue(false,"A filled field alone must never count as a successful search")}
        XCTAssertEqual(other.attempts,["fill:Search=project"])
        let changed=TestTransport([snapshot([button("Also Open")])])
        do { _ = try await executor(changed).pick(button("Show Sidebar"));XCTAssertTrue(false,"stale control pressed") }
        catch { XCTAssertEqual(error as? OnebarError,DesktopProblem.stale) }
        XCTAssertTrue(changed.attempts.isEmpty)
        let canceled=TestTransport([snapshot([editor])])
        let job=Task {try await Task.sleep(nanoseconds:20_000_000);return try await executor(canceled).run(.ask(feature:"",prompt:"question"))}
        job.cancel()
        _ = try? await job.value
        XCTAssertTrue(canceled.attempts.isEmpty)
    }
}
