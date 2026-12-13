#if !ONEBAR_PORTABLE_TESTS
import XCTest
#endif
import AppKit
import CryptoKit
@testable import onebar

private let area=CGRect(x:0,y:0,width:650,height:480)
private func node(_ name:String,role:String="AXButton",_ value:String="",in form:FormScope=FormScope()) -> UIControl {
    let editor=["AXTextField","AXTextArea","AXSearchField","AXComboBox"].contains(role)
    return UIControl(id:name,role:role,label:name,value:value,rect:CGRect(x:18,y:52,width:260,height:30),
                     focused:editor,editable:editor,pressed:role=="AXButton",form:form)
}
private func view(_ controls:[UIControl]) -> UISnapshot {
    UISnapshot(window:"document",pid:117,token:UUID().uuidString,frame:area,controls:controls,label:"Editor")
}
private final class MockApp:UITransport {
    let views:[UISnapshot]
    var index=0, reads=0
    var interrupt:((inout UISnapshot,Int,Int)->Void)?
    var operations=[String]()
    var canUseSearchMenu=false
    var disconnect=false
    var app=DesktopApp("Unseen App")
    init(_ views:[[UIControl]]) {self.views=views.map(view)}
    func executor()->Executor {Executor(app:app,driver:self,pid:117)}
    func read(menu:[String]) async throws -> UISnapshot {
        var state=views[index]
        reads += 1
        interrupt?(&state,index,reads)
        return state
    }
    func perform(_ op:DesktopOperation,on state:UISnapshot) async throws {
        guard views[index].token==state.token else {throw DesktopProblem.stale}
        switch op {
        case .click(let node):operations.append("press "+node.label)
        case .type(let node,let text):operations.append("enter "+node.label+" "+text)
        case .refineSearch(let field,let proof,let text):
            guard proof.canReplace(field,in:state) else {throw DesktopProblem.stale}
            operations.append("refine "+proof.term+" to "+text)
        case .completionLetter:throw DesktopProblem.unavailable
        }
        guard index<views.count-1 else {throw DesktopProblem.unverified}
        index += 1;reads=0
    }
    func restoreFilter(_ field:UIControl,query:String,on state:UISnapshot) async throws {
        guard views[index].token==state.token,state.linkedFilter(value:query)==field else {throw DesktopProblem.stale}
        operations.append("restore empty")
    }
    func submit(_ action:Submission,on state:UISnapshot) async throws {
        guard state.token==views[index].token,action.valid(in:state) else {throw DesktopProblem.stale}
        operations.append("submit "+(action.button?.label ?? "AXConfirm"))
        guard !disconnect else {throw DesktopProblem.unverified}
        if index+1<views.count {index += 1;reads=0}
    }
}
private let searchScope=FormScope(search:"bar")
private let resultScope=FormScope(results:"answers")
private let taskScope=FormScope(task:"quick")
private let blank=node("Search",role:"AXTextField",in:searchScope)
private let filled=node("Search",role:"AXTextField","rough cut",in:searchScope)
private let find=node("Show results for: rough cut",in:searchScope)
private let row=node("The rough cut needs music",role:"AXStaticText",in:resultScope)
private let empty=node("Task name",role:"AXTextField",in:taskScope)
private let title=node("Task name",role:"AXTextField","Check the render",in:taskScope)
private let button=node("Add task",in:taskScope)
private let item=node("Check the render",role:"AXCheckBox")
private let taskRequest=UIRequest.add(kind:"task",text:"Check the render")

final class BackgroundTests:XCTestCase {
    func testTargets() throws {
        let menu=[node("Select clip"),node("Add Marker"),node("Open in Timeline"),node("Loop"),node("Playback Settings")]
        for (typed,expected) in [("markr","Add Marker"),("makrer","Add Marker"),("play on repeat","Loop"),("Add Marker","Add Marker")] {
            let rank=Grounding.rank(typed,from:menu,frame:area).first
            XCTAssertEqual(rank?.node.label,expected,typed)
            XCTAssertTrue((rank?.score ?? 0)>38,typed)
        }
        var edit=node("Add Marker");edit.menu="Edit"
        var clip=edit;clip.menu="Clip"
        XCTAssertEqual(Grounding.rank("Add Marker",from:[edit,clip],frame:area).count,2)
        XCTAssertEqual(Grounding.rank("Clip Add Marker",from:[edit,clip],frame:area).map(\.node),[clip])
        XCTAssertNil(Executor.primary(view([node("New Chat"),node("New Chat")]),["^New Chat$"]))
        for title in ["Run","Evaluate","Revert Changes","Run Macro","Flatten Image","Execute Code","Publish","Pay now","Reset permissions"] {
            XCTAssertFalse(Grounding.canOffer(node(title)),title)
            XCTAssertTrue(Grounding.rank(title,from:menu,frame:area).isEmpty,title)
        }
        var automation=node("Start")
        automation.menu="Utilities › Scripts"
        XCTAssertFalse(Grounding.canOffer(automation))
        var disabled=node("New Chat")
        disabled.pressed=false
        XCTAssertFalse(Grounding.canOffer(disabled))
        for command in ["Writer delete all","Writer run shell command","click Publish in Writer"] {
            XCTAssertEqual(planned(command).map(\.row.id),["restricted-control"],command)
        }
        XCTAssertEqual(planned("search Writer for delete everything").first?.action.route,.control)
        XCTAssertEqual(planned("add review the export task to Todoist").first?.action.route,.task)
        let general=node("Search")
        let scoped=node("Search in document")
        var decorative=node("User picker",role:"AXTextField");decorative.isNativeSearch=true
        XCTAssertFalse(decorative.isSearchInput)
        XCTAssertEqual(view([general,scoped,decorative]).searchLauncher,general)
        XCTAssertNil(view([general,general]).searchLauncher)
        var toolbar=node("Add task");toolbar.focused=true
        XCTAssertEqual(view([node("Add task"),toolbar]).taskLauncher,toolbar)
        XCTAssertNil(view([node("Add task"),node("Add task")]).taskLauncher)
        XCTAssertNil(view([toolbar,empty]).taskLauncher)
        XCTAssertNil(view([button]).taskLauncher)
        for name in ["Search and replace","Search or enter address","Search commands","Search password","Search or type URL","Filter messages and send"] {
            XCTAssertFalse(node(name,role:"AXTextField").isSearchInput,name)
        }
        let invisible=node("Show results for: rough cut",role:"AXStaticText",in:searchScope)
        for action in [node("Search"),node("Send",in:searchScope),invisible,node("Show results for: rough cut!",in:searchScope),
                       node("Search",in:FormScope(search:"elsewhere"))] {
            XCTAssertNil(Submission.make(.search,field:filled,text:"rough cut",in:view([filled,action])),action.label)
        }
        XCTAssertNil(Submission.make(.search,field:filled,text:"rough cut",in:view([filled,find,find])))
        XCTAssertNil(Submission.make(.task,field:title,text:"Check the render",in:view([title,button,button])))
        for action in [node("Add task"),node("Create task",in:FormScope(task:"other")),node("Submit",in:taskScope),node("Save",in:taskScope)] {
            XCTAssertNil(Submission.make(.task,field:title,text:"Check the render",in:view([title,action])))
        }
        for name in ["Send","Delete layer","Delete All","Install Plug-in","Share with Team","Transfer","Save As","Export","Approve","Publish","Send to render queue"] {
            XCTAssertFalse(Grounding.canOffer(node(name)),name)
        }
        let approved=try XCTUnwrap(Submission.make(.task,field:title,text:"Check the render",in:view([title,button])))
        for index in 0..<6 {
            var current=view([title,button])
            switch index {
            case 0:current.controls[0].value+="!"
            case 1:current.controls[0].truncated=true
            case 2:current.controls[1].enabled=false
            case 3:current.controls[1].rect.origin.x+=1
            case 4:current.controls[1].form.task="other"
            default:current.controls.append(node("To",role:"AXTextField"))
            }
            XCTAssertFalse(approved.valid(in:current))
        }
    }
    func testSearch() async throws {
        let app=MockApp([[node("Search"),node("Search in sidebar")],[blank],[filled,find],[filled,row]])
        guard case .matches(let rows,let source)=try await app.executor().run(.search("rough cut")) else {XCTAssertTrue(false);return}
        XCTAssertEqual(rows.map(\.text),["The rough cut needs music"])
        XCTAssertTrue(source.contains("Search results"))
        XCTAssertEqual(app.operations,["press Search","enter Search rough cut","submit Show results for: rough cut"])
        var group=node("Search results for “rough cut”",role:"AXGroup")
        group.id="answers"
        let elsewhere=node("Other rough cut",role:"AXStaticText",in:FormScope(results:"unrelated"))
        let replaced=MockApp([[blank],[filled,find],[group,row,elsewhere]])
        guard case .matches(let found,_)=try await replaced.executor().run(.search("rough cut")) else {XCTAssertTrue(false);return}
        XCTAssertEqual(found.map(\.text),[row.label])
        XCTAssertEqual(replaced.operations.count,2)
        XCTAssertNil(view([group]).resultScope(for:"rough cut 2"))
        XCTAssertNil(view([node("Search results for rough cut",role:"AXStaticText")]).resultScope(for:"rough cut"))
        var other=group;other.id="unrelated"
        XCTAssertNil(view([group,other]).resultScope(for:"rough cut"))
        let live=MockApp([[blank],[filled,row,node("Secret rough cut",role:"AXStaticText",in:resultScope),find]])
        if case .matches(let matches,_)=try await live.executor().run(.search("rough cut")) {
            XCTAssertEqual(matches.map(\.text),[row.label])
        } else {XCTAssertTrue(false)}
        XCTAssertEqual(live.operations,["enter Search rough cut"])
        let none=MockApp([[blank],[filled,node("No results found",role:"AXStaticText",in:resultScope)]])
        if case .matches(let matches,let note)=try await none.executor().run(.search("rough cut")) {
            XCTAssertTrue(matches.isEmpty);XCTAssertTrue(note.hasPrefix("No matches"))
        } else {XCTAssertTrue(false)}
        let partial=MockApp([[node("The rough cut is running late",role:"AXStaticText")]])
        if case .matches(let matches,let note)=try await partial.executor().run(.search("rough cut")) {
            XCTAssertEqual(matches.count,1);XCTAssertTrue(note.contains("Current window only"))
        } else {XCTAssertTrue(false)}
        XCTAssertTrue(partial.operations.isEmpty)
        let sticky=MockApp([[blank],[filled,find]])
        sticky.interrupt={snapshot,index,reads in if index==1 && reads>1 {snapshot.controls[0].value=""}}
        if case .handoff=try await sticky.executor().run(.search("rough cut")) {} else {XCTAssertTrue(false)}
        XCTAssertEqual(sticky.operations,["enter Search rough cut"])
        var native=blank;native.canConfirm=true;native.isNativeSearch=true
        var entered=native;entered.value="rough cut"
        let confirm=MockApp([[native],[entered],[entered,row]])
        if case .matches=try await confirm.executor().run(.search("rough cut")) {} else {XCTAssertTrue(false)}
        XCTAssertEqual(confirm.operations,["enter Search rough cut","submit AXConfirm"])
        let disconnected=MockApp([[blank],[filled,find]])
        disconnected.disconnect=true
        if case .handoff(_,let draft)=try await disconnected.executor().run(.search("rough cut")) {XCTAssertNil(draft)}
        else {XCTAssertTrue(false)}
        XCTAssertEqual(disconnected.operations.filter{$0.hasPrefix("submit")}.count,1)
    }
    func testConfirmedTask() async throws {
        let ok=MockApp([[node("Add task")],[empty,button],[title,button],[item]])
        if case .prepared(let status)=try await ok.executor().run(taskRequest,confirmedTask:true) {
            XCTAssertTrue(status.hasPrefix("Task added"))
        } else {XCTAssertTrue(false)}
        XCTAssertEqual(ok.operations,["press Add task","enter Task name Check the render","submit Add task"])
        let draft=MockApp([[empty,button],[title,button]])
        if case .prepared(let status)=try await draft.executor().run(taskRequest){XCTAssertTrue(status.contains("Draft"))}
        else {XCTAssertTrue(false)}
        XCTAssertEqual(draft.operations,["enter Task name Check the render"])
        let existing=MockApp([[empty,button,item]])
        if case .handoff=try await existing.executor().run(taskRequest,confirmedTask:true){} else {XCTAssertTrue(false)}
        XCTAssertTrue(existing.operations.isEmpty)
        let wrong=MockApp([[empty,button],[title,button,button]])
        if case .handoff=try await wrong.executor().run(taskRequest,confirmedTask:true){} else {XCTAssertTrue(false)}
        XCTAssertEqual(wrong.operations,["enter Task name Check the render"])
        for k in 0..<4 {
            let stale=MockApp([[empty,button],[title,button],[item]])
            stale.interrupt={s,i,n in
                if i==1 && n==3 {
                    switch k {
                    case 0:s.window="another"
                    case 1:s.controls[0].value="Changed"
                    case 2:s.pid=999
                    default:s.controls[1].rect.origin.x+=45
                    }
                }
            }
            do {_=try await stale.executor().run(taskRequest,confirmedTask:true);XCTAssertTrue(false,"stale dispatch")}
            catch {XCTAssertEqual(error as? OnebarError,DesktopProblem.stale)}
            XCTAssertEqual(stale.operations,["enter Task name Check the render"])
        }
        let timeout=MockApp([[empty,button],[title,button],[]])
        if case .handoff(let note,let draft)=try await timeout.executor().run(taskRequest,confirmedTask:true) {
            XCTAssertTrue(note.contains("Couldn’t verify"));XCTAssertNil(draft)
        } else {XCTAssertTrue(false)}
        XCTAssertEqual(timeout.operations,["enter Task name Check the render","submit Add task"])
    }
}

extension BackgroundTests {
    @MainActor func testPanelJobs() async throws {
        let board=NSPasteboard.withUniqueName()
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("queue-"+UUID().uuidString)
        let vault=ClipboardVault(directory:root,key:SymmetricKey(size:.bits256))
        let suite="onebar-jobs-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        let watcher=ClipboardWatcher(pasteboard:board,vault:vault,defaults:prefs)
        var launches=[String]()
        let ui=Coordinator(watcher:watcher,catalog:sampleCatalog,launchApp:{launches.append($0.name)})
        let panel=ui.palette
        panel.previewOrigin = .zero
        panel.panel.level=NSWindow.Level(rawValue:Int(CGWindowLevelForKey(.desktopWindow))-1)
        defer {
            ui.dismiss();board.releaseGlobally()
            prefs.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:root)
        }
        func wait(line:UInt = #line,_ done:()->Bool) async throws {
            for _ in 0..<170 {
                if done() {return}
                try await Task.sleep(nanoseconds:16_000_000)
            }
            XCTAssertTrue(done(),"queue timed out",line:line)
        }
        let search=MockApp([[blank],[filled,find],[filled,row]])
        let tasks=MockApp([[empty,button],[title,button],[item]])
        ui.readContext={_ in nil}
        ui.connect={app in
            let fixture=app.name=="Slack" ? search:tasks
            fixture.app=app
            return fixture.executor()
        }
        panel.show("search Slack for rough cut")
        panel.onAccept()
        XCTAssertTrue(panel.visible)
        XCTAssertTrue(panel.text.isEmpty)
        XCTAssertEqual(panel.last.jobCount,1)
        let queryID=try XCTUnwrap(panel.last.jobs.first?.id)
        panel.setText("add Check the render task to Todoist")
        XCTAssertEqual(panel.last.rows.first?.verb,"Review")
        panel.onAccept()
        XCTAssertTrue(panel.last.reviewing)
        XCTAssertEqual(panel.last.rows.first?.verb,"Create task")
        XCTAssertEqual(panel.last.previewText,"Check the render")
        XCTAssertTrue(tasks.operations.isEmpty)
        panel.onCancel()
        XCTAssertTrue(tasks.operations.isEmpty)
        panel.onAccept();panel.onAccept()
        XCTAssertEqual(panel.last.jobCount,2)
        XCTAssertEqual(ui.jobs.entries.last?.stage,.waiting)
        panel.setText("copyright emoji")
        try await wait {ui.jobs.entries.allSatisfy{!$0.stage.active}}
        XCTAssertEqual(panel.text,"copyright emoji")
        XCTAssertEqual(panel.last.rows.first?.glyph,"©️")
        XCTAssertEqual(tasks.operations,["enter Task name Check the render","submit Add task"])
        XCTAssertTrue(launches.isEmpty)
        panel.onJob(queryID,false)
        XCTAssertEqual(panel.last.rows.first?.title,row.label)
        XCTAssertEqual(panel.last.rows.first?.verb,"Copy")
        XCTAssertTrue(panel.last.status.contains("Search results"))
        XCTAssertEqual(panel.last.previewText,row.label)
        panel.onQueue()
        XCTAssertEqual(panel.last.rows.count,2)
        panel.onCancel()
        ui.connect={_ in throw DesktopProblem.inactive}
        panel.setText("search Writer for garden")
        panel.onAccept()
        try await wait {panel.last.status.contains("No running window")}
        XCTAssertEqual(panel.last.rows.last?.title,"Search Writer")
        XCTAssertEqual(panel.last.rows.last?.verb,"Retry")
        XCTAssertFalse(panel.last.rows.contains { $0.verb=="Open" || $0.verb=="Copy" })
        panel.onCancel()
        XCTAssertTrue(launches.isEmpty)
        let pending=MockApp([[blank],[filled,row]])
        ui.connect={_ in pending.executor()}
        panel.setText("search Slack for rough cut")
        panel.onAccept()
        ui.dismiss()
        try await wait {ui.jobs.entries.last?.stage == .ready}
        XCTAssertFalse(panel.visible)
        XCTAssertEqual(pending.operations,["enter Search rough cut"])
        panel.show("")
        XCTAssertEqual(panel.last.jobCount,4)
        XCTAssertTrue(panel.last.jobs.contains(where:{$0.detail.contains("Search results")}))
        panel.setText("google rain on film")
        XCTAssertEqual(panel.last.rows.first?.verb,"Review")
        XCTAssertFalse(panel.last.allowJev)
        panel.onAccept()
        XCTAssertTrue(panel.last.reviewing)
        XCTAssertTrue(panel.last.rows.first?.title.contains("Open results in")==true)
        XCTAssertEqual(panel.last.previewText,"rain on film")
        panel.onCancel()
        XCTAssertFalse(panel.last.reviewing)
        XCTAssertTrue(panel.visible)
        XCTAssertEqual(panel.last.jobCount,4)
        panel.onQueue()
        XCTAssertTrue(panel.last.rows.count>=4)
        panel.onDelete()
        XCTAssertEqual(ui.jobs.entries.count,3)
        XCTAssertTrue(launches.isEmpty)

        // A new query must not make the oldest running write a stop target.
        panel.setText("")
        let hold:WorkQueue.Operation={_ in
            try await Task.sleep(nanoseconds:5_000_000_000)
            return .opened
        }
        let write=try ui.jobs.enqueue(name:"Write",key:42,lane:.control,work:hold,show:{_ in})
        let read=try ui.jobs.enqueue(name:"Read",key:43,lane:.read,work:hold,show:{_ in})
        panel.setText("18% of 240")
        panel.onStop()
        XCTAssertTrue(panel.last.status.hasPrefix("Queue"))
        XCTAssertEqual(ui.jobs.entry(write)?.stage,.running)
        XCTAssertEqual(ui.jobs.entry(read)?.stage,.running)
        panel.onMove(1)
        panel.onStop()
        XCTAssertEqual(ui.jobs.entry(read)?.stage,.stopping)
        XCTAssertEqual(ui.jobs.entry(write)?.stage,.running)
        panel.onQueue()
        panel.setText("search Slack for review")
        panel.onAccept()
        let following=try XCTUnwrap(ui.jobs.entries.last)
        XCTAssertEqual(following.stage,.waiting)
        panel.onStop()
        XCTAssertEqual(following.stage,.stopped)
        XCTAssertEqual(ui.jobs.entry(write)?.stage,.running)
        ui.jobs.stop(write)
        try await wait {ui.jobs.entries.allSatisfy{!$0.stage.active}}

        let later=(1...60).map { n -> UIControl in
            var x=node("Effect \(n)",role:"AXMenuItem");x.menu="Video";x.pressed=true
            return x
        }
        let wide=MockApp([[node("Zoom")]+later])
        ui.connect={ _ in wide.executor() }
        panel.setText("list commands in Writer")
        panel.onAccept()
        try await wait {panel.last.actionFilter != nil}
        XCTAssertEqual(panel.last.rows.count,6)
        let reads=wide.reads
        panel.setText("video 56")
        XCTAssertEqual(panel.last.rows.map(\.title),["Effect 56"])
        panel.onAccept()
        XCTAssertTrue(panel.last.reviewing)
        panel.onCancel()
        XCTAssertFalse(panel.last.reviewing)
        XCTAssertEqual(panel.text,"video 56")
        panel.setText("987+654")
        XCTAssertTrue(panel.last.rows.isEmpty)
        XCTAssertFalse(panel.last.allowJev)
        panel.onCancel()
        XCTAssertEqual(panel.text,"list commands in Writer")
        XCTAssertNil(panel.last.actionFilter)
        XCTAssertEqual(wide.reads,reads)
        XCTAssertTrue(wide.operations.isEmpty)

        let display=MockApp([[blank,node("Design review",role:"AXStaticText"),node("Design meeting",role:"AXStaticText")]])
        ui.connect={_ in display.executor()}
        panel.setText("count visible mentions of design in Writer")
        panel.onAccept()
        try await wait {panel.last.rows.first?.id=="app-count"}
        XCTAssertEqual(panel.last.rows.first?.title,"2 visible matches")
        XCTAssertTrue(panel.last.rows.first?.detail.contains("Current window only")==true)
        XCTAssertTrue(display.operations.isEmpty)
        XCTAssertTrue(launches.isEmpty)
    }
}

extension BackgroundTests {
    func testAppSearchIntent() throws {
        for (q,request) in [("how many tasks are due today in Todoist",UIRequest.browse(.today)),
                            ("count upcoming tasks in Writer",.browse(.upcoming)),
                            ("count mentions of launch in Slack",.search("launch")),
                            ("how many messages about film in Messenger?",.search("film")),
                            ("how many matches for design in Rocket Notebook",.search("design"))] {
            let first=planned(q).first
            guard case .ui(_,let actual)=first?.action else {XCTAssertTrue(false,q);continue}
            XCTAssertEqual(actual,request,q)
            XCTAssertEqual(first?.searchFilter?.countOnly,true,q)
        }
        let filter=AppSearchFilter(countOnly:true)
        let messages=AppHit.visible("clip",in:view([node("Clip one",role:"AXStaticText"),
                                                      node("Clip two",role:"AXStaticText")]),resultsOnly:false)
        if case .count(let n,let scope)=filter.apply(to:.matches(messages,"Current window only")) {
            XCTAssertEqual(n,2);XCTAssertEqual(scope,"Current window only")
        } else {XCTAssertTrue(false,"Kept private rows for a count")}
        guard case .handoff=filter.apply(to:.handoff("No access",nil)) else {XCTAssertTrue(false,"Missing data counted as zero");return}
        XCTAssertFalse(planned("search Writer for count matches for project").first?.searchFilter?.countOnly==true)
        let queries:[(String,String,String)]=[
            ("search Slack for rough cut","Slack","rough cut"),
            ("find messages about the edit in Slack","Slack","edit"),
            ("search Slack for today","Slack","today"),
            ("find in Slack Project Apollo","Slack","Project Apollo"),
            ("find that thread about dailies in Slack","Slack","dailies"),
            ("what did Sam say about the launch in Slack","Slack","launch"),
            ("check what Kim said about the shoot in Messenger","Messenger","shoot"),
            ("Slack links about film","Slack","film"),
            ("my messages from Jackie in Messenger","Messenger","Jackie"),
            ("Slack: design","Slack","design"),
            ("look up notes about recruiting in Rocket Notebook","Rocket Notebook","recruiting"),
            ("show me tasks about the move in Todoist","Todoist","move"),
            ("find links in Messenger about the budget","Messenger","budget"),
            ("what was that link in Slack about the launch","Slack","launch"),
            ("what's the latest on the schedule in Slack","Slack","schedule"),
            ("where did we discuss the launch on Slack","Slack","launch"),
            ("do I have any messages about the cut in Messenger","Messenger","cut"),
            ("search for Calendar screenshots in Rocket Notebook","Rocket Notebook","Calendar screenshots"),
            ("search Messages for take 10","Messages","take 10"),
            ("search design in Slack","Slack","design"),
            ("search Writer for delete everything","Writer","delete everything"),
            ("look for tasks containing Slack in Todoist","Todoist","Slack"),
            ("Slack rough cut","Slack","rough cut"),
        ]
        for (text,name,term) in queries {
            let rows=planned(text)
            XCTAssertFalse(rows.contains{$0.action.route == .web},text)
            guard case .ui(let app,.search(let actual))=rows.first?.action else {XCTAssertTrue(false,text);continue}
            XCTAssertEqual(app.name,name,text)
            XCTAssertEqual(actual,term,text)
        }
        let views:[(String,AppCollection)]=[
            ("my tasks in Todoist",.tasks),("todos in Todoist",.tasks),("what tasks do I have in Todoist",.tasks),
            ("show overdue tasks in Todoist",.overdue),("what is overdue in Todoist",.overdue),
            ("show me today’s tasks in Todoist",.today),("what do I have due today in Todoist",.today),
            ("upcoming tasks in Rocket Notebook",.upcoming),("show my inbox in Writer",.inbox),
            ("whats happening in Slack",.activity),("what's new in Messenger",.activity),
            ("what happened in Slack today",.activity),("my mentions in Slack",.mentions),
            ("threads in Slack",.threads),("show unread messages in Messenger",.unread),
            ("Slack recent messages",.messages),("show me the last message in Slack",.messages)
        ]
        for (text,expected) in views {
            let rows=planned(text)
            XCTAssertEqual(rows.count,1,text)
            guard case .ui(let app,.browse(let actual))=rows.first?.action else {XCTAssertTrue(false,text);continue}
            XCTAssertEqual(actual,expected,text)
            XCTAssertTrue(text.folded.contains(app.name.folded),text)
            XCTAssertTrue(rows[0].isAppSearch,text)
        }
        for text in ["why did this fail in Slack","when did we decide this in Slack","how do I find the invoice in Slack"] {
            XCTAssertFalse(planned(text).contains{$0.action.route == .web},text)
        }
        let names=["Shade","Blender","DaVinci Resolve","Uninstall Resolve","Photo Editor","Canvas Studio","Adobe Photoshop"]
        let c=Catalog(apps:names.map{DesktopApp($0)},defaultBrowser:nil)
        for (text,name) in [("shade smooth in Blender","Blender"),("Blender shade smooth","Blender"),
                            ("render image in Blender","Blender"),("duplicate layer in Photoshop","Adobe Photoshop"),
                            ("add marker in Resolve","DaVinci Resolve"),("show scopes in Resolve","DaVinci Resolve"),
                            ("set an in point in Resolve","DaVinci Resolve"),("mark clip in Resolve","DaVinci Resolve"),
                            ("select all in Canvas Studio","Canvas Studio"),("toggle snapping in Photo Editor","Photo Editor")] {
            let choices=Planner(catalog:c).suggestions(text,local:LocalQuery(text,catalog:c)).sorted{$0.score>$1.score}
            guard case .ui(let target,.choose)=choices.first?.action else {XCTAssertTrue(false,text);continue}
            XCTAssertEqual(target.name,name,text)
            XCTAssertFalse(choices.contains{$0.action.route == .web},text)
        }
        let first=try XCTUnwrap(planned("what did Sam say about the launch on Slack").first)
        XCTAssertEqual(first.searchFilter?.including,"Sam")
        XCTAssertTrue(planned("links about launch in Slack").first?.searchFilter?.links==true)
        XCTAssertFalse(planned("from slack the youtube vid i copied about film").contains(where:\.isAppSearch))
        XCTAssertFalse(planned("my recovery codes for dia browser").contains(where:\.isAppSearch))
        XCTAssertEqual(planned("ask Sam on Slack if he can review the cut").first?.action.route,.message)
        XCTAssertEqual(planned("add edit the trailer task to Todoist").first?.action.route,.task)
        XCTAssertEqual(planned("search Gmail in Safari").first?.action.route,.web)
        XCTAssertEqual(planned("check twitter whats happening in world news").first?.action.route,.web)
    }

    func testWindowAndSearchScope() throws {
        func validWindows(_ handles:[String],_ focused:String?=nil,_ main:String?=nil) throws -> [String] {
            try WindowCandidate.distinct(handles,focused:focused,main:main) { $0.hasPrefix("window") }
        }
        XCTAssertEqual(try validWindows(["window1","window1"],"window1","window1"),["window1"])
        XCTAssertEqual(try validWindows(["app","window1","window2"],"window2","window1"),["window1","window2"])
        XCTAssertEqual(try validWindows([],"window1","window1"),["window1"])
        for (list,selected) in [(["app","app"],"app"),(["window1","app"],"app"),(["window1"],"group")] {
            do {_=try validWindows(list,selected);XCTAssertTrue(false,"Reject an unavailable selected window")}
            catch {XCTAssertEqual(error as? OnebarError,DesktopProblem.noWindow)}
        }
        let app=WindowCandidate(focused:false,main:false,standard:true,available:true)
        var util=app;util.standard=false
        var minimized=app;minimized.available=false
        var focus=app;focus.focused=true
        XCTAssertEqual(try WindowCandidate.select([util,app,minimized]),1)
        XCTAssertEqual(try WindowCandidate.select([app,focus]),1)
        for (windows,problem) in [([WindowCandidate](),DesktopProblem.noWindow),([app,app],DesktopProblem.ambiguousWindow),([minimized],DesktopProblem.hiddenWindow)] {
            do {_=try WindowCandidate.select(windows);XCTAssertTrue(false)}
            catch {XCTAssertEqual(error as? OnebarError,problem)}
        }
        for role in ["AXButton","AXGroup","AXLink","AXPopUpButton"] {
            var launch=node("Search Acme",role:role);launch.pressed=true
            XCTAssertEqual(view([launch]).searchLauncher,launch)
            XCTAssertNil(view([launch,launch]).searchLauncher)
            var scoped=launch;scoped.form.inList=true
            XCTAssertNil(view([scoped]).searchLauncher)
            scoped=launch;scoped.scope = .channels
            XCTAssertNil(view([scoped]).searchLauncher)
            scoped=launch;scoped.form=taskScope
            XCTAssertNil(view([scoped]).searchLauncher)
            scoped=launch;scoped.link=URL(string:"https://example.org")
            XCTAssertNil(view([scoped]).searchLauncher)
        }
        for title in ["Search in channel","Find and replace","Search passwords","Search or enter address","Search in document",
                      "Find next","Search history","Search for launch","Search suggestions","Search the web"] {
            XCTAssertNil(view([node(title)]).searchLauncher,title)
        }
        var command=node("Search…",role:"AXMenuItem");command.menu="Edit";command.pressed=true
        XCTAssertEqual(view([command]).searchMenuItem,command)
        XCTAssertNil(view([command,command]).searchMenuItem)
        for name in ["Find Next","Find and replace","Search the web","Use Selection for Find","Search and Send","Search in files"] {
            var bad=command;bad.label=name
            XCTAssertNil(view([bad]).searchMenuItem,name)
        }
        for parent in ["Services","History","Bookmarks","Help","Extensions","File › Recent"] {
            var bad=command;bad.menu=parent
            XCTAssertNil(view([bad]).searchMenuItem,parent)
        }
        var protected=command;protected.enabled=false
        XCTAssertNil(view([protected]).searchMenuItem)
        XCTAssertNil(AppHit(row,terms:[]))
    }
}

extension BackgroundTests {
    // A web-backed search with a focusable combo box, a pressable text row,
    // sibling title spans and a page of labelled groups instead of buttons.
    func testScopedSearch() async throws {
        func editor(_ term:String)->UIControl {
            var box=node("Query",role:"AXComboBox",term,in:searchScope)
            box.inSearchGroup=true
            return box
        }
        func completion(_ term:String)->UIControl {
            let suggestions=searchScope.children("AXList","Suggestions",id:"options")
            var item=node("Search for: "+term,role:"AXStaticText",in:suggestions)
            item.pressed=true;item.id="commit";item.parentID="options";item.childIndex=0
            return item
        }
        func heading(_ term:String)->[UIControl] {
            var h=node("Results for",role:"AXStaticText",in:searchScope)
            h.id="heading";h.parentID="title";h.childIndex=0
            var q=node(term,role:"AXStaticText",in:searchScope)
            q.id="word";q.parentID="title";q.childIndex=1;q.rect.origin.x=h.rect.maxX
            return [h,q]
        }
        func result(_ term:String)->[UIControl] {
            var list=node("Message results, page 1 of 5",role:"AXList",in:searchScope)
            list.id="answers"
            let group=searchScope.children(list.role,list.label,id:list.id)
            var hit=node("Sam shared the \(term) at https://example.org/board",role:"AXGroup",in:group)
            hit.id="top";hit.parentID=list.id
            var later=hit;later.id="later";later.rect = .zero
            later.label="Jules "+String(repeating:"extra ",count:80)+"\(term) feedback"
            var missing=hit;missing.id="skipped";missing.label="Password for \(term)"
            var unrelated=hit;unrelated.form.results="other";unrelated.label="Ignore \(term)"
            var hidden=hit;hidden.id="cut";hidden.label="Another \(term)";hidden.truncated=true
            var word=node(term,role:"AXStaticText",in:group)
            word.parentID=hit.id
            return heading(term)+[list,hit,later,missing,unrelated,hidden,word]
        }
        let term="rough cut"
        let focused=editor(term),submit=completion(term)
        let match=view([focused,submit])
        XCTAssertNotNil(Submission.make(.search,field:focused,text:term,in:match))
        for index in 0..<7 {
            var action=submit
            switch index {
            case 0:action.form.suggestions="other"
            case 1:action.form.suggestions=nil
            case 2:action.pressed=false
            case 3:action.label="Search for: rough cut 2"
            case 4:action.label="Ask about rough cut"
            case 5:action.label="Search for: ROUGH CUT"
            default:action.truncated=true
            }
            XCTAssertNil(Submission.make(.search,field:focused,text:term,in:view([focused,action])))
        }
        XCTAssertNil(Submission.make(.search,field:focused,text:term,in:view([focused,submit,submit])))
        let data=result(term)
        XCTAssertEqual(view(data).resultScope(for:term),"answers")
        XCTAssertNil(view(data).resultScope(for:"rough"))
        for index in 0..<8 {
            var wrong=data
            switch index {
            case 0:wrong[0].parentID="stale"
            case 1:wrong[1].childIndex=2
            case 2:wrong[1].truncated=true
            case 3:wrong[1].rect.origin.y+=40
            case 4:wrong[1].label="rough cut 2"
            case 5:wrong[2].form.search="another"
            case 6:wrong[2].label="Results for someone else"
            default:wrong[2].rect = .zero
            }
            XCTAssertNil(view(wrong).resultScope(for:term),"case \(index)")
        }
        let mock=MockApp([[node("Search Workspace")],[editor("")],[focused,submit],data])
        let outcome=try await mock.executor().run(.search(term))
        guard case .matches(let hits,let status)=outcome else {XCTAssertTrue(false,"no scoped results");return}
        XCTAssertEqual(status,"Search results · Unseen App")
        XCTAssertEqual(hits.count,2)
        XCTAssertTrue(hits[1].text.count>480)
        XCTAssertEqual(mock.operations,["press Search Workspace","enter Query rough cut","submit Search for: rough cut"])
        if case .matches(let links,_)=AppSearchFilter(including:"Sam",links:true).apply(to:outcome) {
            XCTAssertEqual(links.map{$0.copyLink?.absoluteString},["https://example.org/board"])
        } else {XCTAssertTrue(false)}
        if case .matches(let hits,_)=AppSearchFilter(including:"Sammy").apply(to:outcome) {
            XCTAssertTrue(hits.isEmpty)
        } else {XCTAssertTrue(false)}
        let same=MockApp([data])
        guard case .matches=try await same.executor().run(.search(term)) else {XCTAssertTrue(false);return}
        XCTAssertTrue(same.operations.isEmpty)
        let none=heading("absent")+[node("Nothing turned up",role:"AXStaticText",in:searchScope)]
        XCTAssertTrue(view(none).reportsNoResults(for:"absent"))
        XCTAssertFalse(view(none).reportsNoResults(for:"another"))
        XCTAssertFalse(view([none[2]]).reportsNoResults(for:"absent"))
        let next=MockApp([[node("Search: rough cut")]+data,[focused,submit],[editor("absent"),completion("absent")],none])
        guard case .matches(let rows,let notice)=try await next.executor().run(.search("absent")) else {XCTAssertTrue(false);return}
        XCTAssertTrue(rows.isEmpty);XCTAssertTrue(notice.contains("No matches"))
        XCTAssertEqual(next.operations,["press Search: rough cut","refine rough cut to absent","submit Search for: absent"])
        let occupied=MockApp([[focused,submit]])
        _=try await occupied.executor().run(.search("different"))
        XCTAssertTrue(occupied.operations.isEmpty)
        let abandoned=MockApp([[node("Search: rough cut")]+data,[editor("draft"),completion("draft")]])
        _=try await abandoned.executor().run(.search("other"))
        XCTAssertEqual(abandoned.operations,["press Search: rough cut"])
        var menu=node("Find…",role:"AXMenuItem");menu.pressed=true;menu.menu="Edit"
        let permitted=MockApp([[menu],[blank],[filled,row]])
        permitted.canUseSearchMenu=true
        guard case .matches=try await permitted.executor().run(.search(term)) else {XCTAssertTrue(false);return}
        XCTAssertEqual(permitted.operations,["press Find…","enter Search rough cut"])
        let background=MockApp([[menu]])
        _=try await background.executor().run(.search(term))
        XCTAssertTrue(background.operations.isEmpty)
    }

    func testCollections() async throws {
        func list(_ title:String)->[UIControl] {
            var container=node(title,role:"AXList")
            container.id="list"
            var row=node("Choose a soundtrack",role:"AXCheckBox",in:FormScope(collection:"list"))
            row.parentID=container.id;row.id="1"
            var draft=row;draft.id="2";draft.editable=true;draft.label="Draft"
            var other=row;other.id="3";other.parentID="elsewhere";other.label="Wrong list"
            var secret=row;secret.id="4";secret.label="Password"
            return [container,row,draft,other,secret]
        }
        let rail=FormScope().children("AXToolbar","Views",id:"rail")
        let tab=node("Today",in:rail)
        let add=node("Add task")
        let task=MockApp([[add,tab],list("Today")])
        guard case .matches(let rows,_)=try await task.executor().run(.browse(.today)) else {XCTAssertTrue(false);return}
        XCTAssertEqual(rows.map(\.text),["Choose a soundtrack"])
        XCTAssertEqual(task.operations,["press Today"])
        let ready=MockApp([list("Tasks due today")])
        _=try await ready.executor().run(.browse(.today))
        XCTAssertTrue(ready.operations.isEmpty)
        let stale=MockApp([[add,tab]])
        stale.interrupt={s,_,count in if count>1 {s.controls[1].rect.origin.x+=3}}
        do {_=try await stale.executor().run(.browse(.today));XCTAssertTrue(false)}
        catch {XCTAssertEqual(error as? OnebarError,DesktopProblem.stale)}
        XCTAssertTrue(stale.operations.isEmpty)
        var url=tab;url.link=URL(string:"https://example.org")
        var disabled=tab;disabled.enabled=false
        for state in [[tab],[tab,tab,add],[node("Today"),add],[url,add],[disabled,add],[tab,add,empty],
                      [node("Mark read",in:rail),add],[node("Today",role:"AXCheckBox",in:rail),add]] {
            let unsafe=MockApp([state])
            guard case .handoff=try await unsafe.executor().run(.browse(.today)) else {XCTAssertTrue(false);continue}
            XCTAssertTrue(unsafe.operations.isEmpty)
        }
        for view in AppCollection.allCases where !view.taskView {
            let blocked=MockApp([[node(view.rawValue,in:rail),add]])
            guard case .handoff=try await blocked.executor().run(.browse(view)) else {XCTAssertTrue(false);continue}
            XCTAssertTrue(blocked.operations.isEmpty)
            let already=MockApp([list(view.rawValue)])
            guard case .matches(let found,_)=try await already.executor().run(.browse(view)) else {XCTAssertTrue(false);continue}
            XCTAssertEqual(found.count,1)
            XCTAssertTrue(already.operations.isEmpty)
        }
    }
}

extension BackgroundTests {
    func testNamedShortcuts() async throws {
        let expected=try XCTUnwrap(MenuEquivalent(key:"D",modifiers:1))
        for spelling in ["shift command d","cmd + shift + D","⇧⌘D","⌘⇧D","Command+Shift+D","cmd shift d"] {
            XCTAssertEqual(MenuEquivalent(spelling),expected,spelling)
            for text in ["\(spelling) in Writer","Writer \(spelling)","press \(spelling) in Writer"] {
                let rows=planned(text)
                XCTAssertEqual(rows.count,1,text)
                XCTAssertTrue(rows.first?.usesKeyEquivalent==true,text)
                XCTAssertEqual(rows.first?.row.title,"Find ⇧⌘D in Writer",text)
                XCTAssertFalse(rows.contains{$0.action.route == .web},text)
            }
        }
        for (raw,key) in [("⌘z","⌘Z"),("cmd+opt+3","⌥⌘3"),("control option command p","⌃⌥⌘P"),("⌥⇧⌃⌘M","⌃⌥⇧⌘M")] {
            XCTAssertEqual(MenuEquivalent(raw)?.display,key,raw)
        }
        for malformed in ["shift z","control x","D","cmd enter","shift shift cmd d","cmd + z + d","cmd+cmd+d",
                          "cmd++z","press ⌘X","⌘d then ⌘z","cmd + tab","⌘⏎","⌘↓","cmd + k; cmd + o","⌘日"] {
            XCTAssertNil(MenuEquivalent(malformed),malformed)
        }
        for mods in [-1,8,9,15,32] {XCTAssertNil(MenuEquivalent(key:"D",modifiers:mods))}
        var leaf=node("Bring to Front",role:"AXMenuItem");leaf.menu="Layer › Arrange";leaf.pressed=true
        leaf.shortcut=expected
        XCTAssertEqual(view([leaf]).menuItem(expected),leaf)
        var partial=view([leaf]);partial.incompleteMenu=true
        XCTAssertNil(partial.menuItem(expected))
        for (title,menu) in [("Send","File"),("Delete Layer","Edit"),("Run","Script"),("Open","File › Recent"),
                             ("Share","File"),("Save","File"),("Sign Out","User"),("Resize","Services"),
                             ("Choose","History"),("Print","Macros"),("Preview","Shortcuts")] {
            var item=leaf;item.label=title;item.menu=menu
            XCTAssertNil(view([item]).menuItem(expected),title)
        }
        var dupe=leaf;dupe.id="other";dupe.label="Arrange windows"
        XCTAssertNil(view([leaf,dupe]).menuItem(expected))
        let initial=MockApp([[leaf],[node("Done")]])
        let executor=initial.executor()
        guard case .choose(let options,_)=try await executor.run(.choose("cmd shift d")),let command=options.first else {
            XCTAssertTrue(false,"Shortcut not matched");return
        }
        XCTAssertTrue(initial.operations.isEmpty)
        XCTAssertTrue(command.matchedKey)
        XCTAssertEqual(command.label,"Bring to Front")
        _=try await executor.pick(command)
        XCTAssertEqual(initial.operations,["press Bring to Front"])
        for i in 0..<8 {
            var wrong=leaf
            switch i {
            case 0:wrong.shortcut=MenuEquivalent(key:"D",modifiers:2)
            case 1:wrong.shortcut=nil
            case 2:wrong.menu="Window"
            case 3:wrong.label="Different menu action"
            case 4:wrong.submenu=true
            case 5:wrong.enabled=false
            case 6:wrong.pressed=false
            default:break
            }
            let stale=MockApp([i==7 ? [wrong,dupe] : [wrong]])
            do {_=try await stale.executor().pick(command);XCTAssertTrue(false,"changed shortcut")}
            catch {XCTAssertEqual(error as? OnebarError,DesktopProblem.stale)}
            XCTAssertTrue(stale.operations.isEmpty)
        }
        let missing=MockApp([[leaf]])
        guard case .handoff=try await missing.executor().run(.choose("cmd k")) else {XCTAssertTrue(false);return}
        XCTAssertTrue(missing.operations.isEmpty)
    }
}

extension BackgroundTests {
    func testNavigationLauncher() throws {
        let landmark=FormScope().children("AXGroup","Explore",id:"nav",subrole:"AXLandmarkNavigation")
        XCTAssertTrue(landmark.navigation)
        let list=node("shortcuts",role:"AXList",in:landmark)
        let cells=landmark.children(list.role,list.label,id:list.id,subrole:"AXContentList")
        XCTAssertTrue(cells.navigation)
        XCTAssertTrue(cells.inList)
        var item=node("Search",role:"AXGroup",in:cells)
        item.pressed=true;item.id="wrapper";item.parentID=list.id
        let inner=cells.children(item.role,item.label,id:item.id)
        let search=node("Search",in:inner)
        XCTAssertEqual(view([list,item,search]).searchLauncher,item)
        XCTAssertNil(view([list,item]).searchLauncher)
        XCTAssertNil(view([list,item,search,search]).searchLauncher)
        XCTAssertNil(view([list,item,search,node("Delete",in:inner)]).searchLauncher)
        XCTAssertNil(view([list,item,search,node("Text",role:"AXTextField",in:inner)]).searchLauncher)
        var off=search;off.enabled=false
        XCTAssertNil(view([list,item,off]).searchLauncher)
        var unscoped=item;unscoped.form.navigation=false
        XCTAssertNil(view([list,unscoped,search]).searchLauncher)
        var unknown=item;unknown.parentID="body"
        XCTAssertNil(view([list,unknown,search]).searchLauncher)
        var other=search;other.rect.origin.x+=50
        XCTAssertNil(view([list,item,other]).searchLauncher)
        XCTAssertFalse(cells.children("AXList","Records",id:"nested").navigation)
        XCTAssertFalse(cells.children("AXRow","Content",id:"r").navigation)
        XCTAssertFalse(landmark.children("AXGroup","",id:"body",subrole:"AXLandmarkMain").navigation)
        let add=node("Add task",in:landmark)
        var section=node("Add task");section.id="section"
        let child=node("Add task",in:cells)
        XCTAssertEqual(view([child,section,add]).taskLauncher,add)
        XCTAssertNil(view([add,add,section]).taskLauncher)
        XCTAssertNil(view([child]).taskLauncher)
        XCTAssertNil(view([add,node("Task name",role:"AXTextArea",in:taskScope)]).taskLauncher)
    }

    func testLinkedDialog() async throws {
        let dialog=FormScope().children("AXGroup","",id:"modal",subrole:"AXApplicationDialog")
        let list=node("Search results",role:"AXList",in:dialog)
        let data=dialog.children(list.role,list.label,id:list.id)
        var field=node("Search or enter a command",role:"AXComboBox",in:dialog)
        field.linkedList=list.id;field.focused=false
        let base=[field,list]
        let start=view(base)
        XCTAssertEqual(start.linkedFilter(value:""),field)
        XCTAssertFalse(field.isSearchInput)
        XCTAssertNil(Submission.make(.search,field:field,text:"hello",in:start))
        var plain=field;plain.form=FormScope()
        XCTAssertNil(view([plain,list]).linkedFilter(value:""))
        plain=field;plain.linkedList="wrong"
        XCTAssertNil(view([plain,list]).linkedFilter(value:""))
        plain=field;plain.label="Search or enter address"
        XCTAssertNil(view([plain,list]).linkedFilter(value:""))
        plain=field;plain.value="keep";plain.placeholder="keep"
        XCTAssertNil(view([plain,list]).linkedFilter(value:""))
        var absent=list;absent.form.dialog="other"
        XCTAssertNil(view([field,absent]).linkedFilter(value:""))
        XCTAssertNil(view([field,list,field]).linkedFilter(value:""))
        absent=list;absent.rect = .zero
        XCTAssertNil(view([field,absent]).linkedFilter(value:""))
        func group(_ title:String,_ row:String) -> [UIControl] {
            var section=node(title,role:"AXGroup",in:data)
            section.parentID=list.id
            let entry=data.children("AXGroup",title,id:section.id,subrole:"AXApplicationGroup")
            var row=node(row,role:"AXStaticText",in:entry)
            row.parentID=section.id;row.pressed=true
            return [section,row]
        }
        var typed=field;typed.value="film"
        let navigation=group("Navigation","Go to film")
        let files=group("Documents","Film schedule")
        let commands=group("Add","Add film")
        let actions=group("Commands","Open film")
        let results=[typed,list]+navigation+files+commands+actions+group("Tasks","Film review")+group("Recent searches","film")
        let mock=MockApp([base,results])
        guard case .matches(let rows,_)=try await mock.executor().run(.search("film")) else {
            return XCTAssertTrue(false,"Expected matches in linked result groups")
        }
        XCTAssertEqual(rows.map(\.text),["Film schedule","Film review"])
        XCTAssertEqual(mock.operations,["enter Search or enter a command film","restore empty"])
        // Results can change on the last poll while the field stays the same.
        // A single snapshot of a partial list is not a verified result.
        let changing=MockApp([base,results])
        changing.interrupt={ state,index,reads in
            if index==1,let row=state.controls.firstIndex(where:{$0.label=="Film schedule"}) {
                state.controls[row].label="Film schedule \(reads)"
            }
        }
        guard case .handoff=try await changing.executor().run(.search("film")) else {
            return XCTAssertTrue(false,"Changing rows need a second identical read")
        }
        XCTAssertEqual(changing.operations,["enter Search or enter a command film","restore empty"])
        let stale=MockApp([base,results])
        stale.interrupt={ state,index,reads in
            if index==1 && reads>=2 {state.controls[0].value="user edit"}
        }
        do {_=try await stale.executor().run(.search("film"));XCTAssertTrue(false,"Preserve a simultaneous edit")}
        catch {XCTAssertEqual(error as? OnebarError,DesktopProblem.stale)}
        XCTAssertEqual(stale.operations,["enter Search or enter a command film"])
        let occupied=MockApp([[typed,list]])
        _=try await occupied.executor().run(.search("project"))
        XCTAssertTrue(occupied.operations.isEmpty)
        for word in ["run script","delete files","send message","launch: item","//open","film; do something"] {
            let test=MockApp([base])
            _=try? await test.executor().run(.search(word))
            XCTAssertTrue(test.operations.isEmpty,word)
        }
    }
}

extension BackgroundTests {
    func testCreateAfterSearch() async throws {
        let dialog=FormScope().children("AXGroup","",id:"d",subrole:"AXApplicationDialog")
        let list=node("Search results",role:"AXList",in:dialog)
        let inside=dialog.children(list.role,list.label,id:list.id)
        var field=node("Search or type a command",role:"AXComboBox",in:dialog)
        field.linkedList=list.id
        var group=node("Add",role:"AXGroup",in:inside);group.parentID=list.id
        var action=node("Add task Q",role:"AXStaticText",in:inside.children(group.role,group.label,id:group.id))
        action.parentID=group.id;action.pressed=true
        var caption=node("Add task",role:"AXStaticText",in:action.form.children(action.role,action.label,id:action.id))
        caption.parentID="wrapper"
        let base=[field,list,group,action,caption]
        XCTAssertEqual(view(base).newTaskOption(filter:""),action)
        XCTAssertNil(view(base+[action]).newTaskOption(filter:""))
        for index in 0..<9 {
            var invalid=base
            switch index {
            case 0:invalid[3].label="Add task and invite"
            case 1:invalid[3].link=URL(string:"https://example.org")
            case 2:invalid[3].enabled=false
            case 3:invalid[2].label="Tasks"
            case 4:invalid[4].label="Other"
            case 5:invalid[0].value="user input"
            case 6:invalid[4].form.optionOwner="other"
            case 7:invalid[3].form.dialog="unrelated"
            default:invalid[3].truncated=true
            }
            XCTAssertNil(view(invalid).newTaskOption(filter:""))
        }
        let form=FormScope().children("AXGroup","Quick Add",id:"new",subrole:"AXApplicationDialog")
        XCTAssertEqual(form.task,"new")
        let name=node("Task name",role:"AXTextArea","Task name\n",in:form)
        var filled=name;filled.value="Check the render\n"
        let save=node("Add task",in:form)
        let mock=MockApp([base,[name],[filled,save],[item]])
        guard case .prepared=try await mock.executor().run(taskRequest,confirmedTask:true) else {return XCTAssertTrue(false)}
        XCTAssertEqual(mock.operations,["press Add task Q","enter Task name Check the render","submit Add task"])
        var collapsed=base,filtered=base
        collapsed[3].rect.size.height=1
        filtered[0].value="add task"
        let clipped=MockApp([collapsed,filtered,[name],[filled,save],[item]])
        guard case .prepared=try await clipped.executor().run(taskRequest,confirmedTask:true) else {return XCTAssertTrue(false)}
        XCTAssertEqual(clipped.operations,["enter Search or type a command add task","press Add task Q",
                                           "enter Task name Check the render","submit Add task"])
        let switched=MockApp([collapsed,filtered])
        switched.interrupt={state,i,n in if i==1 && n>=2 {state.controls[0].value="my query"}}
        do {_=try await switched.executor().run(taskRequest,confirmedTask:true);XCTAssertTrue(false)}
        catch {XCTAssertEqual(error as? OnebarError,DesktopProblem.stale)}
        XCTAssertEqual(switched.operations,["enter Search or type a command add task"])
        let search=MockApp([base,filtered])
        _=try await search.executor().run(.search("add task"))
        XCTAssertEqual(search.operations,["enter Search or type a command add task","restore empty"])
    }
}
