import AppKit
import Foundation
import LocalAuthentication
import UniformTypeIdentifiers

@MainActor final class Coordinator {
    let palette = Palette()
    let watcher: ClipboardWatcher
    var router=Jev.shared
    var jevAvailable:() -> Bool = {Jev.available}
    var automaticJev:() -> Bool = {UserDefaults.standard.bool(forKey:Jev.enabledKey)}
    private var quantitative=false
    var settings: () -> Void = {}
    var connect: (DesktopApp) async throws -> Executor = { try await Executor.connect($0) }
    var readSelection: (SelectionSource?,SelectionReference) async throws -> SelectionContent = { source,kind in
        guard let source else {throw SelectionContent.unavailable}
        return try await source.read(kind)
    }
    var readContext: (DesktopApp) async throws -> UISnapshot? = { app in
        guard let pid = Desktop.currentPID(app) else {return nil}
        let driver = try await Desktop.transport(app,pid:pid)
        let view = try await driver.read(menu:[])
        guard view.pid == pid else {throw DesktopProblem.stale}
        return view
    }
    private(set) var catalog = Catalog(apps:[],defaultBrowser:nil)
    private let spotlight = Spotlight()
    private let events: EventSaving
    private let launchApp: @MainActor (DesktopApp) async throws -> Void
    let jobs=WorkQueue()
    private var followingJob:UUID?
    private let usesSystemCatalog:Bool
    private var generations = 0
    private var tasks = [Task<Void,Never>]()
    private var actionTask: Task<Void,Never>?
    private var previews: Task<Void,Never>?
    private var phase = Phase.search
    private enum Phase { case search, review, choice, handoff, working, scanning, completed, queue }
    private var raw = ""
    private var query: LocalQuery?
    private var results = [Suggestion]()
    private var basics = [Suggestion](), clips = [Suggestion](), docs = [Suggestion](), controls = [Suggestion]()
    private var selection = 0, firstVisible = 0
    private var moved = false, waiting = false, localResultsReady = false
    private var filePending = false
    private var contentPending = false
    private var contentRows = [Suggestion]()
    let contentIndex:ContentIndex
    private let folderDefaults:UserDefaults?
    private var contentSearch:Task<Void,Never>?
    private var indexGeneration:Int?
    var contentFolders:[URL] {
        guard searchLocations.enabled else {return []}
        return searchLocations.included.filter{!searchLocations.isExcluded($0)}
    }
    var searchLocations:SearchLocations {contentIndex.locations}
    private var decision: Decision?
    private var status = ""
    private var panelBusy = false
    private var refreshed = Date.distantPast
    private var lastApp: DesktopApp?
    private var originalSource:SelectionSource?
    private var editing:MessageDraft?
    private var pendingReference:Suggestion?
    private var previewText:String?
    private var resultTerm:String?
    private var sheetPreview:NSImage?
    private var displayedFolder:URL?
    private var reviewPage:([Suggestion],Int,String)?
    private struct ActionList {
        let name:String
        let entries:[(item:Suggestion,key:String)]
        init(app:DesktopApp,items:[Suggestion]) {
            name=app.name
            entries=items.map { item in
                let path:String
                if case .live(_,let node)=item.action {path=node.menu} else {path=""}
                return (item,(item.row.title+" "+path).norm)
            }
        }
    }
    private var actionList:ActionList?
    private var completedApp:URL?
    private var dialogOwner: NSRunningApplication?
    private var folderPickerID = 0

    init(watcher:ClipboardWatcher,catalog:Catalog? = nil,events:EventSaving? = nil,
         index:ContentIndex? = nil, launchApp:@escaping @MainActor (DesktopApp) async throws -> Void = { _ = try await Desktop.activate($0) }) {
        usesSystemCatalog = catalog==nil
        folderDefaults = catalog == nil ? .standard : nil
        let scope=folderDefaults.map {SearchLocations(defaults:$0)} ?? SearchLocations()
        contentIndex=index ?? ContentIndex(live:catalog == nil,locations:scope,memo:catalog == nil ? .shared : nil)
        self.watcher = watcher
        self.events = events ?? EventWriter()
        self.launchApp = launchApp
        if let catalog { self.catalog = catalog; refreshed = Date() }
        contentIndex.onResults = { [weak self] in
            guard let self,self.indexGeneration==self.generations,self.palette.visible,self.phase == .search,
                  !self.panelBusy, let local=self.query,self.contentSearch==nil else {return}
            self.searchContents(local,current:self.generations,initial:false)
        }
        palette.onEdit = { [weak self] in self?.typed($0) }
        palette.onPart = { [weak self] in self?.editPart($0) }
        palette.onPrevious = { [weak self] in self?.previousPart() }
        palette.onCancel = { [weak self] in self?.cancel() }
        palette.onDismiss = { [weak self] in self?.dismiss() }
        palette.onMove = { [weak self] in self?.move($0) }
        palette.onBrowse = { [weak self] in self?.move($0,wrapping:false) }
        palette.onComplete = { [weak self] in self?.complete() }
        palette.onPick = { [weak self] offset in
            guard let self, self.palette.last.rows.indices.contains(offset) else {return}
            let index = self.firstVisible + offset
            guard self.results.indices.contains(index),
                  self.results[index].row.id == self.palette.last.rows[offset].id else {return}
            self.selection = index; self.moved = true; self.waiting = false; self.accept()
        }
        palette.onJev = { [weak self] in self?.askJev() }
        palette.onAccept = { [weak self] in self?.accept() }
        palette.onSettings = { [weak self] in self?.settings() }
        palette.onReveal = { [weak self] in self?.reveal() }
        palette.onDelete = { [weak self] in self?.removeClip() }
        palette.onQueue = { [weak self] in self?.toggleQueue() }
        palette.onJob = { [weak self] id,close in self?.selectJob(id,close:close) }
        palette.onStop = { [weak self] in self?.stopJob() }
        jobs.change = { [weak self] in self?.jobsChanged() }
        jobs.finish = { [weak self] id in
            guard let self,self.followingJob==id,self.palette.visible,self.phase == .search,
                  self.raw.isEmpty,self.palette.text.isEmpty else {return}
            self.followingJob=nil
            self.jobs.display(id)
        }
    }

    func refreshCatalog() {
        refreshed = Date()
        Task {
            let latest = await Task.detached(priority:.userInitiated) { Catalog.read() }.value
            catalog = latest
            if palette.visible && phase == .search && editing == nil && !panelBusy && !raw.isEmpty && !moved { changed(raw) }
        }
    }
    func toggle() {
        if palette.visible { dismiss(); return }
        show("")
    }
    func show(_ initial:String) {
        actionTask?.cancel(); actionTask = nil
        if -refreshed.timeIntervalSinceNow > 90 { refreshCatalog() }
        originalSource = SelectionSource.frontmost(in:catalog)
        lastApp = originalSource?.app
        editing = nil
        palette.show(initial)
    }

    // The nonactivating panel normally leaves the caller in front. Settings
    // and NSOpenPanel are the two exceptions that need a full activation.
    func activateForDialog() {
        if let front = NSWorkspace.shared.frontmostApplication,front.processIdentifier != getpid() {
            dialogOwner = front
        }
        NSApp.activate(ignoringOtherApps:true)
    }
    func restoreDialogFocus() {
        guard let owner = dialogOwner, !palette.visible,
              !NSApp.windows.contains(where:{$0.isVisible && $0.canBecomeKey}) else {return}
        dialogOwner = nil
        guard !owner.isTerminated, NSApp.isActive,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() else {return}
        NSApp.yieldActivation(to:owner)
        owner.activate(from:.current,options:[])
    }

    private func stopSearch() {
        generations &+= 1
        previews?.cancel(); previews = nil
        for task in tasks { task.cancel() }
        tasks.removeAll()
        contentSearch?.cancel();contentSearch=nil;indexGeneration=nil
        spotlight.stop()
        waiting = false; panelBusy = false; filePending = false; contentPending = false
    }
    private func resetRows() {
        basics = []; clips = []; docs = []; controls = []; results = []; contentRows = []
        decision = nil; query = nil; status = ""; quantitative=false
        pendingReference = nil; previewText = nil; resultTerm=nil; reviewPage = nil; actionList=nil; completedApp=nil; sheetPreview=nil;displayedFolder=nil
        selection = 0; firstVisible = 0; moved = false; localResultsReady = false
    }
    func dismiss(restoringFocus:Bool = true) {
        followingJob=nil
        stopSearch()
        actionTask?.cancel(); actionTask = nil
        resetRows()
        phase = .search; raw = ""; editing = nil; originalSource = nil; lastApp = nil
        palette.hide()
        if restoringFocus {restoreDialogFocus()}
    }
    private func cancel() {
        if phase == .queue {toggleQueue();return}
        if phase == .review,let page = reviewPage {
            stopSearch()
            phase = .choice; results = page.0; selection = page.1;status = page.2
            previewText = nil; reviewPage = nil
            paint();return
        }
        if phase == .choice,actionList != nil {
            palette.replaceText(raw,selectAll:true)
            changed(raw);return
        }
        if let draft = editing {
            if phase == .search && !panelBusy {
                editing = nil
                palette.setText(raw)
            } else { presentPart(draft) }
            return
        }
        if [.review,.handoff,.choice,.scanning].contains(phase) { changed(raw); return }
        dismiss()
    }
    private func move(_ step:Int,wrapping:Bool = true) {
        guard !results.isEmpty, phase != .review else { return }
        let oldOffset = firstVisible
        moved = true
        waiting = false
        if selection < 0 { selection = step < 0 ? results.count-1 : 0 }
        else if wrapping { selection = (selection + step % results.count + results.count) % results.count }
        else {
            selection = min(results.count-1,max(0,selection+step))
            firstVisible = max(0,firstVisible+step)
        }
        paint()
        if oldOffset != firstVisible && phase == .search { preparePreviews(current:generations) }
    }
    private var selected:Suggestion? { results.indices.contains(selection) ? results[selection] : nil }
    private func complete() {
        if let draft = editing,phase == .search {
            if draft.active == .body {editPart(.recipient)}
            else {commitPart()}
            return
        }
        if phase == .choice,selected?.included == nil,let draft = selected?.message {
            presentPart(draft)
            return
        }
        guard phase == .search else {return}
        if let row = selected,let draft = row.message {
            if draft.app == nil {editPart(.app);return}
            if let completion = row.completion,completion != palette.text {
                palette.setText(completion)
                return
            }
            presentPart(draft)
            return
        }
        if let candidate = selected?.completion { palette.setText(candidate) }
        else if let row = selected, case .open(let app) = row.action { palette.setText(app.name+" ") }
    }

    private func typed(_ text:String) {
        if let actions=actionList,phase == .choice || phase == .review {
            filterActions(actions,text:text)
        } else if editing != nil { updatePart(text) }
        else { changed(text) }
    }

    // Filter a single observation locally. The executor still re-reads the
    // window and verifies the chosen control at the point of confirmation.
    private func filterActions(_ actions:ActionList,text:String) {
        phase = .choice;reviewPage=nil
        let terms=text.norm.words
        results=actions.entries.compactMap { entry in
            terms.allSatisfy { entry.key.contains($0) } ? entry.item : nil
        }
        selection=0;firstVisible=0
        status=results.isEmpty ? "No matching actions in \(actions.name)" : ""
        paint()
    }

    private func previousPart() {
        guard phase == .search else {return}
        editPart(editing?.active == .recipient ? .app : .recipient)
    }

    private func editPart(_ part:DraftPart) {
        guard phase == .search, var draft = editing ?? selected?.message else {return}
        if draft.active == .app, editing != nil, part != .app {
            guard case .open(let app) = selected?.action else {return}
            if draft.app != app {draft.choice = nil}
            draft.app = app
        }
        if draft.active == .recipient,editing != nil,part == .body,
           let resolved = selected?.message?.recipient,selected?.isLookup == false {
            if draft.recipient != resolved {draft.choice = nil}
            draft.recipient = resolved
        }
        draft.active = draft.app == nil ? .app : part
        if draft.active == .body && !Executor.validDestination(draft.recipient) {draft.active = .recipient}
        presentPart(draft)
    }

    private func presentPart(_ draft:MessageDraft) {
        editing = draft
        let value:String
        switch draft.active {
        case .app:value = draft.app?.name ?? ""
        case .recipient:value = draft.recipient
        case .body:value = draft.body
        }
        palette.replaceText(value,selectAll:draft.active != .body)
        updatePart(value)
    }

    private func updatePart(_ input:String) {
        guard var draft = editing else {return}
        stopSearch()
        resetRows()
        phase = .search
        localResultsReady = true
        let text = input.clean
        if draft.active == .app {
            let list:[DesktopApp]
            if text.isEmpty {
                let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
                list = catalog.apps.filter {running.contains($0.bundleID) && !$0.isBrowser} +
                    catalog.apps.filter {!running.contains($0.bundleID) && !$0.isBrowser}
            } else {
                list = catalog.matching(text,limit:LocalQuery.matchLimit).map(\.0)
            }
            results = list.prefix(LocalQuery.matchLimit).map { app in
                Suggestion(.open(app),100,"edit-app:"+app.url.path,app.name,"Use for this message",app:app.url,verb:"Choose")
            }
            if results.isEmpty { status = "Type the name of an installed app." }
            paint()
            return
        }
        guard let app = draft.app else {return}
        if draft.active == .recipient {
            if text != draft.recipient {draft.choice = nil}
            draft.recipient = text
        } else {
            draft.body = input
        }
        editing = draft
        if !draft.recipient.isEmpty {raw = draft.sentence}
        guard !Privacy.sensitive(draft.recipient), !Privacy.sensitive(draft.body) else {
            status = "Private text stays here. Edit the message to continue.";paint();return
        }
        guard draft.body.isEmpty || Grounding.transferable(draft.body) else {
            status = "Use a shorter, single-line message.";paint();return
        }
        let recipient = draft.recipient
        let browsing = draft.active == .recipient
        if Executor.validDestination(recipient) {
            var row = Planner.action(.message(person:recipient,body:draft.body),app:app)
            if let choice = draft.choice {row.directory = .choose(choice);row.matchedConversation = true}
            if browsing {
                row.row.title = recipient
                row.row.detail = "Use this name in \(app.name)"
                row.row.verb = "Choose"
            }
            basics = [row]
        } else if !browsing || !["","@","#"].contains(recipient) {
            status = "Enter one person, handle or channel.";paint();return
        }
        if browsing {
            if basics.isEmpty {status = "Type a name or a channel beginning with #."}
            contextual(raw,current:generations,message:(app,recipient,draft.body))
        }
        merge()
    }

    private func commitPart() {
        guard let draft = editing,phase == .search,selected != nil else {return}
        if draft.active == .app {editPart(.recipient)}
        else if draft.active == .recipient {editPart(.body)}
    }

    private func presentAnswer(_ answer:LocalAnswer, interpreted:Bool = false) {
        // An answer is final for this edit. No delayed local or network
        // result should displace it while Return is on its way.
        query=nil
        localResultsReady=true
        let detail=(interpreted ? "Jev · " : "") + answer.detail
        results=[Suggestion(.copy(answer.copyText),200,"inline-answer",answer.value,detail,
                            icon:answer.symbol,verb:"Copy")]
        paint()
    }

    private func changed(_ text:String, forced:Decision? = nil) {
        followingJob=nil
        stopSearch()
        resetRows()
        phase = .search; raw = text; decision = forced
        let current = generations
        let typed = text.clean
        guard !typed.isEmpty else { paint(); return }
        if typed.has(#"^(?:show )?(?:onebar )?(?:queue|running jobs|background jobs)$"#) {
            phase = .queue;reloadQueue();return
        }
        guard typed.count < 1700 else { status = "Use a shorter search."; paint();return }
        if let formula=forced?.inlineQuery,let answer=JevMath.answer(typed,choice:formula) {
            presentAnswer(answer,interpreted:true)
            return
        }
        if forced==nil,
           let answer=TimeAnswers.answer(typed) ?? Calculator.answer(typed) ?? JevMath.answer(typed) {
            presentAnswer(answer)
            return
        }
        let catalog = catalog
        let route:Route? = forced?.strong == true ? forced?.route : nil
        var local = LocalQuery(typed,catalog:catalog,suggested:route)
        if local.kind == nil { local.kind = forced?.kind }
        query = local
        basics = Planner(catalog:catalog).suggestions(typed,local:local,hint:route)
        if basics.contains(where:\.usesKeyEquivalent) {
            basics=basics.filter(\.usesKeyEquivalent)
            localResultsReady=true;query=nil;merge();return
        }
        if basics.count==1,basics[0].isAppSearch {
            // An addressed request belongs to one running app. Wait for
            // Return before touching it and never rank it in the cloud.
            localResultsReady=true
            merge()
            return
        }
        if ["restricted-control","app-topic","app-missing"].contains(basics.first?.row.id ?? "") ||
           basics.first?.row.id.hasPrefix("which-app:")==true {
            localResultsReady=true;query=nil;merge();return
        }
        if case .sheet = basics.first?.action {
            localResultsReady=true
            if contentFolders.count==1,let root=contentFolders.first {
                var automatic=basics[0]
                automatic.row=DisplayRow(id:"sheet-default",title:"Make a contact sheet",detail:root.lastPathComponent+" · "+automatic.row.detail,
                                         symbol:"rectangle.grid.3x2",verb:"Queue")
                automatic.score += 2
                basics.insert(automatic,at:0)
            }
            merge()
            return
        }
        if !local.privateQuery,!basics.contains(where:{[.message,.question,.task].contains($0.action.route)}),
           let choose = Grammar.unscopedReference(typed) {
            basics = [choose];localResultsReady = true;merge();return
        }
        let exactLaunch = basics.first?.isExactApp == true
        if local.privateQuery && !exactLaunch { status = "Private search · Filenames only · Jev is off" }
        let scoped = catalog.exact(typed)
        if text.last?.isWhitespace == true, let app = scoped {
            if app.isBrowser {
                basics += Website.known.prefix(5).compactMap { site -> Suggestion? in
                    guard let url = Website.address(site.host) else { return nil }
                    return Suggestion(.web(WebDestination(url:url,browser:app)),95,"browser:"+site.host,
                                      site.name,"\(app.name) · \(site.host)",icon:"globe",completion:app.name+" "+site.host)
                }
            } else {
                basics.append(Planner.action(.inspect,app:app,score:108))
            }
        }
        if typed.has(#"^(?:controls|actions|menu|commands)\b"#),let app = lastApp, !app.isBrowser {
            let term = typed.replacing(#"^(?:actions?|controls?|menu|commands?)\s*"#)
            basics.append(Planner.action(term.isEmpty ? .inspect : .choose(term),app:app,score:150))
        }
        // A complete app name has a synchronous answer. Tab can still narrow
        // to sites or controls without scheduling unrelated searches.
        if exactLaunch {
            localResultsReady = true
            if text.last?.isWhitespace == true && !local.privateQuery { contextual(text,current:current) }
            merge()
            return
        }
        // The explicit app and recipient are already known. Only look for
        // matching destinations, even if the user is mid-sentence.
        if !local.privateQuery, let message = basics.first(where:{$0.action.route == .message}),
           case .ui(let app,.message(let target,let body)) = message.action {
            basics = [message]
            localResultsReady = true
            contextual(text,current:current,message:(app,target,body))
            merge()
            return
        }
        if local.focus == .clipboard && watcher.paused {
            basics.append(Suggestion(.preferences,20,"historySettings","Clipboard history is off",
                                     "Turn on Remember copies on this Mac in Settings",icon:"doc.on.clipboard",verb:"Settings"))
        } else if local.focus == .clipboard && watcher.needsAccess {
            basics.append(Suggestion(.historyPermission,27,"historyPermission","Allow onebar to read new copies",watcher.status,icon:"lock.open",verb:"Allow"))
        }
        quantitative = forced==nil && Jev.canSendCommand(local,exactHistory:false) &&
            typed.contains(where:\.isNumber) && JevMath(typed) != nil &&
            !basics.contains(where: { $0.score>=100 && $0.action.route != .none })
        let command = basics.contains { $0.score >= 124 && [.web,.control,.task,.question,.event,.message].contains($0.action.route) }
        let history = !local.privateQuery && local.focus != .emoji && (local.focus != .file || local.searchesCopiedImages) &&
            !command && (typed.count >= 3 || local.focus == .clipboard)
        let emojis = !command && (local.focus == .emoji || (local.focus == nil && typed.count >= 3 && typed.count <= 38))
        // Return can arrive before the off-main-thread symbol search does.
        localResultsReady = !history && !emojis
        if history || emojis {
            let vault = watcher.vault
            tasks.append(Task { [weak self] in
                let work = Task.detached(priority:.userInitiated) { () -> [Suggestion] in
                    if Task.isCancelled {return []}
                    var list = [Suggestion]()
                    if emojis {
                        let explicit = local.focus == .emoji
                        for (entry,score) in EmojiIndex.shared.search(local,limit:explicit ? LocalQuery.matchLimit : 2) {
                            // A keyword like "work" should not displace an app,
                            // document or clipboard match in an unscoped query.
                            if !explicit && score < 119 { continue }
                            var row = Suggestion(.emoji(entry.glyph),explicit ? score+45 : 91,"emoji:"+entry.glyph,
                                                 entry.name,"Emoji & Symbols",icon:"face.smiling",verb:"Copy")
                            row.row.glyph = entry.glyph
                            list.append(row)
                        }
                    }
                    if history && !Task.isCancelled {
                        let limit = local.focus == .clipboard ? LocalQuery.matchLimit : PanelState.pageSize
                        let hits = (try? await vault.search(local,limit:limit)) ?? []
                        for (c,score) in hits {
                            let icon = c.category == .image ? "photo" : c.category == .link ? "link" : "doc.on.clipboard"
                            let title = c.displayTitle(for:local)
                            let summary = "Clipboard · \(c.source) · " + c.date.formatted(.relative(presentation:.named))
                            list.append(Suggestion(.clip(c.id),score,"clip:"+c.id.uuidString,title,summary,icon:icon,verb:"Copy"))
                        }
                    }
                    return list
                }
                let additions = await withTaskCancellationHandler(operation:{await work.value},onCancel:{work.cancel()})
                guard let self, current == self.generations, !Task.isCancelled else {return}
                self.clips = additions
                self.localResultsReady = true
                self.merge()
                if self.phase == .search { self.preparePreviews(current:current) }
            })
        }
        if local.focus != .emoji && local.focus != .clipboard && !local.isFolderShortcut && !command && (typed.count >= 3 || local.focus == .file) {
            if searchLocations.enabled && !local.contentTerms.isEmpty {
                searchContents(local,current:current)
            }
            filePending = true
            tasks.append(Task { [weak self] in
                do { try await Task.sleep(nanoseconds:105_000_000) } catch {return}
                guard let self,self.generations == current else { return }
                self.spotlight.search(local,locations:self.searchLocations) { [weak self] hits in
                    guard let self, self.generations == current else { return }
                    self.filePending = self.spotlight.running
                    self.docs = hits.map(\.row)
                    if !self.filePending, hits.isEmpty, !local.wantsContents, Spotlight.offersFolder(local) {
                        let detail = local.privateQuery ? "Filenames only · Authenticate before revealing a match" :
                            "Check local filenames that Spotlight may have missed"
                        self.docs = [Suggestion(.searchFolder,65,"folder-search","Search filenames in a folder",
                                                detail,icon:local.privateQuery ? "lock.fill" : "folder",verb:"Choose folder")]
                    }
                    self.merge()
                    if !self.filePending && self.phase == .search { self.preparePreviews(current:current) }
                }
            })
        }
        // With a complete draft, the app and action are already known. A matching
        // sidebar item must not displace that explicit request as results stream in.
        let composed = basics.contains { row in
            if case .ui(_,let request) = row.action {return request.draft?.isEmpty == false}
            return false
        }
        if !local.privateQuery && local.focus == nil && !composed { contextual(text,current:current) }
        if local.canAskJev && !basics.contains(where:\.isAppSearch) && !basics.contains(where:\.needsReference) && forced == nil && typed.count > 6 && typed.count <= 420 &&
           typed.words.count >= 2 && automaticJev() && jevAvailable() {
            tasks.append(Task { [weak self] in
                do { try await Task.sleep(nanoseconds:460_000_000) } catch { return }
                guard let self,self.generations==current,!self.moved,!self.waiting,self.localResultsReady,
                      self.selected?.action.route != .message,self.automaticJev(),self.jevAvailable() else {return}
                // Never send even a calculation pattern for an application
                // command or when a remembered copy is already the match.
                if !self.quantitative && JevMath(typed) != nil {return}
                if self.quantitative && (self.strongClip || self.results.contains(where:{$0.score>=115})) {return}
                do {
                    let answer = try await self.router.decide(text:typed,local:local,
                        proposals:self.results.map(\.action.route),exactHistory:self.strongClip,explicit:false)
                    guard self.generations==current,!self.moved,!self.waiting,self.selected?.action.route != .message,
                          self.automaticJev(),self.jevAvailable() else {return}
                    if self.quantitative {
                        guard let formula=answer.inlineQuery,!self.strongClip,
                              !self.results.contains(where:{$0.score>=115}),
                              let value=JevMath.answer(typed,choice:formula) else {return}
                        self.basics.append(Suggestion(.copy(value.copyText),170,"jev-answer",value.value,
                                                      "Jev · "+value.detail,icon:value.symbol,verb:"Copy"))
                        self.merge()
                        return
                    }
                    guard answer.inlineQuery==nil else {return}
                    self.decision = answer
                    if answer.strong && !self.results.contains(where:{$0.action.route == answer.route}) && local.focus == nil &&
                        [.task,.message,.question,.control,.file,.emoji,.clipboard].contains(answer.route) {
                        self.changed(text,forced:answer)
                    } else { self.merge() }
                } catch {}
            })
        }
        merge()
    }

    private var strongClip:Bool {
        clips.contains { row in if case .clip = row.action {return row.score >= 130}; return false }
    }
    private func contextual(_ text:String,current:Int,message:(app:DesktopApp,target:String,body:String)? = nil) {
        let app:DesktopApp, focus:String
        if let message {
            app = message.app; focus = message.target
        } else {
            guard let m = catalog.mentioned(in:text.clean).first, !m.app.isBrowser, m.before.isEmpty,
                  !m.after.isEmpty || text.last?.isWhitespace == true else { return }
            app = m.app; focus = m.after
        }
        let read = readContext
        tasks.append(Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds:225_000_000)
                guard let view = try await read(app) else {return}
                try Task.checkCancellation()
                let (destinations,ranked) = await Task.detached(priority:.userInitiated) {
                    let matches = Grounding.conversations(focus,in:view,peopleOnly:message != nil && !focus.hasPrefix("#"))
                    let ordinary = message == nil && matches.isEmpty
                        ? Grounding.rank(focus,from:view.controls.filter{Grounding.canOffer($0) && view.containsVisible($0)},frame:view.frame,maximum:5) : []
                    return (matches,ordinary)
                }.value
                guard let self, self.generations == current, !Task.isCancelled else {return}
                let editingRecipient = self.editing?.active == .recipient
                var unique=Set<String>()
                self.controls = destinations.prefix(message == nil ? PanelState.pageSize : LocalQuery.matchLimit).map { match in
                    let body = message?.body ?? ""
                    let exact = match.key == focus.folded.replacing(#"^@"#)
                    let ambiguous = message != nil && focus.count > 1 && destinations.count > 1
                    let score = focus.isEmpty ? 106 : exact ? 161 : ambiguous && !editingRecipient ? 141 : 154
                    var item = Planner.action(.message(person:match.target,body:body),app:app,score:score)
                    item.matchedConversation = true
                    item.completion = Grammar.completedMessage(text,target:focus,match:match.target,app:app,body:body)
                    if body.isEmpty || editingRecipient {
                        item.row.title = match.target
                        item.row.detail = (match.channel ? "Channel" : "Person") + " · " + app.name
                        item.row.verb = editingRecipient ? "Choose" : match.visible ? "Open" : "Find"
                    }
                    return item
                }
                if message == nil, destinations.isEmpty, !focus.isEmpty,
                   focus.has(#"^[\p{L}][\p{L}\p{M}.'’_-]*(?:\s+[\p{L}\p{M}.'’_-]+){0,2}$"#),
                   !focus.has(#"^(?:actions?|commands?|controls?|menu|open|click|choose|search|find|press|select|run|show|go|use|new|add|create|settings|preferences)\b"#),
                   view.controls.contains(where:{ $0.scope == .people || $0.scope == .sidebar }),
                   Executor.primary(view,[#"^(?:new message|new chat|new conversation|direct message)$"#]) != nil,
                   !ranked.contains(where:{$0.node.key.hasPrefix(focus.norm)}) {
                    // Some apps load people into the recipient field only on
                    // demand. Offer a lookup without claiming a directory hit.
                    var find = Suggestion.lookup(focus,app:app,body:"",score:149)
                    find.completion = "msg \(focus) on \(app.name) "
                    self.controls.append(find)
                }
                if let message, !destinations.contains(where:{$0.key == focus.folded.replacing(#"^@"#)}),
                   Executor.canLookUp(focus,in:view) {
                    let score = message.body.isEmpty && destinations.isEmpty && !editingRecipient ? 151 : 134
                    self.controls.append(.lookup(focus,app:app,body:message.body,score:score))
                }
                if editingRecipient && !self.controls.isEmpty {self.status = ""}
                self.controls += ranked.filter { ($0.score >= 38 || focus.isEmpty) && unique.insert($0.node.key).inserted }.map { match in
                    var node=match.node
                    node.origin=WindowIdentity(view)
                    let detail=node.checked.map { $0 ? "On" : "Off" } ?? "Visible control"
                    return Suggestion(.live(app,node),focus.isEmpty ? 103 : min(148,46+match.score),
                               "live:\(match.node.id)",match.node.label,"\(app.name) · \(detail)",app:app.url,verb:"Review",
                               completion:app.name+" "+match.node.label)
                }
                self.merge()
            } catch {}
        })
    }

    private func merge() {
        guard phase == .search else { return }
        let id = moved ? selected?.row.id : nil
        // The speculative lookup is only needed while the sidebar is loading.
        // A contextual lookup, if offered, stays alongside the real matches.
        let hasConversation = editing == nil && controls.contains(where: { $0.matchedConversation })
        var list = basics.filter { !hasConversation || !$0.isLookup } + clips + contentRows + docs + controls
        if controls.contains(where:{$0.isLookup}),editing == nil {
            list.removeAll { row in row.message?.body.isEmpty == true && !row.matchedConversation && !row.isLookup }
        }
        // Only offer a one-off check after automatic search has finished.
        // A fast Return must never open an unexpected folder picker.
        if filePending || contentPending || !localResultsReady || !contentRows.isEmpty ||
            basics.contains(where: { if case .ui = $0.action {return true};return false }) ||
            clips.contains(where:{$0.action.route == .clipboard}) ||
            docs.contains(where:{$0.contentSource != nil || $0.row.id.hasPrefix("file:")}) {
            list.removeAll { row in
                if case .scanContents=row.action {return true}
                if case .searchFolder=row.action {return true}
                return false
            }
        }
        // Avoid flashing (or selecting) a generic web fallback while local
        // matches are still being assembled. Explicit web actions stay instant.
        if !localResultsReady || basics.contains(where: { $0.row.id == "jev-answer" }) {
            list.removeAll { $0.action.route == .web && $0.score < 40 }
        }
        if !controls.isEmpty {
            list.removeAll { row in
                if case .ui(_, .message(let name,_)) = row.action {return name == "#" || name == "@"}
                return false
            }
        }
        if let d = decision, d.strong {
            list = list.map { s in
                var item = s
                if item.action.route == d.route { item.score += 18 }
                return item
            }
        }
        var unique=Set<String>()
        let ordered = list.enumerated().sorted { a,b in
            if a.element.score == b.element.score { return a.offset < b.offset }
            return a.element.score > b.element.score
        }.map(\.element).filter { unique.insert($0.row.id).inserted }
        results = ordered
        // A late result may reorder the list. Don't turn an explicit selection
        // into an unrelated action if the original item disappeared.
        selection = moved ? (id.flatMap { wanted in results.firstIndex { $0.row.id == wanted } } ?? -1) : 0
        paint()
        if waiting && !needsResults {
            waiting = false
            if let selected {
                switch selected.action {
                case .scanContents,.searchFolder:paint()
                default:accept()
                }
            } else {paint()}
        }
    }

    private func preparePreviews(current:Int) {
        previews?.cancel()
        let candidates = results.dropFirst(firstVisible).prefix(PanelState.pageSize).filter { row in
            switch row.action {
            case .clip: return row.row.symbol == "photo" && row.row.thumbnail == nil
            case .file(let url,false):
                return row.row.thumbnail == nil && query?.kind == "image" && ["png","jpg","jpeg","heic","webp","gif","avif","tiff"].contains(url.pathExtension.lowercased())
            default: return false
            }
        }
        guard !candidates.isEmpty else {return}
        previews = Task { [weak self] in
            do {try await Task.sleep(nanoseconds:85_000_000)} catch {return}
            for row in candidates {
                guard let self, self.generations == current, !Task.isCancelled else { return }
                let image:CGImage?
                switch row.action {
                case .clip(let id): image = await self.watcher.vault.preview(id)
                case .file(let url,false):
                    image = await Task.detached(priority:.utility) { ImageText.thumbnail(url,size:96) }.value
                default: continue
                }
                guard self.generations == current, !Task.isCancelled,let image else {continue}
                let preview = NSImage(cgImage:image,size:.zero)
                if let i = self.clips.firstIndex(where:{$0.row.id == row.row.id}) {self.clips[i].row.thumbnail = preview}
                if let i = self.contentRows.firstIndex(where:{$0.row.id == row.row.id}) {self.contentRows[i].row.thumbnail = preview}
                if let i = self.docs.firstIndex(where:{$0.row.id == row.row.id}) {self.docs[i].row.thumbnail = preview}
                if let i = self.results.firstIndex(where:{$0.row.id == row.row.id}) {
                    self.results[i].row.thumbnail = preview
                    self.paint()
                }
            }
        }
    }

    private func paint() {
        var ui = PanelState()
        if phase != .queue {
            ui.jobCount=jobs.entries.count
            let limit=results.isEmpty ? 3 : 1
            let displayingControl:Bool
            if case .live=selected?.action {displayingControl=true} else {displayingControl=false}
            ui.jobs=jobs.ordered.filter { entry in
                // A completed result already occupies the panel. Keep its
                // entry in ⌘J and leave room for other work in progress.
                entry.stage.active || (selected?.resultText == nil && selected?.row.id != "app-count" &&
                                       !displayingControl && actionList == nil && completedApp == nil)
            }.prefix(limit).map { entry in
                PanelState.Job(id:entry.id,name:entry.name,detail:entry.detail,symbol:entry.stage.icon,active:entry.stage.active)
            }
        }
        let count = selected?.resultText == nil ? PanelState.pageSize : 4
        firstVisible = min(max(0,results.count-count), max(0, selection-count+1, min(firstVisible,selection)))
        ui.rows = results.dropFirst(firstVisible).prefix(count).map(\.row)
        ui.selected = selection - firstVisible
        ui.reviewing = phase == .review
        if ui.reviewing { ui.previewText = previewText }
        if let text=selected?.resultText {
            ui.resultApp=selected?.row.application
            ui.resultTerm=resultTerm
            ui.previewText=text
            ui.footer="↑↓ Read    ↩ \(selected?.row.verb ?? "Copy")    esc Back"
        }
        ui.sheet=sheetPreview
        ui.status = status
        if phase == .completed {ui.resultApp=completedApp}
        ui.busy = panelBusy || (waiting && (filePending || contentPending)) || (phase == .scanning && status.hasPrefix("Reading"))
        ui.inlineAnswer = phase == .search && selected?.row.id=="inline-answer"
        if ui.inlineAnswer {ui.footer="⌘C Copy result"}
        ui.allowJev = phase == .search && (ui.jobs.isEmpty || quantitative) && jevAvailable() && localResultsReady && !panelBusy &&
            query.map { Jev.canSendCommand($0,exactHistory:strongClip) } == true &&
            !basics.contains(where:\.isAppSearch)
        if selected?.row.id=="jev-answer" {
            ui.allowJev=false
            ui.inlineAnswer=results.count==1
            ui.footer=ui.inlineAnswer ? "⌘C Copy result" : "↩ Copy result"
        } else if quantitative && ui.allowJev {ui.footer="Calculate with Jev"}
        if case .sheet = selected?.action {ui.allowJev=false}
        ui.canComplete = selected?.completion != nil
        ui.canGoBack = [.review,.handoff,.choice,.scanning,.queue].contains(phase)
        if let actions=actionList {
            ui.actionFilter="Filter actions in \(actions.name)"
            if phase == .choice {ui.footer="↑↓ Select    ↩ Review    esc Back"}
        }
        if phase == .queue {ui.footer="↑↓ Select    ⌘. Stop    ⇧⌘⌫ Dismiss    esc Back"}
        if phase == .scanning {ui.footer = "Esc  Back to search"}
        if phase == .search, let q = query {
            if let pick = selected {
                switch pick.action {
                case .scanContents:
                    ui.footer = filePending || contentPending ? "Searching this Mac…" :
                        (contentIndex.working ? contentIndex.status : "No matching contents in the index")
                case .clip: ui.footer = "↩ Copy    ⇧⌘⌫ Remove"
                case .file(_,let secure):
                    ui.footer = secure ? "Private · Local authentication" :
                        (ui.canComplete ? "Tab Browse    ⌥↩ Reveal in Finder" : "⌥↩ Reveal in Finder")
                case .emoji: ui.footer = "↩ Copy symbol"
                case .ui(let app,.search):
                    ui.footer = pick.searchFilter?.visibleOnly==true ? "↩ Read the current window only" : "↩ Search \(app.name) in the background    ⌘J Jobs"
                case .ui(_, .browse(let collection)):
                    ui.footer = collection.taskView ? "↩ Read the task list in onebar" : "↩ Read available items without opening conversations"
                case .ui(let app,.message(let target,let body)):
                    ui.allowJev = false
                    if pick.matchedConversation {
                        ui.footer = (target.hasPrefix("#") ? "Channel" : "Person") + " in \(app.name)    ⇥ Complete"
                    } else if !body.isEmpty {
                        ui.footer = "After review, onebar will check the \(target.hasPrefix("#") ? "channel" : "recipient") in \(app.name)"
                    }
                default: break
                }
                if ui.footer.isEmpty, let d = decision, d.strong, d.route == pick.action.route, !ui.canComplete {
                    ui.footer = "Jev · " + d.route.name + (results.count > 1 ? "    ↑↓ Select" : "")
                }
            } else if ui.status.isEmpty {
                if q.focus == .clipboard { ui.status = localResultsReady ? "No matching copies · \(watcher.status)" : "Searching clipboard history…" }
                else if q.focus == .emoji { ui.status = localResultsReady ? "Try another emoji name." : "Finding symbols…" }
                else if q.focus == .file {
                    ui.busy = ui.busy || filePending || contentPending || !localResultsReady
                    ui.status = ui.busy ? "Searching this Mac…" :
                        (q.path == nil ? "No matching files. Try a folder name or a path." : "No matching items in this folder.")
                }
                else { ui.status = "Type an app, file, emoji or action." }
            }
        }
        if phase == .search {
            if let editing {
                ui.draftBar = editing.bar
                ui.allowJev = false
                ui.canGoBack = true
                ui.canComplete = true
                switch editing.active {
                case .app: ui.footer = "⇥  Choose app     esc  Back to command"
                case .recipient: ui.footer = "⇥  Use name     ⇧⇥  Change app     esc  Back"
                case .body: ui.footer = "⇧⇥  Change recipient     esc  Back to command"
                }
            } else if let draft = selected?.message, !draft.body.isEmpty {
                ui.draftBar = DraftBar(app:draft.app?.name ?? "",recipient:draft.recipient,active:nil,appURL:draft.app?.url)
                ui.canComplete = true
                ui.allowJev = false
            }
        }
        if phase == .choice,selected?.message != nil,selected?.included == nil {
            ui.footer = "⇥  Edit message     esc  Back     Picker stays open in the app"
            ui.canComplete = true
        }
        if (phase == .search || phase == .choice) && (editing == nil || editing?.active == .body || selected?.isLookup == true) {
            for i in ui.rows.indices where results[firstVisible+i].needsReference {
                ui.rows[i].verb = "Preview"
            }
            if let selected,selected.isLookup {
                let field = selected.message?.recipient.hasPrefix("#") == true ? "search" : "recipient"
                ui.footer = "Find opens the \(field) field and enters only the name"
            }
            if selected?.needsReference == true {
                ui.allowJev = false
                ui.footer = "↩  Preview the selection before including it"
            }
        }
        if selection < 0 && !results.isEmpty && (phase == .search || phase == .scanning) {
            ui.status = "Matches changed. Select a result to continue."
        } else if results.count > count || selected?.resultText != nil {
            let navigation = ui.footer.isEmpty ? "↑↓ Select" : ui.footer
            ui.footer = "\(selection+1) of \(results.count)    " + navigation
        }
        palette.update(ui)
    }

    private func askJev() {
        guard palette.last.allowJev,phase == .search, editing == nil, selected?.action.route != .message, selected?.needsReference != true,
              let local = query,Jev.canSendCommand(local,exactHistory:strongClip),jevAvailable(),localResultsReady,!panelBusy else { return }
        stopSearch()
        let current = generations
        let math=JevMath(raw.clean) != nil
        panelBusy = true; status = math ? "Interpreting the question with Jev…" : "Asking Jev to pick an action…"; paint()
        let text = raw
        tasks.append(Task { [weak self] in
            guard let self else { return }
            do {
                let d = try await self.router.decide(text:text,local:local,proposals:self.results.map(\.action.route),exactHistory:self.strongClip,explicit:true)
                guard current == self.generations else { return }
                self.changed(text,forced:d)
                if self.palette.last.inlineAnswer {return}
                self.status = math ? "Jev couldn’t identify a calculation. Try a shorter question." : (d.strong ? "Jev · \(d.route.name)" : "Jev found no clear choice. Showing local matches.")
            } catch {
                guard current == self.generations else { return }
                self.panelBusy = false; self.localResultsReady = true
                self.status = "Jev unavailable. Local matches are still available."
            }
            self.paint()
        })
    }

    private func preview(_ pick:Suggestion) {
        guard case .ui(_,let request) = pick.action, let kind = request.reference else {return}
        if phase == .choice,pick.message != nil {reviewPage = (results,selection,status)}
        stopSearch()
        let current = generations
        let source = originalSource
        let read = readSelection
        panelBusy = true; status = "Reading the selection on this Mac…"
        results = [pick];selection = 0
        paint()
        tasks.append(Task { [weak self] in
            do {
                let content:SelectionContent
                if let included = pick.included {content = included}
                else {content = try await read(source,kind)}
                try Task.checkCancellation()
                guard let self,self.generations == current else {return}
                try self.reviewReference(pick,content:content)
            } catch {
                guard let self,self.generations == current,!Task.isCancelled else {return}
                let reason = error as? OnebarError
                self.referenceFailed(error,pick:pick,allowCopy:reason == SelectionContent.unavailable || reason == DesktopProblem.permission || reason == DesktopProblem.unavailable)
            }
        })
    }

    private func reviewReference(_ pick:Suggestion,content:SelectionContent) throws {
        guard case .ui(let app,let request) = pick.action else {throw DesktopProblem.stale}
        let filled = try request.including(content)
        var item = pick
        item.included = content
        item.referenceTemplate = request.draft
        if !item.isLookup {
            item.action = .ui(app,filled)
            item.row.title = Planner.action(filled,app:app).row.title
        }
        item.row.detail = content.summary
        pendingReference = nil
        previewText = filled.draft
        if case .add("task",_) = filled {
            review(item,verb:"Create task",note:"Create in \(app.name) using the current default list.")
            return
        }
        review(item,verb:item.isLookup ? "Find" : "Fill draft",
               note:item.isLookup ? "Only the name goes into the picker. Review the draft again after choosing." :
                       "Review the complete draft for \(app.name). You’ll submit it in the app.")
    }

    private func referenceFailed(_ error:Error,pick:Suggestion,allowCopy:Bool) {
        stopSearch()
        resetRows()
        phase = .handoff
        status = (error as? OnebarError)?.message ?? "Couldn’t verify the selection. Nothing was included."
        if allowCopy {
            pendingReference = pick
            results.append(Suggestion(.useCurrentCopy,100,"explicit-copy","Use current copy",
                                      "Read the clipboard once and preview it here",icon:"doc.on.clipboard",verb:"Preview"))
        }
        if error as? OnebarError == DesktopProblem.permission {
            results.append(Suggestion(.preferences,90,"prefs","onebar Settings","Enable native Accessibility for selected text",icon:"gearshape"))
        }
        paint()
    }

    private func review(_ pick:Suggestion,verb:String,note:String) {
        stopSearch()
        if phase == .choice,(pick.message != nil || actionList != nil),reviewPage == nil {reviewPage = (results,selection,status)}
        phase = .review
        var row = pick
        if case .ui(let app,.message(let name,let body)) = row.action, !body.isEmpty && pick.included == nil {
            row.row.title = "Message \(name.pretty) in \(app.name)"
            row.row.detail = body
            if body.count > 90 {previewText = body;row.row.detail = "Complete draft below"}
        }
        row.row.verb = verb
        results = [row]; selection = 0; status = note
        paint()
    }
    private var needsResults: Bool {
        if phase != .search || moved { return false }
        if selected?.isExactApp == true { return false }
        return !localResultsReady || ((filePending || contentPending) && (selected?.score ?? 0) < 75)
    }
    private func accept() {
        guard !panelBusy else { return }
        if needsResults {
            waiting = true; paint(); return
        }
        guard let pick = selected else { return }
        if let source=pick.contentSource {
            guard source.current else {
                handoff("This file changed. Search again for an updated match.",original:raw,items:[])
                return
            }
            if let time=pick.previewTime {previewFrame(pick,source:source,time:time);return}
            if source.file.revealOnly {reveal();return}
        }
        if phase == .search,let draft = editing,draft.active != .body,!pick.isLookup {
            commitPart();return
        }
        if case .ui(_, .message(let target,_)) = pick.action, target == "#" || target == "@" {return}
        let confirm = phase == .review
        if !confirm {
            if pick.needsReference {preview(pick);return}
            if pick.isLookup {execute(pick);return}
            switch pick.action {
            case .web(let dest) where dest.needsBrowserReview:
                let provider = dest.url.host ?? "the web"
                let browser = catalog.defaultBrowser?.name ?? "your default browser"
                previewText=dest.search
                var row=pick
                row.row.title="Open results in \(browser)"
                row.row.detail="Send the search below to \(provider)"
                review(row,verb:"Open",note:"This search needs a browser. Esc keeps you in onebar.")
                return
            case .event: review(pick,verb:"Add event",note:"Default calendar · No invitations will be sent"); return
            case .ui(_, .message(_,let body)) where !body.isEmpty:
                review(pick,verb:"Fill draft",note:"Review the wording. You’ll send it in the app."); return
            case .ui(let app,.add("task",let title)):
                previewText=title
                var row=pick;row.row.detail="Use the app’s default list"
                review(row,verb:"Create task",note:"Create this task in \(app.name). Only a verified Add Task button can save it.");return
            case .live: review(pick,verb:"Choose",note:"Confirm the visible control before pressing it."); return
            default: break
            }
        }
        switch pick.action {
        case .job(let id): selectJob(id,close:false)
        case .sheet(let request):
            guard request.canSearch else {status="Use at least three characters to match a frame.";paint();return}
            if pick.row.id=="sheet-default",contentFolders.count==1,let root=contentFolders.first {
                queueContents(root,query:request.query,pick:pick,remember:true,sheet:true)
            } else {chooseFolder(contents:true,sheet:request)}
        case .saveSheet(let sheet):saveSheet(sheet)
        case .chooseApp:editPart(.app)
        case .useCurrentCopy:
            guard let original = pendingReference else {return}
            do {try reviewReference(original,content:watcher.currentCopyForPreview())}
            catch {referenceFailed(error,pick:original,allowCopy:false)}
        case .scanContents: chooseFolder(contents:true)
        case .searchFolder: chooseFolder(contents:false)
        case .complete(let value): palette.setText(value)
        case .info(let message): status = message; paint()
        case .askJev: askJev()
        case .preferences: settings()
        case .historyPermission:
            watcher.tick(manual:true); status = watcher.status; paint()
        case .emoji(let glyph),.copy(let glyph): watcher.copy(glyph); dismiss()
        default: execute(pick)
        }
    }
    func rememberFolder(_ folder:URL) -> Bool {
        var locations=searchLocations
        guard locations.include(folder) else {return false}
        if locations != searchLocations {applyLocations(locations,refreshBar:phase != .scanning)}
        return true
    }
    func refreshContents(forgetting folder:URL? = nil) {
        var locations=searchLocations
        if let folder {locations.forget(folder)}
        applyLocations(locations,clear:true)
    }
    func applyLocations(_ locations:SearchLocations,clear:Bool=false,refreshBar:Bool=true) {
        let old=searchLocations
        let revoke = !locations.enabled || old.excluded != locations.excluded ||
            old.included.contains { !locations.included.contains($0) }
        if revoke {
            for job in jobs.entries where job.folder != nil {
                if job.stage.active {jobs.stop(job.id)} else {jobs.remove(job.id)}
            }
        }
        if let folderDefaults {locations.save(folderDefaults)}
        contentIndex.start(locations,clear:clear || revoke)
        guard refreshBar else {return}
        if revoke, displayedFolder != nil || sheetPreview != nil {
            stopSearch();resetRows();raw="";phase = .search
            if palette.visible {palette.replaceText("");paint()}
        } else if palette.visible && (phase == .search || phase == .scanning) {
            changed(raw)
        }
    }
    private func searchContents(_ local:LocalQuery,current:Int,initial:Bool=true) {
        let cache=contentIndex.cache,locations=searchLocations
        let version=contentIndex.revision
        indexGeneration=current
        contentPending=initial
        contentSearch?.cancel()
        contentSearch=Task.detached(priority:.userInitiated) { [weak self] in
            if initial {do {try await Task.sleep(nanoseconds:70_000_000)} catch {return}}
            let hits=await cache.hits(local,locations:locations)
            guard !Task.isCancelled else {return}
            await self?.publishContents(hits,generation:current,version:version)
        }
    }
    private func publishContents(_ hits:[FileHit],generation:Int,version:Int) {
        guard generation==generations,phase == .search,!Task.isCancelled else {return}
        contentSearch=nil
        let refresh=contentPending || contentRows.count != hits.count ||
            zip(contentRows,hits).contains { $0.contentSource != $1.source || $0.row.detail != $1.evidence }
        contentPending=false
        if refresh {
            contentRows=hits.map(\.row)
            merge()
            if phase == .search {preparePreviews(current:generation)}
        }
        if !refresh,hits.isEmpty,case .scanContents=selected?.action {paint()}
        if version != contentIndex.revision,let query,phase == .search,generation==generations {
            searchContents(query,current:generation,initial:false)
        }
    }
    private func chooseFolder(contents:Bool,sheet:SheetRequest? = nil) {
        guard let query=sheet?.query ?? query,let pick=selected else {return}
        if contents {
            guard sheet != nil || !query.contentTerms.isEmpty else {return}
        } else if !Spotlight.offersFolder(query) {return}
        let original = raw
        stopSearch()
        let current = generations
        phase = .working
        palette.hide()
        // AppKit records an opaque bookmark in this app's own defaults even
        // when directoryURL was assigned explicitly. A filename-only search
        // must not change the previous picker location.
        let rootKey = "NSOSPLastRootDirectory"
        let previousRoot = UserDefaults.standard.object(forKey:rootKey)
        folderPickerID &+= 1
        let pickerID = folderPickerID
        let chooser = NSOpenPanel()
        chooser.canChooseDirectories = true; chooser.canChooseFiles = false; chooser.allowsMultipleSelection = false
        chooser.canCreateDirectories = false
        chooser.resolvesAliases = false
        let remember=NSButton(checkboxWithTitle:"Include this folder in future searches",target:nil,action:nil)
        if contents {
            chooser.prompt = "Search Contents"
            chooser.message = "Check this folder once for matching text, scans, images, video frames and subtitles."
            if sheet != nil {
                chooser.prompt="Make Contact Sheet"
                chooser.message="Check local images and sampled video frames. Preview up to 24 matches before saving a new PDF."
            }
            chooser.directoryURL = contentFolders.last ?? FileManager.default.homeDirectoryForCurrentUser
            if searchLocations.enabled {
                chooser.accessoryView=remember
                chooser.isAccessoryViewDisclosed=true
            }
        } else {
            chooser.prompt = "Search Filenames"
            chooser.message = "Choose a local folder. Check names only, up to 2,500 entries and four levels deep. No file contents are read."
            chooser.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        }
        activateForDialog()
        chooser.begin { [weak self] response in
            if !contents || remember.state != .on {
                // The system open panel writes its bookmark after this callback.
                // Restore it once the sheet has closed, unless a new picker opened.
                DispatchQueue.main.asyncAfter(deadline:.now()+0.35) { [weak self] in
                    guard self?.folderPickerID == pickerID else {return}
                    if let previousRoot { UserDefaults.standard.set(previousRoot,forKey:rootKey) }
                    else { UserDefaults.standard.removeObject(forKey:rootKey) }
                }
            }
            guard let self, self.generations == current else {return}
            self.palette.show(original)
            guard response == .OK, let folder = chooser.url else {return}
            self.stopSearch()
            self.resetRows()
            self.phase = .scanning; self.raw = original
            self.status = contents ? "Checking folder…" : "Reading local filenames…"
            self.paint()
            let generation = self.generations
            let scope=self.searchLocations
            guard !scope.isExcluded(folder) else {
                self.status="Excluded from file search. Review Search Options in Settings."
                self.paint()
                return
            }
            if !contents {
                self.tasks.append(Task { [weak self] in
                    let job = Task.detached(priority:.userInitiated) { Spotlight.selectedFolder(folder,query:query,locations:scope) }
                    let scan = await withTaskCancellationHandler(operation:{await job.value},onCancel:{job.cancel()})
                    guard let self,!Task.isCancelled,self.generations == generation,self.phase == .scanning else {return}
                    self.results = scan.matches.map(\.row)
                    self.status = scan.status
                    self.paint()
                })
                return
            }
            let keep=remember.state == .on
            if keep && !self.rememberFolder(folder) {
                self.status="Choose a local folder outside Library and cloud storage.";self.paint();return
            }
            self.queueContents(folder,query:query,pick:pick,remember:keep,sheet:sheet != nil)
        }
    }

    private func queueContents(_ folder:URL,query:LocalQuery,pick:Suggestion,remember:Bool,sheet:Bool) {
        let cache=remember ? contentIndex.cache : ContentCache()
        let scope=searchLocations
        let name=sheet ? "Contact sheet" : "Search "+folder.lastPathComponent
        let key="contents|\(folder.path)|\(sheet)|\(query.raw)"
        enqueue(pick,name:name,key:key,lane:.read,folder:folder) { progress in
            progress("Checking local media…")
            let scan=ContentScan(folder:folder,query:query,cache:cache,mediaOnly:sheet,locations:scope)
            let end=try await scan.run { state in
                await progress("\(state.checked) of \(state.count) checked · \(state.matches.count) found")
            }
            try Task.checkCancellation()
            if sheet {
                progress("Preparing frames…")
                return .contactSheet(try await ContactSheet.make(end.matches,under:folder,limited:end.limited))
            }
            let noun=end.checked==1 ? "file":"files"
            return .files(end.matches,"\(end.matches.count) found · \(end.checked) \(noun) checked"+(end.limited ? " · Limit reached":""))
        }
    }

    private func previewFrame(_ pick:Suggestion,source:ContentReader.Source,time:Double) {
        stopSearch()
        let session=generations,original=raw
        panelBusy=true;status="Loading matching frame…";displayedFolder=source.folder;paint()
        tasks.append(Task { [weak self] in
            let frame=try? await source.preview(at:time,size:1280)
            guard !Task.isCancelled,let self,session==self.generations,self.palette.visible else {return}
            guard let (image,actual)=frame,source.current else {
                self.handoff("Couldn’t verify this frame. Try another match.",original:original,items:[])
                return
            }
            var open=pick
            open.previewTime=nil
            open.row.verb=source.file.revealOnly ? "Reveal" : "Open file"
            self.handoff("Matching frame · "+ContentReader.timestamp(actual ?? time),original:original,items:[open])
            self.sheetPreview=NSImage(cgImage:image,size:.zero)
            self.displayedFolder=source.folder
            self.paint()
        })
    }
    private func saveSheet(_ sheet:ContactSheet) {
        guard !panelBusy else {return}
        stopSearch()
        let generation=generations
        phase = .working;palette.hide()
        let dialog=NSSavePanel()
        dialog.nameFieldStringValue="Contact sheet.pdf"
        dialog.allowedContentTypes=[.pdf]
        dialog.message="Choose a new filename. onebar never overwrites an existing file."
        activateForDialog()
        dialog.begin { [weak self] choice in
            guard let self,generation==self.generations else {return}
            self.phase = .handoff
            self.palette.show(self.raw,notify:false)
            if choice == .OK,let destination=dialog.url {
                do {
                    try sheet.save(to:destination)
                    self.handoff("Saved \(destination.lastPathComponent)",original:"",items:[])
                    self.phase = .completed
                } catch {self.status=(error as? OnebarError)?.message ?? "Couldn’t save this PDF. Try a different name or folder."}
            }
            self.paint()
        }
    }

    private func reveal() {
        guard let pick = selected, case .file(let url,let secure) = pick.action else { return }
        guard pick.contentSource?.current != false else {status="File changed. Search again.";paint();return}
        if secure { accept(); return }
        dismiss()
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
    private func removeClip() {
        if phase == .queue,case .job(let id)=selected?.action {selectJob(id,close:true);return}
        guard let pick = selected, case .clip(let id) = pick.action else { return }
        let vault = watcher.vault
        Task { [weak self] in
            do { try await vault.remove(id); if let self,self.palette.visible { self.changed(self.raw) } }
            catch { self?.status = "Couldn’t remove that copy."; self?.paint() }
        }
    }

    private func jobsChanged() {
        guard palette.visible else {return}
        if phase == .queue {reloadQueue()} else {paint()}
    }
    private func reloadQueue() {
        let id=selected?.row.id
        results=jobs.ordered.map { row in
            let verb=row.stage.active ? "Stop" : row.result == nil ? "Dismiss" : "View"
            return Suggestion(.job(row.id),100,row.id.uuidString,row.name,row.detail,icon:row.stage.icon,verb:verb)
        }
        status=results.isEmpty ? "No queued jobs" : "Queue · This session"
        selection=id.flatMap{key in results.firstIndex{$0.row.id==key}} ?? (id == nil ? 0 : -1)
        paint()
    }
    private func toggleQueue() {
        if phase == .queue {
            if raw.has(#"^(?:show )?(?:onebar )?(?:queue|running jobs|background jobs)$"#) {raw=""}
            palette.setText(raw)
            return
        }
        guard phase != .review else {return}
        followingJob=nil;stopSearch();resetRows()
        phase = .queue;editing=nil
        reloadQueue()
    }
    private func selectJob(_ id:UUID,close:Bool) {
        guard let item=jobs.entry(id) else {return}
        if close {
            if item.stage.active {jobs.stop(id)} else {jobs.remove(id)}
        } else if item.stage.active {
            if phase == .queue {jobs.stop(id)}
            else {
                guard phase != .review else {return}
                toggleQueue()
                selection=results.firstIndex{$0.row.id==id.uuidString} ?? -1;paint()
            }
        } else if item.result != nil {
            guard phase != .review else {return}
            followingJob=nil;editing=nil
            jobs.display(id)
        } else {jobs.remove(id)}
    }
    private func stopJob() {
        if phase == .queue {
            if case .job(let id)=selected?.action {jobs.stop(id)}
        } else if let id=followingJob, palette.last.jobs.contains(where:{$0.id==id && $0.active}) {
            jobs.stop(id)
        } else if jobs.entries.contains(where:{$0.stage.active}) {
            // Typing a new query detaches it from the previous job. Never
            // guess which app operation the user wants to interrupt.
            toggleQueue()
        }
    }
    private func enqueue(_ pick:Suggestion,name:String,key:String,lane:WorkQueue.Lane,folder:URL? = nil,work:@escaping WorkQueue.Operation) {
        let original=raw
        do {
            let id=try jobs.enqueue(name:name,key:key.hashValue,lane:lane,work:work) { [weak self] outcome in
                guard let self,self.palette.visible else {return}
                self.finish(outcome,original:original,pick:pick)
                self.displayedFolder=folder
            }
            stopSearch();resetRows()
            jobs.entry(id)?.folder=folder
            phase = .search;raw="";editing=nil;followingJob=id
            palette.replaceText("")
            paint()
        } catch {
            status=(error as? OnebarError)?.message ?? "Queue unavailable."
            paint()
        }
    }
    private func queueAction(_ pick:Suggestion,in app:DesktopApp,request:UIRequest? = nil) {
        let connect=self.connect
        let reviewed=phase == .review
        if case .add("task",_)=request,!reviewed {return}
        let title=pick.row.title
        let key=app.bundleID+"|"+pick.row.id+"|"+(request?.draft ?? pick.row.detail)
        // Capture the process at the moment of consent. Reopening an app can't
        // redirect a queued command to an unrelated new instance.
        let pinned=usesSystemCatalog ? try? RunningTarget(app) : nil
        let system=usesSystemCatalog
        let lane:WorkQueue.Lane
        if case .browse(let view)=request,!view.taskView {lane = .read}
        else {lane = request == .inspect ? .read : .control}
        enqueue(pick,name:title,key:key,lane:lane) { progress in
            if system {
                guard let pinned else {throw DesktopProblem.inactive}
                try pinned.check()
            }
            progress("Checking \(app.name)…")
            let executor=try await connect(app)
            try Task.checkCancellation()
            if let pinned,executor.expectedPID != pinned.pid {throw DesktopProblem.stale}
            if case .live(_,let node)=pick.action {
                guard reviewed else {throw DesktopProblem.stale}
                return try await executor.pick(node)
            }
            guard let request else {throw DesktopProblem.unavailable}
            switch pick.directory {
            case .lookup:
                guard let name=request.recipient else {throw DesktopProblem.stale}
                return try await executor.lookup(name)
            case .choose(let choice):
                return try await executor.choose(choice,body:request.draft ?? "")
            case nil:
                if case .search=request {progress("Searching \(app.name)…")}
                let outcome=try await executor.run(request,confirmedTask:reviewed,visibleOnly:pick.searchFilter?.visibleOnly==true)
                return pick.searchFilter?.apply(to:outcome) ?? outcome
            }
        }
    }
    private func execute(_ pick:Suggestion) {
        switch pick.action {
        case .ui(let app,let request):queueAction(pick,in:app,request:request);return
        case .live(let app,_):queueAction(pick,in:app);return
        case .event(let event):
            guard phase == .review else {return}
            let writer=events
            enqueue(pick,name:"Calendar event",key:event.summary,lane:.control) { _ in
                try Task.checkCancellation()
                return .prepared(try await writer.save(event))
            }
            return
        default:break
        }
        let original = raw
        stopSearch()
        phase = .working
        editing = nil;pendingReference = nil;previewText = nil;reviewPage = nil
        palette.hide()
        switch pick.action {
        case .open,.ui,.web,.file,.live: dialogOwner = nil
        default: break
        }
        actionTask?.cancel()
        let current = generations
        actionTask = Task { [weak self] in
            guard let self else { return }
            var result = Execution.opened
            do {
                try Task.checkCancellation()
                switch pick.action {
                case .open(let app): try await self.launchApp(app)
                case .web(let dest): result = try await WebRunner.run(dest,defaultBrowser:self.catalog.defaultBrowser)
                case .clip(let id):
                    let clip = try await self.watcher.vault.fetch(id)
                    try Task.checkCancellation()
                    guard self.watcher.restore(clip) else {throw OnebarError("Couldn’t restore this copy.")}
                case .file(let url,let protected):
                    guard pick.contentSource?.current != false,Spotlight.safeToOpen(url) else { throw OnebarError("This file is unavailable or restricted. Use ⌥Return to reveal it in Finder.") }
                    if protected {
                        let verified = try await LAContext().evaluatePolicy(.deviceOwnerAuthentication,localizedReason:"Reveal the private result in Finder")
                        try Task.checkCancellation()
                        if verified { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    } else if !NSWorkspace.shared.open(url) { throw OnebarError("Couldn’t open that file.") }
                default: return
                }
                guard current == self.generations,!Task.isCancelled else {return}
                self.actionTask = nil
                self.finish(result,original:original,pick:pick)
            } catch is CancellationError {
                if current == self.generations { self.actionTask = nil }
            } catch {
                guard current == self.generations,!Task.isCancelled else { return }
                self.actionTask = nil
                let message = (error as? OnebarError)?.message ?? "Couldn’t complete this action. Check the app or its permissions."
                self.finish(.handoff(message,nil),original:original,pick:pick)
            }
        }
    }

    private func finish(_ outcome:Execution,original:String,pick:Suggestion) {
        switch outcome {
        case .contactSheet(let sheet):
            let save=Suggestion(.saveSheet(sheet),100,"save-sheet","Save contact sheet as PDF…",sheet.label,icon:"doc.richtext",verb:"Save As")
            handoff("Contact sheet · Preview",original:original,items:[save])
            sheetPreview=NSImage(data:sheet.pdf)
            paint()
        case .files(let hits,let message):
            handoff(message,original:original,items:hits.map(\.row))
        case .count(let n,let source):
            let unit=n == 1 ? "match" : "matches"
            let title=pick.searchFilter?.visibleOnly==true ? "\(n) visible \(unit)" : "\(n) \(unit) returned"
            let item=Suggestion(.copy(String(n)),100,"app-count",title,source,icon:"number",
                                app:pick.row.application,verb:"Copy")
            handoff("Counted distinct results available to onebar",original:original,items:[item])
        case .matches(let hits,let message):
            let source=pick.row.application
            let items=hits.enumerated().map { index,hit in
                let detail=hit.copyLink?.absoluteString ?? ""
                var item=Suggestion(.copy(hit.copyLink?.absoluteString ?? hit.text),100,"match:"+String(index),hit.excerpt,detail,
                                    icon:"text.quote",app:source,verb:hit.copyLink==nil ? "Copy" : "Copy link")
                item.resultText=hit.text
                return item
            }
            handoff(message,original:original,items:items)
            if case .ui(_, .search(let term))=pick.action {resultTerm=term;paint()}
        case .directory(let choices):
            guard case .ui(let app,.message(_,let body)) = pick.action else {dismiss();return}
            let items = choices.map { choice in
                // The normal draft flow can discover several people too. A
                // new review must include the original selection exactly once.
                var row = Planner.action(.message(person:choice.target,body:pick.referenceTemplate ?? body),app:app)
                row.directory = .choose(choice)
                row.included = pick.included
                row.matchedConversation = true
                row.row.title = choice.target
                row.row.detail = (choice.target.hasPrefix("#") ? "Channel" : "Person") + " · " + app.name
                row.row.verb = body.isEmpty ? "Open" : "Review"
                return row
            }
            handoff("Choose a match from \(app.name)",original:original,items:items)
            phase = .choice;paint()
        case .opened:
            if palette.visible {handoff("Done",original:"",items:[]);phase = .completed;paint()}
            else {dismiss()}
        case .prepared(let note):
            if case .live(let app,_)=pick.action {
                handoff(note,original:original,items:[])
                completedApp=app.url
            } else {handoff(note,original:"",items:[])}
            phase = .completed
            paint()
        case .choose(let options,let query):
            guard case .ui(let app,_) = pick.action else {dismiss();return}
            let items = options.map { node in
                var detail=node.menu.isEmpty ? app.name : "\(app.name) · \(node.menu)"
                if let on=node.checked {detail+=on ? " · On" : " · Off"}
                if let key=node.shortcut {detail+="    "+key.display}
                return Suggestion(.live(app,node),100,"confirm:"+node.id,node.label,detail,app:app.url,verb:"Review")
            }
            handoff("Available in \(app.name)",original:original,items:items)
            if query.isEmpty {
                let actions=ActionList(app:app,items:items)
                actionList=actions
                palette.replaceText("")
                filterActions(actions,text:"")
            } else if items.count == 1, let only = items.first {
                review(only,verb:"Choose",note:"Confirm this control in \(app.name).")
            } else { phase = .choice }
        case .handoff(let message,let draft):
            var rows = [Suggestion]()
            if !pick.isAppSearch,pick.included == nil,let draft, !draft.isEmpty, !Privacy.sensitive(draft) {
                rows.append(Suggestion(.copy(draft),100,"copy","Copy text",draft,icon:"doc.on.doc",verb:"Copy"))
            }
            if message.has(#"Accessibility|\baccess\b|permissions"#) { rows.append(Suggestion(.preferences,90,"prefs","onebar Settings",icon:"gearshape")) }
            if pick.isAppSearch {
                if case .ui(let target,.browse)=pick.action {
                    rows.append(Suggestion(.complete("search \(target.name) for "),100,"topic","Search \(target.name) for a topic",
                                           "Type a phrase to look for",app:target.url,verb:"Edit"))
                }
                var retry=pick
                retry.row.verb="Retry"
                rows.append(retry)
            }
            handoff(message,original:original,items:rows)
        }
    }
    private func handoff(_ message:String,original:String,items:[Suggestion]) {
        if palette.visible {palette.replaceText(original,selectAll:true)}
        else {palette.show(original,notify:false)}
        stopSearch()
        resetRows()
        phase = .handoff; status = message; raw = original
        results = items; paint()
    }
}
