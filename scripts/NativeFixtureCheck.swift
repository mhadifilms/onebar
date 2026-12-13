import AppKit
import ApplicationServices
import CryptoKit
@testable import onebar

@main enum NativeFixtureCheck {
    /// Opt-in smoke test for a real running app. The app may record a search
    /// in its own history. Do not log the query, matching text or window title.
    @MainActor static func search(_ name:String,topic:String) async throws {
        guard !Privacy.sensitive(topic),!topic.clean.isEmpty,topic==topic.clean,topic.count<=100,
              Grounding.transferable(topic),let app=Catalog.read().exact(name),!app.isBrowser else {
            throw OnebarError("Choose an installed app and a short non-private search term.")
        }
        let pinned=try RunningTarget(app)
        guard pinned.foreground != pinned.pid else {throw OnebarError("This test requires a background window.")}
        let board=NSPasteboard.withUniqueName()
        let initialBoard=board.changeCount
        let suite="onebar-native-search-"+UUID().uuidString
        let defaults=UserDefaults(suiteName:suite)!
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let watcher=ClipboardWatcher(pasteboard:board,vault:ClipboardVault(directory:root,key:SymmetricKey(size:.bits256)),
                                     defaults:defaults,sourceName:{"Test"})
        let ui=Coordinator(watcher:watcher,catalog:Catalog(apps:[app],defaultBrowser:nil),
                           launchApp:{_ in throw OnebarError("Unexpected launch")})
        var touched=false
        ui.readContext={_ in touched=true;return nil}
        ui.connect={target in
            try pinned.check()
            guard target==app else {throw DesktopProblem.stale}
            return try await Executor.connect(target)
        }
        let palette=ui.palette
        palette.previewOrigin = .zero
        palette.panel.level=NSWindow.Level(rawValue:Int(CGWindowLevelForKey(.desktopWindow))-1)
        @MainActor final class Monitor {var changed=false}
        let watch=Monitor()
        let center=NSWorkspace.shared.notificationCenter
        let token=center.addObserver(forName:NSWorkspace.didActivateApplicationNotification,object:nil,queue:.main){_ in
            MainActor.assumeIsolated {watch.changed=true}
        }
        defer {
            center.removeObserver(token)
            ui.dismiss()
            board.releaseGlobally()
            defaults.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:root)
        }
        palette.show("search \(name) for \(topic)")
        try await Task.sleep(nanoseconds:480_000_000)
        guard !touched,!palette.last.allowJev,ui.jobs.entries.isEmpty,palette.last.rows.count==1,
              let row=palette.last.rows.first,row.verb=="Search",row.application==app.url,row.detail==topic,
              !palette.panel.isKeyWindow else {throw OnebarError("The command was not an isolated app search.")}
        let start=Date()
        palette.onAccept()
        for _ in 0..<600 {
            if let job=ui.jobs.entries.first,!job.stage.active {break}
            try await Task.sleep(nanoseconds:40_000_000)
        }
        try pinned.check()
        guard !watch.changed,!palette.panel.isKeyWindow,board.changeCount==initialBoard else {throw DesktopProblem.focusChanged}
        guard case .matches(let results,let title)=ui.jobs.entries.first?.result,
              title.hasPrefix("Search results") || title.hasPrefix("No matches"),
              palette.last.status==title, palette.last.rows.count==min(results.count,4),
              palette.last.previewText==results.first?.text else {
            throw OnebarError("No verified in-app response. Current-window text does not count.")
        }
        for result in results {
            guard palette.last.previewText==result.text, !Privacy.sensitive(result.text),
                  palette.last.rows[palette.last.selected].verb=="Copy" else {throw OnebarError("Wrong preview.")}
            palette.onMove(1)
        }
        print("Verified \(results.count) in-app results and previews in \(Int(-start.timeIntervalSinceNow*1000)) ms. No activation or copying.")
    }

    // Type through the real palette bindings. Neither this panel nor the
    // fixture can receive a user's keystrokes. Only the disposable app is
    // in the catalog, with no access to the general pasteboard.
    @MainActor static func queue(_ app:DesktopApp,executor:Executor) async throws {
        let board=NSPasteboard.withUniqueName()
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite="onebar-native-fixture-"+UUID().uuidString
        let defaults=UserDefaults(suiteName:suite)!
        AppDefaults.register(in:defaults)
        let vault=ClipboardVault(directory:root,key:SymmetricKey(size:.bits256))
        let watcher=ClipboardWatcher(pasteboard:board,vault:vault,defaults:defaults,sourceName:{"Test"})
        let ui=Coordinator(watcher:watcher,catalog:Catalog(apps:[app],defaultBrowser:nil),
                           launchApp:{_ in throw OnebarError("Unexpected app launch")})
        ui.connect={candidate in
            guard candidate==app else {throw DesktopProblem.stale}
            return executor
        }
        ui.readContext={_ in nil}
        let palette=ui.palette
        palette.previewOrigin = .zero
        palette.panel.level=NSWindow.Level(rawValue:Int(CGWindowLevelForKey(.desktopWindow))-1)
        defer {
            ui.dismiss()
            board.releaseGlobally()
            defaults.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:root)
        }
        palette.show("search \(app.name) for rough cut")
        guard palette.last.rows.first?.verb=="Search" else {throw OnebarError("Search not routed to the fixture")}
        palette.onAccept()
        palette.setText("add Check the render task to \(app.name)")
        guard palette.last.rows.first?.verb=="Review" else {throw OnebarError("Missing task review")}
        palette.onAccept()
        guard palette.last.reviewing,palette.last.previewText=="Check the render",
              ui.jobs.entries.count==1 else {throw OnebarError("Task ran before approval")}
        palette.onAccept()
        guard ui.jobs.entries.count==2,ui.jobs.entries[1].stage == .waiting else {throw OnebarError("Tasks weren't serialized")}
        palette.setText("joy emoji")
        for _ in 0..<420 {
            if ui.jobs.entries.allSatisfy({!$0.stage.active}) && palette.last.rows.first?.glyph=="😂" {break}
            try await Task.sleep(nanoseconds:35_000_000)
        }
        guard !palette.panel.isKeyWindow,palette.visible,palette.text=="joy emoji",palette.last.rows.first?.glyph=="😂",
              palette.last.jobCount==2 else {throw OnebarError("The queue interrupted typing")}
        guard case .matches(let hits,let source)=ui.jobs.entries[0].result,
              source.hasPrefix("Search results"),hits.map(\.text)==["Rough cut notes from the producer"]
        else {throw OnebarError("No verified inline results")}
        guard case .prepared(let message)=ui.jobs.entries[1].result,message.hasPrefix("Task added")
        else {throw OnebarError("Task verification failed")}
        palette.onJob(ui.jobs.entries[0].id,false)
        guard palette.last.rows.first?.title==hits.first?.text,palette.last.rows.first?.verb=="Copy"
        else {throw OnebarError("Couldn’t recall the queued search")}
        palette.setText("show me today's tasks in \(app.name)")
        guard palette.last.rows.first?.verb=="Read" else {throw OnebarError("Task list was not recognized")}
        palette.onAccept()
        for _ in 0..<200 {
            if ui.jobs.entries.last?.stage.active==false {break}
            try await Task.sleep(nanoseconds:30_000_000)
        }
        guard case .matches(let tasks,_)=ui.jobs.entries.last?.result,
              tasks.map(\.text)==["Check the render","Review the score"],
              palette.last.previewText==tasks.first?.text else {throw OnebarError("Task view did not return its two rows")}
        palette.onMove(1)
        guard palette.last.previewText==tasks.last?.text,!palette.panel.isKeyWindow else {throw OnebarError("Result preview did not change")}
        let ax=AXUIElementCreateApplication(executor.expectedPID)
        func attribute(_ name:String) -> CFTypeRef? {
            var value:CFTypeRef?
            _=AXUIElementCopyAttributeValue(ax,name as CFString,&value)
            return value
        }
        guard attribute(kAXFocusedWindowAttribute)==nil,attribute(kAXMainWindowAttribute)==nil,
              let windows=attribute(kAXWindowsAttribute) as? [AXUIElement],windows.count>=2
        else {throw OnebarError("The utility window fallback wasn't exercised.")}
        print("One standard window selected without a focused or main window")
        palette.setText("⇧⌘D in \(app.name)")
        guard palette.last.rows.first?.verb=="Find",!palette.last.allowJev else {throw OnebarError("Shortcut was not isolated")}
        palette.onAccept()
        for _ in 0..<180 {
            if palette.last.reviewing {break}
            try await Task.sleep(nanoseconds:20_000_000)
        }
        guard palette.last.reviewing,let command=palette.last.rows.first,
              command.title=="Bring to Front",command.detail.contains("Layer › Arrange"),
              command.detail.contains("⇧⌘D") else {throw OnebarError("No exact named shortcut in review.")}
        palette.onCancel()
        print("Resolved ⇧⌘D through menu metadata and cancelled review without pressing")
        print("Verified queued search, reviewed task and concurrent emoji results in the non-key palette")
    }
    @MainActor static func main() async {
        _ = NSApplication.shared
        if CommandLine.arguments.count==4,CommandLine.arguments[1]=="--search" {
            do {try await search(CommandLine.arguments[2],topic:CommandLine.arguments[3])}
            catch {print("Background search test failed.",error.localizedDescription);exit(1)}
            return
        }
        guard CommandLine.arguments.count == 3,let pid=Int32(CommandLine.arguments[1]),
              UUID(uuidString:CommandLine.arguments[2]) != nil else {exit(2)}
        guard let instance=NSRunningApplication(processIdentifier:pid),let url=instance.bundleURL,
              instance.bundleIdentifier == "local.onebar.repro.fixture" else {exit(2)}
        let app=DesktopApp("Test Selection Fixture",url:url,id:"local.onebar.repro.fixture")
        guard let session=try? RunningTarget(app),session.pid==pid,session.foreground != pid else {
            print("The fixture must be the only instance and stay in the background.");exit(2)
        }
        func attach() async throws -> UITransport {
            try await Desktop.transport(app,pid:pid,session:session)
        }
        guard let driver = try? await attach() else {
            print("Accessibility unavailable for the test runner.")
            exit(2)
        }
        let executor=Executor(app:app,driver:driver,pid:pid,session:session)
        do {
            let state=try await driver.read(menu:[])
            guard state.label=="onebar isolated AX fixture "+CommandLine.arguments[2],state.inputs.count==1 else {throw DesktopProblem.stale}
            let selection=try await driver.selection(.text,from:app)
            let expected = String(repeating:"Selected scene notes. ",count:36) + "Last word."
            guard selection.value==expected else {throw DesktopProblem.unverified}
            print("Selected text only verified (\(expected.count) characters)")
            guard case .directory(let choices) = try await executor.lookup("@tan"),
                  choices.map(\.target) == ["Tansy Reed","Tanya Chen"] else {throw DesktopProblem.unverified}
            print("Two matching contacts in the native picker")
            let live=try await driver.read(menu:[])
            guard live.inputs.count == 1,live.inputs[0].value=="tan" else {throw DesktopProblem.unverified}
            let chosen = choices[1]
            let fresh=Executor(app:app,driver:try await attach(),pid:pid,session:session)
            guard case .prepared = try await fresh.choose(chosen,body:selection.value) else {throw DesktopProblem.unverified}
            let after = try await fresh.driver.read(menu:[])
            guard let draft = Executor.addressed(after,to:"Tanya Chen"),
                  Executor.verifiedInput(after,text:selection.value,expected:draft) else {throw DesktopProblem.unverified}
            let ordinary = try await driver.read(menu:[])
            guard let preview = ordinary.inputs.first,preview.verifiedInputHash == nil,
                  preview.value.count == 520 else {throw DesktopProblem.unverified}
            print("Second choice and exact unsent draft verified")
            let active=NSWorkspace.shared.frontmostApplication?.processIdentifier
            let search = try await Executor.connect(app)
            guard search.expectedPID==pid else {throw DesktopProblem.stale}
            try await queue(app,executor:search)
            guard case .choose(let controls,_)=try await search.run(.choose("Layer Arrange Bring to Front")),
                  let item=controls.first,item.menu=="Layer › Arrange",item.label=="Bring to Front" else {throw OnebarError("Nested menu unavailable")}
            _=try await search.pick(item)
            print("Pressed verified Layer › Arrange › Bring to Front")
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == active,active != pid else {throw DesktopProblem.focusChanged}
        } catch {
            print("Native fixture check failed.",error.localizedDescription)
            if (error as? OnebarError)==DesktopProblem.focusChanged {
                let front=NSWorkspace.shared.frontmostApplication
                print("Foreground was fixture",front?.processIdentifier==pid,
                      "unchanged",front?.processIdentifier==session.foreground,"missing",front==nil)
            }
            if let state = try? await driver.read(menu:[]),state.label=="onebar isolated AX fixture "+CommandLine.arguments[2] {
                for item in state.controls where item.menu.isEmpty && !item.role.contains("Menu") {
                    print(item.role,item.label.prefix(48),item.value.count,"chars",item.focused ? "focused":"",item.pressed,item.form)
                }
            }
            exit(1)
        }
    }
}
