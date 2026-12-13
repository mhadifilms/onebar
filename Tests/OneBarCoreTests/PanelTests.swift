#if !ONEBAR_PORTABLE_TESTS
import XCTest
#endif
import AppKit
import CryptoKit
@testable import onebar

@MainActor private final class TestCalendar: EventSaving {
    var events = [Meeting]()
    func save(_ meeting:Meeting) async throws -> String {
        events.append(meeting)
        return "Added to Calendar · " + meeting.summary
    }
}

final class PanelTests:XCTestCase {
    @MainActor func testPrivateDefaults() async throws {
        let suite = "onebar-defaults-"+UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        let board = NSPasteboard.withUniqueName()
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            prefs.removePersistentDomain(forName:suite)
            board.releaseGlobally()
            try? FileManager.default.removeItem(at:path)
        }
        AppDefaults.register(in:prefs)
        XCTAssertTrue(prefs.bool(forKey:Jev.enabledKey))
        XCTAssertTrue(prefs.bool(forKey:"automaticContents"))
        let vault = ClipboardVault(directory:path,key:SymmetricKey(size:.bits256))
        var read = false
        let watcher = ClipboardWatcher(pasteboard:board,vault:vault,defaults:prefs,sourceName:{ read=true; return "Example" })
        XCTAssertFalse(watcher.paused)
        watcher.enteringKey=true
        board.setString("Temporary pasted key",forType:.string)
        watcher.tick(manual:true)
        watcher.enteringKey=false
        watcher.tick()
        XCTAssertFalse(read,"pasting into the Jev key sheet must not record it")
        watcher.paused = true
        XCTAssertTrue(watcher.paused)
        board.setString("Unrecorded",forType:.string)
        watcher.tick(manual:true)
        XCTAssertFalse(read)
        let ui = Coordinator(watcher:watcher,catalog:sampleCatalog)
        ui.palette.previewOrigin = .zero
        ui.palette.panel.level = NSWindow.Level(rawValue:Int(CGWindowLevelForKey(.desktopWindow))-1)
        defer {ui.dismiss()}
        var settings = false
        ui.settings = {settings=true}
        ui.palette.show("clipboard ")
        XCTAssertEqual(ui.palette.last.rows.first?.id,"historySettings")
        ui.palette.onAccept()
        for _ in 0..<100 where !settings { try await Task.sleep(nanoseconds:10_000_000) }
        XCTAssertTrue(settings)
        prefs.set(false,forKey:Jev.enabledKey)
        prefs.set(false,forKey:"automaticContents")
        AppDefaults.register(in:prefs)
        XCTAssertTrue(watcher.paused)
        XCTAssertFalse(prefs.bool(forKey:Jev.enabledKey))
        XCTAssertFalse(prefs.bool(forKey:"automaticContents"))
    }

    @MainActor func testSearchToClipboard() async throws {
        let board = NSPasteboard.withUniqueName()
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let vault = ClipboardVault(directory:path,key:SymmetricKey(size:.bits256))
        let suite = "onebar-panel-test-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        let watcher = ClipboardWatcher(pasteboard:board,vault:vault,defaults:prefs)
        watcher.paused = false
        let calendar = TestCalendar()
        var launches = [DesktopApp]()
        let ui = Coordinator(watcher:watcher,catalog:sampleCatalog,events:calendar,launchApp:{ launches.append($0) })
        let palette = ui.palette
        palette.previewOrigin=NSPoint(x:0,y:0)
        palette.panel.level=NSWindow.Level(rawValue:Int(CGWindowLevelForKey(.desktopWindow))-1)
        defer {
            ui.dismiss()
            board.releaseGlobally()
            prefs.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:path)
        }
        func waitFor(line:UInt = #line,_ condition:()->Bool) async throws {
            for _ in 0..<80 {
                if condition() {return}
                try await Task.sleep(nanoseconds:25_000_000)
            }
            XCTAssertTrue(condition(),"Timed out waiting for updated panel state",line:line)
        }
        let text="Nova 4.1 is crazy"
        let yt="https://youtu.be/onebar-qa"
        try await vault.insert(Clip(text,source:"Test Editor"))
        try await vault.insert(Clip("We copied this Slack link before lunch",source:"Browser"))
        try await vault.insert(Clip(yt,kind:.link,source:"Slack",context:"A short film"))
        try await vault.insert(Clip("https://youtu.be/another-video",kind:.link,source:"Messenger",context:"A short film"))
        try await vault.insert(Clip("",kind:.image,source:"Preview",date:Date().addingTimeInterval(-82*86400),context:"reference frames"))
        palette.show("nova 4.1 is crazy")
        try await waitFor {palette.last.rows.first?.title == text}
        XCTAssertTrue(palette.last.rows.first?.detail.contains("Test Editor") == true)
        palette.onAccept()
        try await waitFor {!palette.visible && board.string(forType:.string) == text}
        XCTAssertEqual(board.string(forType:.string),text)
        palette.show("from slack the youtube vid i copied that was about film")
        try await waitFor {palette.last.rows.first?.title == "A short film"}
        XCTAssertTrue(palette.last.rows.first?.detail.contains("Slack") == true)
        palette.onAccept()
        try await waitFor {!palette.visible && board.string(forType:.string) == yt}
        XCTAssertEqual(board.string(forType:.string),yt)
        palette.show("youtube link from Slack")
        try await waitFor {palette.last.rows.first?.title == "A short film"}
        XCTAssertTrue(palette.last.rows.first?.detail.contains("Slack") == true)
        XCTAssertFalse(palette.last.allowJev)
        palette.onAccept()
        try await waitFor {!palette.visible && board.string(forType:.string) == yt}
        palette.show("reference frames i copied some months back")
        try await waitFor {palette.last.rows.first?.title == "reference frames"}
        XCTAssertTrue(palette.last.rows.first?.detail.contains("Preview") == true)
        palette.setText("cipyright emoji")
        try await waitFor {palette.last.rows.first?.glyph == "©️"}
        palette.onAccept()
        XCTAssertEqual(board.string(forType:.string),"©️")
        // Exercise the merged, displayed results, including cases where a
        // different app or a previous query could interfere with the result.
        try await vault.insert(Clip("joy emoji",source:"Test Editor"))
        palette.show("")
        var panelMatches = 0
        let symbols = SearchCorpus.cases(SearchCorpus.emoji)
        for (input,expected) in symbols {
            palette.setText(input)
            for _ in 0..<150 where palette.last.rows.isEmpty && !palette.last.status.contains("Try another") {
                try await Task.sleep(nanoseconds:2_000_000)
            }
            let state = palette.last
            let glyph = state.rows.first?.glyph
            let matches = expected[0] == "-" ? state.rows.isEmpty && state.status.contains("Try another")
                : glyph != nil && (expected[0] == "*" || expected.contains(glyph!)) && state.rows.first?.verb == "Copy"
            if matches {panelMatches += 1}
            XCTAssertTrue(matches,"Panel [\(input)] expected \(expected), got \(glyph ?? state.rows.first?.title ?? "nothing")")
        }
        print("Panel emoji: \(panelMatches)/\(symbols.count) first results")
        palette.setText("joy emoji")
        try await waitFor {palette.last.rows.first?.glyph == "😂"}
        XCTAssertFalse(palette.last.rows.contains { ["🕹️","👦","🇯🇴"].contains($0.glyph ?? "") })
        XCTAssertFalse(palette.last.allowJev)
        palette.setText("joystick emoji")
        palette.setText("boy emoji")
        palette.setText("joy emoji")
        palette.onAccept() // No wait or yield between typing and Return.
        try await waitFor {!palette.visible && board.string(forType:.string) == "😂"}
        XCTAssertEqual(board.string(forType:.string),"😂")
        palette.show("calendar")
        XCTAssertEqual(palette.last.rows.first?.title,"Calendar")
        palette.setText("calendar emoji")
        try await waitFor {palette.last.rows.first?.glyph == "📅"}
        palette.setText("ask Writer to suggest an emoji")
        try await Task.sleep(nanoseconds:50_000_000)
        XCTAssertEqual(palette.last.rows.first?.title,"Ask Writer")
        XCTAssertFalse(palette.last.rows.contains {$0.glyph != nil})
        palette.onCancel()
        let now = Date()
        for i in 0..<13 {
            try await vault.insert(Clip("Copy number \(i)",source:"Zinnia",date:now.addingTimeInterval(-Double(i))))
        }
        palette.show("clipboard from zinnia")
        try await waitFor {palette.last.footer.hasPrefix("1 of 13 ")}
        let height = palette.panel.frame.height
        XCTAssertEqual(palette.last.rows.count,6)
        func current() -> String {
            let state = palette.last
            return state.rows.indices.contains(state.selected) ? state.rows[state.selected].title : ""
        }
        XCTAssertEqual(current(),"Copy number 0")
        palette.onMove(-1)
        XCTAssertEqual(current(),"Copy number 12")
        XCTAssertEqual(palette.last.selected,5)
        palette.onBrowse(1)
        XCTAssertEqual(current(),"Copy number 12","scroll should stop at the end")
        palette.onMove(1)
        XCTAssertEqual(current(),"Copy number 0","arrow should wrap")
        for _ in 0..<7 {palette.onMove(1)}
        XCTAssertEqual(current(),"Copy number 7")
        XCTAssertEqual(palette.panel.frame.height,height)
        XCTAssertEqual(palette.last.rows.first?.title,"Copy number 2")
        palette.onBrowse(-12)
        XCTAssertEqual(current(),"Copy number 0")
        palette.onBrowse(6)
        XCTAssertEqual(current(),"Copy number 6")
        XCTAssertTrue(palette.last.footer.hasPrefix("7 of 13 "))
        palette.onPick(9)
        XCTAssertTrue(palette.visible,"ignore stale click")
        palette.onPick(2)
        try await waitFor {!palette.visible && board.string(forType:.string) == "Copy number 8"}
        XCTAssertEqual(board.string(forType:.string),"Copy number 8")
        palette.show("emoji flag")
        try await waitFor {palette.last.footer.hasPrefix("1 of 48 ")}
        let initialGlyph = palette.last.rows.first?.glyph
        palette.onBrowse(6)
        let glyph = try XCTUnwrap(palette.last.rows.first?.glyph)
        XCTAssertFalse(glyph == initialGlyph)
        palette.onAccept()
        XCTAssertEqual(board.string(forType:.string),glyph)
        var reads = [String]()
        let person = UIControl(id:"p",role:"AXRow",label:"Tansy (away)",rect:CGRect(x:10,y:150,width:150,height:26),scope:.people)
        let channel = UIControl(id:"c",role:"AXRow",label:"film-room (private, last message preview)",rect:CGRect(x:10,y:100,width:150,height:26),scope:.section)
        let irrelevant = UIControl(id:"other",role:"AXButton",label:"Tansy profile")
        ui.readContext = { app in
            reads.append(app.name)
            return UISnapshot(window:"test",pid:123,token:"fixture",frame:CGRect(x:0,y:0,width:700,height:500),
                              controls:[person,channel,irrelevant,UIControl(id:"new",role:"AXButton",label:"New message",rect:CGRect(x:8,y:8,width:160,height:32),pressed:true)],label:"test app")
        }
        palette.show("ask tansy on slack where the")
        XCTAssertEqual(palette.last.rows.first?.title,"Message Tansy in Slack")
        XCTAssertEqual(palette.last.rows.first?.detail,"where the")
        XCTAssertFalse(palette.last.allowJev)
        XCTAssertTrue(palette.last.footer.contains("check the recipient"))
        try await waitFor {palette.last.footer.contains("Person in Slack")}
        XCTAssertEqual(reads,["Slack"])
        XCTAssertEqual(palette.last.rows.count,1)
        XCTAssertEqual(palette.last.rows.first?.verb,"Review")
        palette.onAccept()
        XCTAssertTrue(palette.last.reviewing)
        XCTAssertEqual(palette.last.rows.first?.verb,"Fill draft")
        palette.onCancel()
        palette.setText("ask tan on Messenger where the")
        try await waitFor {palette.last.rows.first?.title == "Message Tansy in Messenger"}
        XCTAssertTrue(palette.last.canComplete)
        palette.onComplete()
        XCTAssertEqual(palette.text,"ask Tansy on Messenger where the")
        XCTAssertEqual(palette.last.rows.first?.detail,"where the")
        XCTAssertEqual(palette.last.rows.first?.title,"Message Tansy in Messenger")
        palette.setText("Slack #fi")
        try await waitFor {palette.last.rows.first?.title == "#film-room"}
        XCTAssertEqual(palette.last.rows.first?.detail,"Channel · Slack")
        XCTAssertFalse(palette.last.rows.contains(where:{$0.title.contains("preview") || $0.detail.contains("preview")}))
        palette.onComplete()
        XCTAssertEqual(palette.text,"msg #film-room on Slack ")
        palette.setText(palette.text + "test")
        XCTAssertEqual(palette.last.rows.first?.detail,"test")
        palette.onAccept()
        XCTAssertTrue(palette.last.reviewing)
        XCTAssertEqual(palette.last.rows.first?.title,"Message #film-room in Slack")
        palette.onCancel()
        palette.setText("Slack @")
        try await waitFor {palette.last.rows.first?.title=="Tansy"}
        XCTAssertFalse(palette.last.rows.contains { $0.title.contains("film-room") })
        palette.setText("Slack tan")
        try await waitFor {palette.last.rows.first?.title=="Tansy"}
        palette.setText("Slack alex")
        try await waitFor {palette.last.rows.first?.title=="Find Alex in Slack"}
        XCTAssertEqual(palette.last.rows.first?.detail,"Look up a person")
        palette.setText("Slack #")
        try await waitFor {palette.last.rows.first?.title=="#film-room"}
        XCTAssertEqual(palette.last.rows.count,1)
        XCTAssertTrue(launches.isEmpty)
        palette.setText("msg morgan on slack asking when shes in office")
        XCTAssertEqual(palette.last.rows.first?.verb,"Review")
        palette.onAccept()
        XCTAssertTrue(palette.last.reviewing)
        XCTAssertEqual(palette.last.rows.first?.detail,"when are you in office?")
        palette.onCancel()
        XCTAssertFalse(palette.last.reviewing)
        palette.setText("update my calendar to srtup a meeting with jordan tmr 10am pst half hr no need for invite")
        palette.onAccept()
        XCTAssertTrue(palette.last.reviewing)
        XCTAssertTrue(palette.last.rows.first?.detail.contains("No guests") == true)
        XCTAssertTrue(calendar.events.isEmpty)
        palette.onCancel()
        XCTAssertTrue(calendar.events.isEmpty)
        palette.onAccept()
        XCTAssertTrue(palette.last.reviewing)
        palette.onAccept()
        try await waitFor { palette.last.status.hasPrefix("Added to Calendar") }
        XCTAssertEqual(calendar.events.count,1)
        let event=try XCTUnwrap(calendar.events.first)
        XCTAssertEqual(event.title,"Meeting with Jordan")
        XCTAssertEqual(event.zone.identifier,"America/Los_Angeles")
        XCTAssertEqual(event.durationMinutes,30)
        var gregorian=Calendar(identifier:.gregorian)
        gregorian.timeZone=event.zone
        XCTAssertEqual(gregorian.component(.hour,from:event.start),10)
        XCTAssertEqual(gregorian.component(.minute,from:event.start),0)
        XCTAssertTrue(gregorian.isDateInTomorrow(event.start))
        palette.onAccept()
        XCTAssertEqual(calendar.events.count,1,"success state cannot submit a second event")
        palette.onCancel()
        XCTAssertFalse(palette.visible)
        palette.show("")
        palette.setText("sla")
        try await Task.sleep(nanoseconds:180_000_000)
        XCTAssertEqual(palette.last.rows.first?.title,"Slack")
        palette.onComplete()
        XCTAssertEqual(palette.text,"Slack ")
        try await Task.sleep(nanoseconds:180_000_000)
        XCTAssertEqual(palette.last.rows.first?.title,"Slack")
        palette.setText("Downloads")
        XCTAssertEqual(palette.last.rows.first?.title,"Downloads")
        XCTAssertTrue(palette.last.canComplete)
        palette.onComplete()
        XCTAssertTrue(palette.text.hasSuffix("/Downloads/"))
        XCTAssertFalse(palette.last.allowJev)
        palette.setText("Safari ")
        XCTAssertTrue(palette.last.rows.contains { $0.detail.contains("youtube.com") })
        try await vault.insert(Clip("parsec",source:"Test Editor"))
        palette.setText("par")
        XCTAssertEqual(palette.last.rows.first?.title,"Parsec")
        try await Task.sleep(nanoseconds:130_000_000)
        palette.setText("parse")
        palette.setText("parsec")
        XCTAssertEqual(palette.last.rows.first?.application?.path,"/Applications/Parsec.app")
        try await Task.sleep(nanoseconds:375_000_000)
        XCTAssertEqual(palette.last.rows.map(\.title),["Parsec"])
        XCTAssertEqual(palette.last.selected,0)
        palette.onComplete()
        XCTAssertEqual(palette.text,"Parsec ")
        XCTAssertTrue(palette.last.rows.count > 1)
        palette.setText("clipboard parsec")
        try await waitFor { palette.last.rows.first?.id.hasPrefix("clip:") == true }
        XCTAssertEqual(palette.last.rows.first?.title,"parsec")
        palette.setText("parsec")
        palette.onAccept()
        try await waitFor { launches.count == 1 && !palette.visible }
        XCTAssertEqual(launches.map(\.url.path),["/Applications/Parsec.app"])
        palette.show("")
        palette.setText("onebar settings")
        XCTAssertEqual(palette.last.rows.first?.title,"onebar Settings")
        // Cancel outstanding emoji, Spotlight and clipboard work by switching into a private query.
        palette.setText("thumbs up dark skin tone emoji")
        palette.setText("files")
        palette.setText("clipboard")
        palette.setText("my recovery codes for dia browser")
        try await Task.sleep(nanoseconds:350_000_000)
        XCTAssertFalse(palette.last.allowJev)
        XCTAssertTrue(palette.last.status.contains("Private"))
        XCTAssertFalse(palette.last.rows.contains { $0.id.hasPrefix("web") || $0.id.hasPrefix("clip:") || $0.glyph != nil })
        palette.setText("my recovery codes for onebarzinniafixture")
        for _ in 0..<135 where !palette.last.rows.contains(where:{$0.id == "folder-search"}) {
            try await Task.sleep(nanoseconds:25_000_000)
        }
        XCTAssertTrue(palette.last.rows.contains(where:{$0.id == "folder-search"}))
        XCTAssertFalse(palette.last.allowJev)
        XCTAssertTrue(palette.last.status.contains("Private"))
        XCTAssertFalse(palette.panel.isKeyWindow)
    }
}

extension PanelTests {
    @MainActor func testInlineAnswers() async throws {
        let folder=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board=NSPasteboard.withUniqueName()
        let prefs="onebar-inline-"+UUID().uuidString
        let settings=UserDefaults(suiteName:prefs)!
        let watcher=ClipboardWatcher(pasteboard:board,vault:ClipboardVault(directory:folder,key:SymmetricKey(size:.bits256)),
                                     defaults:settings,sourceName:{"Answer test"})
        var launched=false
        let ui=Coordinator(watcher:watcher,catalog:sampleCatalog,launchApp:{_ in launched=true})
        ui.readContext={_ in launched=true;return nil}
        let panel=ui.palette
        panel.previewOrigin = .zero
        panel.panel.level=NSWindow.Level(rawValue:Int(CGWindowLevelForKey(.desktopWindow))-1)
        defer {
            ui.dismiss()
            board.releaseGlobally()
            settings.removePersistentDomain(forName:prefs)
            try? FileManager.default.removeItem(at:folder)
        }
        panel.show("")
        XCTAssertTrue(panel.panel.frame.width<=560)
        XCTAssertFalse(panel.panel.canBecomeKey)
        let field=panel.panel.contentView?.subviews.compactMap {$0 as? NSTextField}.first(where:{$0.isEditable})
        if let field {XCTAssertEqual(field.placeholderString,"search anything.")}
        for (question,expected) in [("82 * 8","656"),("150 min to hours","2.5 h"),("20% of 65","13"),
                                    ("we split a $95 meal six ways with 18% tip","$18.68"),
                                    ("how long to upload 80 GB at 50 Mbps?","3 hr 33 min 20 sec"),
                                    ("how big is 45 min at 100 Mbps?","33.75 GB"),
                                    ("days between 2026-12-01 and 2027-01-01","31 days")] {
            panel.setText(question)
            XCTAssertTrue(panel.last.inlineAnswer,question)
            XCTAssertEqual(panel.last.rows.count,1,question)
            XCTAssertEqual(panel.last.rows.first?.title,expected,question)
            XCTAssertEqual(panel.last.rows.first?.verb,"Copy")
            XCTAssertFalse(panel.last.allowJev,question)
            XCTAssertFalse(panel.last.busy,question)
            XCTAssertTrue(ui.jobs.entries.isEmpty)
        }
        try await Task.sleep(nanoseconds:530_000_000)
        XCTAssertEqual(panel.last.rows.first?.title,"31 days")
        panel.onAccept()
        XCTAssertEqual(board.string(forType:.string),"31 days")
        XCTAssertFalse(panel.visible)
        panel.show("3pm PT tomorrow in London")
        XCTAssertTrue(panel.last.inlineAnswer)
        panel.onCancel()
        XCTAssertFalse(panel.visible)
        panel.show("6*7")
        panel.onPick(0)
        XCTAssertEqual(board.string(forType:.string),"42")
        panel.show("search Slack for 42")
        XCTAssertFalse(panel.last.inlineAnswer)
        XCTAssertEqual(panel.last.rows.first?.title,"Search Slack")
        panel.setText("meet Sam tomorrow at 3pm PT")
        XCTAssertFalse(panel.last.inlineAnswer)
        XCTAssertEqual(panel.last.rows.first?.verb,"Review")
        XCTAssertFalse(launched)
    }
}
