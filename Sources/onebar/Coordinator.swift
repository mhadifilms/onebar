import AppKit
import Foundation
import LocalAuthentication

@MainActor final class Coordinator {
    let palette = Palette()
    let watcher: ClipboardWatcher
    var settings: () -> Void = {}
    var connect: (DesktopApp) async throws -> Executor = { try await Executor.connect($0) }
    var readSelection: (SelectionSource?,SelectionReference) async throws -> SelectionContent = { source,kind in
        guard let source else {throw SelectionContent.unavailable}
        return try await source.read(kind)
    }
    var readContext: (DesktopApp) async throws -> UISnapshot? = { app in
        guard let pid = Desktop.currentPID(app) else {return nil}
        let driver = try await Desktop.transport(app,pid:pid,allowStart:false)
        let view = try await driver.read(menu:[])
        guard view.pid == pid else {throw DesktopProblem.stale}
        return view
    }
    private(set) var catalog = Catalog(apps:[],defaultBrowser:nil)
    private let spotlight = Spotlight()
    private let events: EventSaving
    private let launchApp: @MainActor (DesktopApp) async throws -> Void
    private var generations = 0
    private var tasks = [Task<Void,Never>]()
    private var actionTask: Task<Void,Never>?
    private var previews: Task<Void,Never>?
    private var phase = Phase.search
    private enum Phase { case search, review, choice, handoff, working, scanning, completed }
    private var raw = ""
    private var query: LocalQuery?
    private var results = [Suggestion]()
    private var basics = [Suggestion](), clips = [Suggestion](), docs = [Suggestion](), controls = [Suggestion]()
    private var selection = 0, firstVisible = 0
    private var moved = false, waiting = false, localResultsReady = false
    private var filePending = false
    private var decision: Decision?
    private var status = ""
    private var panelBusy = false
    private var refreshed = Date.distantPast
    private var lastApp: DesktopApp?
    private var originalSource:SelectionSource?
    private var editing:MessageDraft?
    private var pendingReference:Suggestion?
    private var previewText:String?
    private var directoryPage:([Suggestion],Int,String)?
    private var dialogOwner: NSRunningApplication?
    private var folderPickerID = 0

    init(watcher:ClipboardWatcher,catalog:Catalog? = nil,events:EventSaving? = nil,
         launchApp:@escaping @MainActor (DesktopApp) async throws -> Void = { _ = try await Desktop.activate($0) }) {
        self.watcher = watcher
        self.events = events ?? EventWriter()
        self.launchApp = launchApp
        if let catalog { self.catalog = catalog; refreshed = Date() }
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
        spotlight.stop()
        waiting = false; panelBusy = false; filePending = false
    }
    private func resetRows() {
        basics = []; clips = []; docs = []; controls = []; results = []
        decision = nil; query = nil; status = ""
        pendingReference = nil; previewText = nil; directoryPage = nil
        selection = 0; firstVisible = 0; moved = false; localResultsReady = false
    }
    func dismiss(restoringFocus:Bool = true) {
        stopSearch()
        actionTask?.cancel(); actionTask = nil
        resetRows()
        phase = .search; raw = ""; editing = nil; originalSource = nil; lastApp = nil
        palette.hide()
        if restoringFocus {restoreDialogFocus()}
    }
    private func cancel() {
        if phase == .review,let page = directoryPage {
            stopSearch()
            phase = .choice; results = page.0; selection = page.1;status = page.2
            previewText = nil; directoryPage = nil
            paint();return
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
        if editing != nil { updatePart(text) }
        else { changed(text) }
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

    private func changed(_ text:String, forced:Decision? = nil) {
        stopSearch()
        resetRows()
        phase = .search; raw = text; decision = forced
        let current = generations
        let typed = text.clean
        guard !typed.isEmpty else { paint(); return }
        guard typed.count < 1700 else { status = "Use a shorter search."; paint();return }
        let catalog = catalog
        let route:Route? = forced?.strong == true ? forced?.route : nil
        var local = LocalQuery(typed,catalog:catalog,suggested:route)
        if local.kind == nil { local.kind = forced?.kind }
        query = local
        basics = Planner(catalog:catalog).suggestions(typed,local:local,hint:route)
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
        let legacy = olderHistory(local)
        if let legacy { basics.append(legacy) }
        if local.focus == .clipboard && watcher.paused {
            basics.append(Suggestion(.preferences,20,"historySettings","Clipboard history is off",
                                     "Turn on Remember copies on this Mac in Settings",icon:"doc.on.clipboard",verb:"Settings"))
        } else if local.focus == .clipboard && watcher.needsAccess {
            basics.append(Suggestion(.historyPermission,27,"historyPermission","Allow onebar to read new copies",watcher.status,icon:"lock.open",verb:"Allow"))
        }
        let command = basics.contains { $0.score >= 124 && [.web,.control,.task,.question,.event,.message].contains($0.action.route) }
        let history = !local.privateQuery && local.focus != .emoji && local.focus != .file &&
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
                            let title = c.title.isEmpty ? "Copied image" : c.title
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
            filePending = true
            tasks.append(Task { [weak self] in
                do { try await Task.sleep(nanoseconds:105_000_000) } catch {return}
                guard let self,self.generations == current else { return }
                self.spotlight.search(local) { [weak self] hits in
                    guard let self, self.generations == current else { return }
                    self.filePending = self.spotlight.running
                    self.docs = hits.map(\.row)
                    if !self.filePending, hits.isEmpty, Spotlight.offersFolder(local) {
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
        if local.canAskJev && !basics.contains(where:\.needsReference) && forced == nil && typed.count > 6 && typed.count <= 420 &&
           typed.words.count >= 2 && UserDefaults.standard.bool(forKey:Jev.enabledKey) && Jev.available {
            tasks.append(Task { [weak self] in
                do { try await Task.sleep(nanoseconds:460_000_000) } catch { return }
                    guard let self,self.generations == current,!self.moved,self.selected?.action.route != .message else { return }
                do {
                    let answer = try await Jev.shared.decide(text:typed,local:local,
                        proposals:self.results.map(\.action.route),exactHistory:self.strongClip,explicit:false)
                    guard self.generations == current, !self.moved, self.selected?.action.route != .message else { return }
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
    private func olderHistory(_ local:LocalQuery) -> Suggestion? {
        guard !local.privateQuery,local.focus != .emoji,local.focus != .file else { return nil }
        let looksCopied = local.raw.has(#"(?i)\b(?:i (?:grabbed|sent|saved)|(?:is|was|are|were) (?:so |really )?[\p{L}]+)$"#)
        let explicitAction = basics.contains { $0.score >= 115 && $0.action.route != .clipboard }
        let pref = local.focus == .clipboard || (!explicitAction && (looksCopied || decision?.quoted == true))
        guard pref, let manager = UserDefaults.standard.string(forKey:"historyApplication"),
              let app = catalog.apps.first(where:{$0.bundleID == manager}) else { return nil }
        var row = Planner.action(.history(local.legacyPhrase),app:app,score:pref ? 61 : 18)
        if let shortcut = UserDefaults.standard.string(forKey:"olderShortcut") {
            if Desktop.needsDirectAccess(app) {
                row.row.title = "Press \(shortcut) for earlier copies in \(app.name)"
                row.row.detail = local.legacyPhrase.isEmpty ? "Automatic filtering needs Accessibility" : "Filter by “" + local.legacyPhrase + "”"
                row.row.verb = "Options"
            } else {
                row.row.detail = "\(app.name)  \(shortcut)  ·  " + (local.legacyPhrase.isEmpty ? "Earlier copies" : local.legacyPhrase)
            }
        }
        return row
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
                        ? Grounding.rank(focus,from:view.controls.filter(Grounding.canOffer),frame:view.frame,maximum:5) : []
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
                    Suggestion(.live(app,match.node),focus.isEmpty ? 103 : min(148,46+match.score),
                               "live:\(match.node.id)",match.node.label,"\(app.name) · Visible control",app:app.url,verb:"Review",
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
        var list = basics.filter { !hasConversation || !$0.isLookup } + clips + docs + controls
        if controls.contains(where:{$0.isLookup}),editing == nil {
            list.removeAll { row in row.message?.body.isEmpty == true && !row.matchedConversation && !row.isLookup }
        }
        // Avoid flashing (or selecting) a generic web fallback while local
        // matches are still being assembled. Explicit web actions stay instant.
        if !localResultsReady {
            list.removeAll { $0.action.route == .web && $0.score < 40 }
        }
        if !controls.isEmpty {
            list.removeAll { row in
                if case .ui(_, .message(let name,_)) = row.action {return name == "#" || name == "@"}
                return false
            }
        }
        if let local = query, decision?.quoted == true && !list.contains(where: {$0.row.id.contains("Look in older")}),
           let older = olderHistory(local) {list.append(older)}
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
            if !results.isEmpty {accept()} else {paint()}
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
        let count = PanelState.pageSize
        firstVisible = min(max(0,results.count-count), max(0, selection-count+1, min(firstVisible,selection)))
        ui.rows = results.dropFirst(firstVisible).prefix(count).map(\.row)
        ui.selected = selection - firstVisible
        ui.reviewing = phase == .review
        if ui.reviewing { ui.previewText = previewText }
        ui.status = status
        ui.busy = panelBusy || (waiting && filePending) || (phase == .scanning && status.hasPrefix("Reading"))
        ui.allowJev = phase == .search && query?.canAskJev == true && Jev.available && !panelBusy
        ui.canComplete = selected?.completion != nil
        ui.canGoBack = [.review,.handoff,.choice,.scanning].contains(phase)
        if phase == .scanning {ui.footer = "Esc  Back to search"}
        if phase == .search, let q = query {
            if let pick = selected {
                switch pick.action {
                case .clip: ui.footer = "↩ Copy    ⇧⌘⌫ Remove"
                case .file(_,let secure):
                    ui.footer = secure ? "Private · Local authentication" :
                        (ui.canComplete ? "Tab Browse    ⌥↩ Reveal in Finder" : "⌥↩ Reveal in Finder")
                case .emoji: ui.footer = "↩ Copy symbol"
                case .ui(let app,.message(let target,let body)):
                    ui.allowJev = false
                    if pick.matchedConversation {
                        ui.footer = (target.hasPrefix("#") ? "Channel" : "Person") + " in \(app.name)    ⇥ Complete"
                    } else if !body.isEmpty {
                        ui.footer = "After review, onebar will check the \(target.hasPrefix("#") ? "channel" : "recipient") in \(app.name)"
                    }
                case .ui(_, .history): ui.footer = "Older copies · \(watcher.status)"
                default: break
                }
                if ui.footer.isEmpty, let d = decision, d.strong, d.route == pick.action.route, !ui.canComplete {
                    ui.footer = "Jev · " + d.route.name + (results.count > 1 ? "    ↑↓ Select" : "")
                }
            } else if ui.status.isEmpty {
                if q.focus == .clipboard { ui.status = localResultsReady ? "No matching copies · \(watcher.status)" : "Searching clipboard history…" }
                else if q.focus == .emoji { ui.status = localResultsReady ? "Try another emoji name." : "Finding symbols…" }
                else if q.focus == .file { ui.status = filePending ? "Searching this Mac…" :
                    (q.path == nil ? "No matching files. Try a folder name or a path." : "No matching items in this folder.") }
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
        if selection < 0 && !results.isEmpty {
            ui.status = "Matches changed. Select a result to continue."
        } else if results.count > count {
            let navigation = ui.footer.isEmpty ? "↑↓ Select" : ui.footer
            ui.footer = "\(selection+1) of \(results.count)    " + navigation
        }
        palette.update(ui)
    }

    private func askJev() {
        guard phase == .search, editing == nil, selected?.action.route != .message, selected?.needsReference != true,
              let local = query, local.canAskJev, Jev.available, !panelBusy else { return }
        stopSearch()
        let current = generations
        panelBusy = true; status = "Asking Jev to pick an action…"; paint()
        let text = raw
        tasks.append(Task { [weak self] in
            guard let self else { return }
            do {
                let d = try await Jev.shared.decide(text:text,local:local,proposals:self.results.map(\.action.route),exactHistory:self.strongClip,explicit:true)
                guard current == self.generations else { return }
                self.changed(text,forced:d)
                self.status = d.strong ? "Jev · \(d.route.name)" : "Jev found no clear choice. Showing local matches."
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
        if phase == .choice,pick.message != nil {directoryPage = (results,selection,status)}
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
        if phase == .choice,pick.message != nil,directoryPage == nil {directoryPage = (results,selection,status)}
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
        return !localResultsReady || (filePending && (selected?.score ?? 0) < 60)
    }
    private func accept() {
        guard !panelBusy else { return }
        if needsResults {
            waiting = true; paint(); return
        }
        guard let pick = selected else { return }
        if phase == .search,let draft = editing,draft.active != .body,!pick.isLookup {
            commitPart();return
        }
        if case .ui(_, .message(let target,_)) = pick.action, target == "#" || target == "@" {return}
        let confirm = phase == .review
        if !confirm {
            if pick.needsReference {preview(pick);return}
            if pick.isLookup {execute(pick);return}
            switch pick.action {
            case .event: review(pick,verb:"Add event",note:"Default calendar · No invitations will be sent"); return
            case .ui(_, .message(_,let body)) where !body.isEmpty:
                review(pick,verb:"Fill draft",note:"Review the wording. You’ll send it in the app."); return
            case .live: review(pick,verb:"Choose",note:"Confirm the visible control before pressing it."); return
            default: break
            }
        }
        switch pick.action {
        case .chooseApp:editPart(.app)
        case .useCurrentCopy:
            guard let original = pendingReference else {return}
            do {try reviewReference(original,content:watcher.currentCopyForPreview())}
            catch {referenceFailed(error,pick:original,allowCopy:false)}
        case .scanImages: chooseFolder(captions:true)
        case .searchFolder: chooseFolder(captions:false)
        case .ui(let app,.history(let phrase)) where Desktop.needsDirectAccess(app):
            var options = [Suggestion(.preferences,100,"prefs","onebar Settings","Enable Accessibility for automatic filtering",icon:"gearshape",verb:"Settings")]
            if !phrase.isEmpty {
                options.append(Suggestion(.copy(phrase),90,"copy-filter","Copy search text",phrase,icon:"doc.on.doc",verb:"Copy"))
            }
            stopSearch(); phase = .handoff; selection = 0
            status = pick.row.title; results = options; paint()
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
    private func chooseFolder(captions:Bool) {
        guard let query else {return}
        if captions {
            guard !query.privateQuery,query.kind == "image",query.exactPhrase != nil else {return}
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
        if captions {
            chooser.prompt = "Read Image Text"
            chooser.message = "Read up to 150 local images. First use can take longer while macOS prepares text recognition. onebar won’t save the text."
            chooser.directoryURL = UserDefaults.standard.url(forKey:"imageSearchFolder") ??
                FileManager.default.urls(for:.picturesDirectory,in:.userDomainMask).first
        } else {
            chooser.prompt = "Search Filenames"
            chooser.message = "Choose a local folder. Check names only, up to 2,500 entries and four levels deep. No file contents are read."
            chooser.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        }
        activateForDialog()
        chooser.begin { [weak self] response in
            if !captions {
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
            self.status = captions ? "Reading images on this Mac…" : "Reading local filenames…"
            self.paint()
            let generation = self.generations
            if !captions {
                self.tasks.append(Task { [weak self] in
                    let job = Task.detached(priority:.userInitiated) { Spotlight.selectedFolder(folder,query:query) }
                    let scan = await withTaskCancellationHandler(operation:{await job.value},onCancel:{job.cancel()})
                    guard let self,!Task.isCancelled,self.generations == generation,self.phase == .scanning else {return}
                    self.results = scan.matches.map(\.row)
                    self.status = scan.status
                    self.paint()
                })
                return
            }
            UserDefaults.standard.set(folder,forKey:"imageSearchFolder")
            self.tasks.append(Task { [weak self] in
                do { try await Task.sleep(nanoseconds:2_500_000_000) } catch { return }
                guard let self, self.generations == generation,self.phase == .scanning,
                      self.status == "Reading images on this Mac…" else {return}
                self.status = "Reading the first image… macOS may need a minute to prepare."
                self.paint()
            })
            let task = Task.detached(priority:.userInitiated) { [weak self] in
                do {
                    try await ImageScan(folder:folder,query:query).run { [weak self] progress in
                        await self?.scanned(progress,generation:generation)
                    }
                } catch is CancellationError {} catch {
                    await self?.scanFailed(generation)
                }
            }
            self.tasks.append(task)
        }
    }
    private func scanned(_ progress:ImageScan.Progress,generation:Int) {
        guard phase == .scanning,generation == generations else {return}
        results = progress.matches.map(\.row)
        if progress.done {
            let heading = results.isEmpty ? "No caption match" : "\(results.count) found"
            let label = progress.checked == 1 ? "image" : "images"
            status = "\(heading) · \(progress.checked) \(label) checked" + (progress.limited ? " · Limit reached" : "")
        } else {status = "Reading \(progress.checked) of \(progress.count) images on this Mac…"}
        paint()
    }
    private func scanFailed(_ generation:Int) {
        guard phase == .scanning,generation == generations else {return}
        status = "Choose a local folder of readable images."; paint()
    }

    private func reveal() {
        guard let pick = selected, case .file(let url,let secure) = pick.action else { return }
        if secure { accept(); return }
        dismiss()
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
    private func removeClip() {
        guard let pick = selected, case .clip(let id) = pick.action else { return }
        let vault = watcher.vault
        Task { [weak self] in
            do { try await vault.remove(id); if let self,self.palette.visible { self.changed(self.raw) } }
            catch { self?.status = "Couldn’t remove that copy."; self?.paint() }
        }
    }
    private func execute(_ pick:Suggestion) {
        let original = raw
        stopSearch()
        phase = .working
        editing = nil;pendingReference = nil;previewText = nil;directoryPage = nil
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
                case .event(let event): result = .prepared(try await self.events.save(event))
                case .clip(let id):
                    let clip = try await self.watcher.vault.fetch(id)
                    try Task.checkCancellation()
                    guard self.watcher.restore(clip) else {throw OnebarError("Couldn’t restore this copy.")}
                case .file(let url,let protected):
                    guard Spotlight.safeToOpen(url) else { throw OnebarError("This file is unavailable or restricted. Use ⌥Return to reveal it in Finder.") }
                    if protected {
                        let verified = try await LAContext().evaluatePolicy(.deviceOwnerAuthentication,localizedReason:"Reveal the private result in Finder")
                        try Task.checkCancellation()
                        if verified { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    } else if !NSWorkspace.shared.open(url) { throw OnebarError("Couldn’t open that file.") }
                case .ui(let app,let request):
                    do {
                        let executor = try await self.connect(app)
                        try Task.checkCancellation()
                        switch pick.directory {
                        case .lookup:
                            guard let name = request.recipient else {throw DesktopProblem.stale}
                            result = try await executor.lookup(name)
                        case .choose(let choice):
                            result = try await executor.choose(choice,body:request.draft ?? "")
                        case nil:result = try await executor.run(request)
                        }
                    } catch let e as OnebarError {
                        if case .history = request, let shortcut = UserDefaults.standard.string(forKey:"olderShortcut") {
                            result = .handoff("Press \(shortcut) for earlier copies in \(app.name).",self.query?.legacyPhrase)
                        } else { result = .handoff(e.message,e == DesktopProblem.unverified || pick.included != nil || pick.isLookup ? nil : request.draft) }
                    }
                case .live(let app,let node):
                    let robot = try await Executor.connect(app)
                    result = try await robot.pick(node)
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
        case .opened: dismiss()
        case .prepared(let note):
            if case .event = pick.action {
                handoff(note,original:original,items:[])
                phase = .completed
                paint()
                let current = generations
                tasks.append(Task { [weak self] in
                    try? await Task.sleep(nanoseconds:2_500_000_000)
                    if self?.generations == current { self?.dismiss() }
                })
            } else { dismiss() }
        case .choose(let options,_):
            guard case .ui(let app,_) = pick.action else {dismiss();return}
            let items = options.prefix(6).map { node in
                Suggestion(.live(app,node),100,"confirm:"+node.id,node.label,node.menu.isEmpty ? app.name : "\(app.name) · \(node.menu)",app:app.url,verb:"Review")
            }
            handoff("Available in \(app.name)",original:original,items:items)
            if items.count == 1, let only = items.first {
                review(only,verb:"Choose",note:"Confirm this control in \(app.name).")
            } else { phase = .choice }
        case .handoff(let message,let draft):
            var rows = [Suggestion]()
            if pick.included == nil,let draft, !draft.isEmpty, !Privacy.sensitive(draft) {
                rows.append(Suggestion(.copy(draft),100,"copy","Copy text",draft,icon:"doc.on.doc",verb:"Copy"))
            }
            if message.has(#"Accessibility|access|permissions"#) { rows.append(Suggestion(.preferences,90,"prefs","onebar Settings",icon:"gearshape")) }
            handoff(message,original:original,items:rows)
        }
    }
    private func handoff(_ message:String,original:String,items:[Suggestion]) {
        palette.show(original,notify:false)
        stopSearch()
        resetRows()
        phase = .handoff; status = message; raw = original
        results = items; paint()
    }
}
