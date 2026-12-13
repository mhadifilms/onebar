import AppKit

/// A row can survive a wait in the palette. Its original window must too.
struct WindowIdentity:Equatable,Sendable {
    let pid:pid_t
    let window:String
    let title:Int
    init(_ state:UISnapshot) {pid=state.pid;window=state.window;title=state.label.hashValue}
    func matches(_ state:UISnapshot) -> Bool {
        pid == state.pid && window == state.window && title == state.label.hashValue
    }
}

/// Propagate structural evidence, never the text of a surrounding document.
struct FormScope:Equatable,Sendable {
    var search:String?
    var task:String?
    var results:String?
    // Only an explicitly named completion list inside the search form can
    // host a pressable "Search for <query>" row. Never promote a document
    // link, a chat message, or an arbitrary list item to a submit button.
    var suggestions:String?
    var inList=false
    var resultRow:String?
    var navigation=false
    var collection:String?
    var dialog:String?
    var optionOwner:String?
    private static let taskForms:Set<String> = ["add task","new task","create task","quick add","add a task","new task form"]
    func children(_ role:String,_ label:String,id:String,subrole:String = "") -> Self {
        if subrole=="AXApplicationDialog" {
            return Self(task:Self.taskForms.contains(label.norm) ? id:nil,dialog:id)
        }
        var next=self
        if results != nil {
            if resultRow==nil {next.resultRow=id}
            else if optionOwner==nil && dialog != nil {next.optionOwner=id}
            return next
        }
        if suggestions != nil {return self}
        if subrole.hasPrefix("AXLandmark") {
            next.navigation = subrole=="AXLandmarkNavigation" && !inList && search==nil && task==nil
        } else if role=="AXToolbar" || role=="AXTabGroup" ||
            (role=="AXGroup" && ["navigation","sidebar","main navigation","views"].contains(label.norm)) {
            next.navigation = !inList
        } else if ["AXList","AXTable","AXOutline"].contains(role) {
            next.collection=id
            next.navigation=navigation && role=="AXList" && !inList
        } else if ["AXWebArea","AXRow","AXCell","AXMenu","AXOption","AXListItem"].contains(role) {
            next.navigation=false
        }
        if ["AXRow","AXCell","AXOption","AXList","AXTable","AXOutline","AXListItem"].contains(role) {
            next.inList=true
        }
        guard ["AXGroup","AXSheet","AXDialog","AXToolbar","AXList","AXTable","AXOutline","AXScrollArea","AXSplitGroup","AXTabGroup"].contains(role) else {
            if ["AXRow","AXCell","AXOption","AXMenu","AXWebArea"].contains(role) {next.search=nil;next.task=nil}
            return next
        }
        let name=label.norm
        if let search, ["AXList","AXTable","AXOutline"].contains(role),
           ["suggestions","search suggestions","search completions"].contains(name) {
            return Self(suggestions:search)
        }
        if ["search","find","filter","search bar","search dialog","search form"].contains(name) {
            return Self(search:id)
        }
        if Self.taskForms.contains(name) {
            return Self(task:id,dialog:dialog)
        }
        if Self.isResults(label) {
            return Self(results:id,dialog:dialog)
        }
        if ["AXSheet","AXDialog"].contains(role) {return Self()}
        if ["AXList","AXTable","AXOutline"].contains(role) {next.task=nil;next.search=nil}
        return next
    }

    static func isResults(_ label:String) -> Bool {
        label.has(#"^(?:(?:(?:messages?|tasks?|files?|documents?|links?|people|notes?) )?(?:search |filter )?results?(?:\s+(?:for|matching)\b.*|\s*\(\d+\)|,?\s+page\s+\d+(?:\s+of\s+[\d,]+)?)?|[\d,]+ (?:search )?(?:matches|results))$"#)
    }
}

extension UISnapshot {
    /// An application switcher can mix results with actions. The only
    /// supported operation here is a live filter. Never select an option.
    func linkedFilter(value:String) -> UIControl? {
        guard inputs.count==1,let field=inputs.first,field.role=="AXComboBox",
              let dialog=field.form.dialog,let linked=field.linkedList,
              field.label.has(#"^search\b"#), !field.label.has(#"\b(?:passwords?|address|terminal|script|prompt|message|chat|url|replace|web|run|execute)\b"#),
              field.form.search==nil,field.form.task==nil,field.form.results==nil,!field.form.inList,
              field.scope == .none,field.link==nil,!field.truncated,field.value==value,
              containsVisible(field) else {return nil}
        let lists=controls.filter { $0.id==linked && $0.form.dialog==dialog && $0.role=="AXList" &&
            $0.form.results==nil && !$0.form.inList && $0.enabled && !$0.truncated &&
            FormScope.isResults($0.label) && containsVisible($0) }
        return lists.count==1 ? field : nil
    }

    func linkedMatches(_ query:String,field:UIControl) -> [AppHit] {
        guard let list=field.linkedList,let dialog=field.form.dialog else {return []}
        let groups=Set(controls.compactMap { n -> String? in
            guard n.parentID==list,n.form.results==list,n.form.dialog==dialog,n.role=="AXGroup",
                  !n.pressed,!n.editable,!n.truncated,
                  n.label.has(#"^(?:tasks|projects|files|documents|notes|messages|people|channels|contacts|links)(?:\s*\(\d+\))?$"#)
                else {return nil}
            return n.id
        })
        guard !groups.isEmpty else {return []}
        var seen=Set<String>(),rows=[AppHit]()
        for n in controls where n.form.dialog==dialog && n.form.results==list && n.form.resultRow==n.parentID &&
            groups.contains(n.parentID ?? "") && ["AXStaticText","AXRow","AXListItem","AXCell"].contains(n.role) {
            guard let hit=AppHit(n,terms:query.words),seen.insert(hit.text).inserted else {continue}
            rows.append(hit)
            if rows.count>=LocalQuery.matchLimit {break}
        }
        return rows
    }

    // A web app can split the heading at a bold span. Only adjacent siblings
    // inside the same search panel qualify. Message text is never a heading.
    func resultHeaders() -> [(panel:String,query:String)] {
        var headers=[(String,String)]()
        for n in controls where n.form.search != nil && !n.editable && !n.truncated &&
            ["AXStaticText","AXHeading"].contains(n.role) && !n.form.inList && containsVisible(n) {
            guard let panel=n.form.search else {continue}
            if let value=n.label.captures(#"^(?:search )?results for:?\s+(.+)$"#)?[1] {
                headers.append((panel,value.replacing(#"^["“](.*)["”]$"#,with:"$1")))
            } else if n.label.clean.has(#"^(?:search )?results for:?$"#),let parent=n.parentID,let i=n.childIndex,
                      let other=controls.first(where:{$0.parentID==parent && $0.childIndex==i+1}),
                      other.form.search==panel,other.role=="AXStaticText",!other.truncated,!other.editable,
                      abs(n.rect.midY-other.rect.midY)<=5,abs(n.rect.maxX-other.rect.minX)<=24,
                      containsVisible(other),!other.label.clean.isEmpty {
                headers.append((panel,other.label.clean.replacing(#"^["“](.*)["”]$"#,with:"$1")))
            }
        }
        return headers
    }

    func reportsNoResults(for query:String) -> Bool {
        let headers=resultHeaders()
        guard headers.count==1,let header=headers.first,header.query==query.clean else {return false}
        let panel=controls.filter { $0.form.search==header.panel && !$0.form.inList && !$0.editable && containsVisible($0) }
        return !panel.contains(where: { FormScope.isResults($0.label) && ["AXList","AXTable","AXOutline"].contains($0.role) }) &&
            panel.contains(where: { $0.isEmptySearchNotice })
    }

    // Some apps retire the search editor when they switch to a results
    // view. The new scope must name exactly this query and own the rows.
    func resultScope(for query:String) -> String? {
        var ids=Set<String>()
        let headers=resultHeaders()
        if headers.count==1,let header=headers.first,header.query==query.clean {
            for list in controls where ["AXList","AXTable","AXOutline","AXScrollArea","AXGroup"].contains(list.role) &&
                !list.truncated && list.form.search==header.panel && FormScope.isResults(list.label) && containsVisible(list) {
                if let phrase=list.label.captures(#"^.*?results? (?:for|matching)\s+(.+)$"#)?[1],
                   phrase.replacing(#"^["“](.*)["”]$"#,with:"$1") != query.clean {continue}
                ids.insert(list.id)
            }
        }
        for n in controls where !n.truncated && !n.editable && n.menu.isEmpty &&
            ["AXGroup","AXList","AXTable","AXOutline","AXHeading"].contains(n.role) {
            guard let value=n.label.captures(#"^(?:search )?results for\s*:?\s*(.+)$"#)?[1],
                  value.replacing(#"^["“](.*)["”]$"#,with:"$1")==query.clean,containsVisible(n) else {continue}
            if n.role=="AXHeading" {
                if let owner=n.form.results {ids.insert(owner)}
            } else {ids.insert(n.id)}
        }
        return ids.count==1 ? ids.first : nil
    }
    func containsVisible(_ n:UIControl) -> Bool {
        n.menu.isEmpty && !n.rect.isEmpty && n.rect.intersects(frame) && controls.contains(n)
    }
    func stableField(_ old:UIControl,value:String) -> UIControl? {
        let matches=inputs.filter { n in
            n.role == old.role && n.label == old.label && n.value.clean == value.clean && !n.truncated &&
            (n.id == old.id || n.rect == old.rect) && containsVisible(n) &&
            n.inSearchGroup == old.inSearchGroup && n.form.task == old.form.task &&
            (old.form.search == nil) == (n.form.search == nil)
        }
        return matches.count == 1 ? matches[0] : nil
    }
}

/// When a completed search is reopened, some apps prefill its exact query.
/// Only replace this value if we opened the popup ourselves, from a verified
/// results screen in this same window. A pre-existing editor is never eligible.
struct CompletedSearch:Equatable {
    let origin:WindowIdentity
    let term:String

    init?(_ state:UISnapshot,launcher:UIControl) {
        guard !state.inputs.contains(where:\.isSearchInput),
              let prior=launcher.label.captures(#"^search:\s+(.+)$"#)?[1],
              !Privacy.sensitive(prior),Grounding.transferable(prior),
              state.resultHeaders().map(\.query)==[prior],
              state.resultScope(for:prior) != nil || state.reportsNoResults(for:prior),
              state.searchLauncher==launcher else {return nil}
        term=prior
        origin=WindowIdentity(state)
    }

    func canReplace(_ field:UIControl,in state:UISnapshot) -> Bool {
        guard origin.matches(state),field.form.search != nil,field.focused,field.isSearchInput,
              !field.truncated,field.value==term,state.inputs.count==1,
              let submission=Submission.make(.search,field:field,text:term,in:state),
              submission.button?.form.suggestions != nil else {return false}
        return true
    }
}

/// A submission is deliberately separate from .click and .type. No transport
/// receives a generic keystroke or a second attempt at a form submission.
struct Submission:Equatable,Sendable {
    enum Purpose:Sendable { case search,task }
    let purpose:Purpose
    let field:UIControl
    let button:UIControl?
    let text:String
    static func make(_ purpose:Purpose,field:UIControl,text:String,in s:UISnapshot) -> Self? {
        guard !text.clean.isEmpty, Grounding.transferable(text),!Privacy.sensitive(text),
              field.enabled,field.editable,field.value.clean == text.clean,!field.truncated,s.containsVisible(field),
              !s.inputs.contains(where:{$0.focused && $0.id != field.id}) else {return nil}
        switch purpose {
        case .task:
            guard let group=field.form.task,field.isTaskName,
                  s.inputs.filter({$0.isTaskName && $0.form.task == group}).count == 1,
                  !s.inputs.contains(where:{$0.form.task == group && $0.id != field.id && !$0.isBlank}) else {return nil}
            let buttons=s.controls.filter { $0.form.task == group && $0.role == "AXButton" &&
                ["add task","create task","add a task"].contains($0.label.clean.folded) && s.containsVisible($0) }
            guard buttons.count == 1, let button=buttons.first,button.enabled,button.pressed else {return nil}
            return Self(purpose:.task,field:field,button:button,text:text)
        case .search:
            guard field.isSearchInput, field.focused || field.isNativeSearch || field.form.search != nil,
                  s.inputs.filter({$0.isSearchInput && s.containsVisible($0)}).count == 1 else {return nil}
            let labels=["search","find","show results","view results","search all"]
            let matches=s.controls.filter { n in
                guard n.id != field.id, n.form.results == nil, n.menu.isEmpty, !n.editable,
                      ["AXButton","AXStaticText","AXLink","AXGroup","AXRow","AXOption"].contains(n.role),
                      !n.truncated,s.containsVisible(n) else {return false}
                let scoped = field.form.search != nil && n.form.search == field.form.search
                if let owner=field.form.search,n.form.suggestions==owner,field.focused,
                   let phrase=n.label.captures(#"^search for:?\s+(.+)$"#)?[1] {
                    return phrase == text.clean || phrase == "“\(text.clean)”" || phrase == "\"\(text.clean)\""
                }
                if n.role == "AXButton",scoped,labels.contains(n.label.clean.folded) {return true}
                guard scoped || (field.focused && n.form.search == nil && field.form.search == nil && n.role == "AXButton") else {return false}
                guard let phrase=n.label.captures(#"^(?:show|view|see) (?:all )?(?:search )?results for\s*:?\s*(.+)$"#)?[1] else {return false}
                let value=phrase.replacing(#"\s+(?:↵|↩|enter|return)$"#).replacing(#"^["“](.*)["”]$"#,with:"$1")
                return value == text.clean
            }
            if matches.count==1,let button=matches.first,button.enabled,button.pressed {
                return Self(purpose:.search,field:field,button:button,text:text)
            }
            guard matches.isEmpty,field.canConfirm,field.isNativeSearch,
                  !field.expanded,!s.controls.contains(where:{$0.role == "AXOption" && s.containsVisible($0)}) else {return nil}
            return Self(purpose:.search,field:field,button:nil,text:text)
        }
    }
    func valid(in s:UISnapshot) -> Bool {
        Self.make(purpose,field:field,text:text,in:s)==self
    }
}

extension UIControl {
    var isEmptySearchNotice:Bool {
        !editable && !truncated && ["AXHeading","AXStaticText","AXStatusItem","AXText"].contains(role) &&
        label.clean.has(#"^(?:no (?:matching )?(?:search )?(?:results|matches)(?: found)?|nothing (?:found|turned up)|0 (?:search )?(?:results|matches))[.!]?$"#)
    }
    var isTaskName:Bool {
        editable && ["task name","task title","new task name","new task title","enter a task","what needs to be done"].contains(key)
    }
    var isSearchInput:Bool {
        guard enabled, editable,menu.isEmpty,form.task == nil,form.results == nil,form.suggestions==nil,scope == .none,
              !label.has(#"\b(?:send|chat|address|passwords?|commands?|replace|prompt|terminal|script|enter url|or type|compose)\b"#) else {return false}
        if role == "AXComboBox" && key == "query" {return focused && inSearchGroup}
        return (isNativeSearch && label.clean.isEmpty) || label.has(#"^(?:search|filter|find|look up)(?:\b.*)?$"#)
    }
}

/// Distinguish the general command from a search scoped to the current
/// document, or from a row-level add button. Do not guess among tied peers.
extension UISnapshot {
    // Some sidebars wrap their search button in a pressable, identically
    // named list item. The inner button then looks like a submit button.
    // Require the actual navigation list, wrapper and sole control together.
    private func searchNavigationItem(_ n:UIControl) -> Bool {
        guard n.form.navigation, n.role=="AXGroup",n.key=="search",
              let list=n.form.collection,list==n.parentID,
              controls.contains(where:{$0.id==list && $0.role=="AXList" && $0.form.navigation && !$0.form.inList}) else {return false}
        let inner=controls.filter { $0.form.search==n.id && ($0.editable || $0.pressed || $0.role=="AXButton") }
        guard inner.count==1,let button=inner.first,button.role=="AXButton",button.key==n.key,
              button.enabled,button.pressed,button.link==nil,button.scope == .none,!button.truncated,
              !button.editable,button.menu.isEmpty,containsVisible(button) else {return false}
        return n.rect.insetBy(dx:-2,dy:-2).contains(button.rect)
    }

    var searchLauncher:UIControl? {
        guard !inputs.contains(where:{ $0.isSearchInput && containsVisible($0) }) else {return nil}
        let buttons=controls.filter { n in
            guard ["AXButton","AXGroup","AXLink","AXPopUpButton"].contains(n.role),
                  n.form.suggestions==nil, n.link==nil, n.rect.height>=12,
                  Grounding.canOffer(n),containsVisible(n) else {return false}
            if n.form.inList {return searchNavigationItem(n)}
            if n.form.navigation,n.role=="AXButton",n.label.has(#"^search:\s+\S"#) {return true}
            let action=n.label.replacing(#"\s*(?:…|\.{3}|[⇧⌥⌃]*⌘\w|\([⇧⌥⌃]*⌘\w\))$"#)
            if ["search","find","filter","look up"].contains(action.folded) {return true}
            guard let subject=action.captures(#"^(?:search|find):?\s+([\p{L}\p{N}\p{M} ._&'’\-]{1,56})$"#)?[1],
                  subject.words.count<=6 else {return false}
            return !subject.has(#"\b(?:in|this|channel|thread|conversation|document|page|next|previous|selection|replace|web|online|address|field|input|for|results?|history|suggestions?|commands?|options|settings|passwords?|and|or)\b"#)
        }
        return buttons.count==1 ? buttons[0] : nil
    }

    var searchMenuItem:UIControl? {
        guard !incompleteMenu else {return nil}
        let items=controls.filter { n in
            n.role=="AXMenuItem" && !n.menu.isEmpty && Grounding.canOffer(n) &&
            !n.menu.has(#"\b(?:help|services|history|recent|bookmarks|extensions|scripts|macros|open with)\b"#) &&
            n.label.has(#"^(?:search|find)(?: (?:all|workspace|files|messages|everywhere))?(?:…|\.{3})?$"#)
        }
        return items.count==1 ? items.first : nil
    }

    func menuItem(_ key:MenuEquivalent) -> UIControl? {
        guard !incompleteMenu else {return nil}
        let matches=controls.filter { $0.role=="AXMenuItem" && !$0.menu.isEmpty && $0.enabled && $0.shortcut==key }
        guard matches.count==1,let item=matches.first,Grounding.canOffer(item),
              !item.menu.has(#"\b(?:recent|services|bookmarks|history|help|extensions|workflows?|shortcuts?|macros?|scripts?|open with)\b"#),
              item.link==nil,!item.label.has(#"\b(?:passwords?|sign in|send|delete|trash|run|purchase|download|save|export|publish|pay|close|quit)\b"#) else {return nil}
        return item
    }

    var taskLauncher:UIControl? {
        guard !inputs.contains(where:{$0.isTaskName || $0.form.task != nil}) else {return nil}
        let buttons=controls.filter { node in
            node.role=="AXButton" && node.pressed && node.enabled && node.form.task == nil && node.form.results==nil &&
            node.form.search==nil && node.form.suggestions==nil && !node.form.inList && node.scope == .none &&
            !node.truncated && node.link==nil &&
            ["new task","add task","add a task","quick add"].contains(node.key) && containsVisible(node)
        }
        if buttons.count == 1 {return buttons.first}
        let focused=buttons.filter(\.focused)
        guard Set(buttons.map(\.key)).count==1 else {return nil}
        if !focused.isEmpty {return focused.count==1 ? focused.first : nil}
        let navigation=buttons.filter { $0.form.navigation }
        return navigation.count==1 ? navigation.first : nil
    }

    /// Used only after Create task has been confirmed. A task result, a
    /// recent search and an option with a longer name are not launchers.
    func newTaskOption(filter:String) -> UIControl? {
        guard filter.isEmpty || filter=="add task",let field=linkedFilter(value:filter),
              let list=field.linkedList else {return nil}
        let sections=controls.filter { n in
            n.role=="AXGroup" && n.form.dialog==field.form.dialog && n.form.results==list &&
            n.parentID==list && ["add","create"].contains(n.key) && !n.pressed && !n.truncated
        }
        guard sections.count==1,let group=sections.first else {return nil}
        let candidates=controls.filter { n in
            n.parentID==group.id && n.form.resultRow==group.id && n.form.results==list &&
            n.form.dialog==field.form.dialog && ["AXStaticText","AXButton","AXOption"].contains(n.role) &&
            n.label.clean.has(#"^add task(?: [a-z])?$"#)
        }
        guard candidates.count==1,let option=candidates.first,option.link==nil,option.scope == .none,
              !option.editable,!option.truncated,option.enabled,option.pressed,option.menu.isEmpty else {return nil}
        let labels=controls.filter { $0.form.optionOwner==option.id && $0.form.results==list &&
            $0.form.dialog==field.form.dialog && $0.role=="AXStaticText" && !$0.truncated && !$0.editable &&
            !$0.pressed && $0.link==nil && $0.label.clean.folded=="add task" }
        guard labels.count==1 else {return nil}
        return option
    }
}

struct AppHit:Equatable,Sendable {
    let text:String
    let excerpt:String
    var links:[URL]=[]
    var copyLink:URL?
    init?(_ node:UIControl,terms:[String],collection:String?=nil) {
        let grouped=node.form.results != nil && node.form.results==node.parentID
        let listed=collection != nil && node.form.collection==collection && node.parentID==collection
        guard (["AXStaticText","AXRow","AXCell","AXLink","AXHeading","AXListItem","AXText"].contains(node.role) ||
               (grouped && node.role=="AXGroup") || (listed && ["AXGroup","AXCheckBox"].contains(node.role))), !node.truncated,
              !node.editable, node.scope == .none, node.form.task == nil,node.form.search == nil,
              node.form.suggestions == nil,!node.inSearchGroup,node.menu.isEmpty else {return nil}
        let raw=node.role == "AXStaticText" && !node.value.clean.isEmpty ? node.value : node.label
        let clean=raw.replacing(#"\s+"#,with:" ")
        guard !clean.isEmpty,clean.count<=(grouped || listed ? 8192 : 520),!Privacy.sensitive(clean),!Privacy.sensitive(node.label),
              !clean.has(#"^(?:search for|view results|show (?:all )?results|no (?:matches|results)|(?:(?:search |filter )?results for)|\d+ (?:search )?results)\b"#) else {return nil}
        let key=" "+clean.norm+" "
        guard listed || !terms.isEmpty,terms.allSatisfy({key.contains(" "+$0+" ") || ($0.count>3 && key.contains(" "+$0))}) else {return nil}
        text=clean
        excerpt=terms.first.map{ContentQuery.snippet(clean,around:$0)} ?? clean.limited(140)
        if let link=node.link,link.isWeb,!Privacy.sensitive(link.absoluteString) {links=[link]}
    }

    /// Read-only fallback is explicitly scoped to the exposed window. Never
    /// report the absence of visible text as zero results for the whole app.
    static func visible(_ query:String,in s:UISnapshot,resultsOnly:Bool,group:String? = nil) -> [AppHit] {
        let terms=query.words
        guard !terms.isEmpty,terms.count<=16,!Privacy.sensitive(query) else {return []}
        var seen=Set<String>()
        var rows=[AppHit]()
        // Prefer the app's full accessible row. Its highlighted words and
        // action buttons are descendants, not additional results. A confirmed
        // list may include off-screen rows. Read their text, never act on them.
        if resultsOnly,let group,
           let list=s.controls.first(where:{$0.id==group}),s.containsVisible(list),
           ["AXList","AXTable","AXOutline"].contains(list.role) {
            let entries=s.controls.filter { $0.form.results==group && $0.parentID==group &&
                ["AXGroup","AXRow","AXListItem","AXStaticText","AXCell"].contains($0.role) }
            let linked=s.controls.filter { $0.role=="AXLink" && $0.form.results==group && $0.link != nil && !$0.truncated }
            for row in entries {
                guard var hit=AppHit(row,terms:terms),seen.insert(hit.text).inserted else {continue}
                for child in linked where child.form.resultRow==row.id {
                    guard let url=child.link,url.isWeb,!Privacy.sensitive(url.absoluteString),
                          child.label.count>=3,hit.text.contains(child.label),!hit.links.contains(url) else {continue}
                    hit.links.append(url)
                }
                rows.append(hit)
                if rows.count>=LocalQuery.matchLimit {break}
            }
            if !entries.isEmpty {return rows}
        }
        for node in s.controls where !node.rect.isEmpty && node.rect.intersects(s.frame) {
            guard !resultsOnly || node.form.results != nil, group == nil || node.form.results==group,
                  let hit=AppHit(node,terms:terms),seen.insert(hit.text).inserted else {continue}
            rows.append(hit)
            if rows.count>=LocalQuery.matchLimit {break}
        }
        return rows
    }
}

extension UISnapshot {
    func collectionList(_ view:AppCollection) -> UIControl? {
        let lists=controls.filter { n in
            guard ["AXList","AXTable","AXOutline"].contains(n.role),n.menu.isEmpty,
                  n.form.search==nil,n.form.task==nil,n.form.suggestions==nil,n.form.results==nil,
                  !n.form.inList,!n.truncated,containsVisible(n) else {return false}
            if !n.label.clean.isEmpty {return AppCollection.named(n.label)==view}
            guard let parent=n.parentID else {return false}
            if let owner=controls.first(where:{$0.id==parent}),owner.role=="AXGroup",!owner.truncated,
               containsVisible(owner),AppCollection.named(owner.label)==view {return true}
            guard let index=n.childIndex,index>0 else {return false}
            return controls.contains { $0.parentID==parent && $0.childIndex==index-1 && $0.role=="AXHeading" &&
                !$0.truncated && containsVisible($0) && AppCollection.named($0.label)==view }
        }
        return lists.count==1 ? lists.first : nil
    }

    func collectionRows(_ view:AppCollection) -> [AppHit]? {
        guard let list=collectionList(view) else {return nil}
        var seen=Set<String>(),hits=[AppHit]()
        for n in controls where n.form.collection==list.id && n.parentID==list.id {
            guard !n.role.contains("Heading"),!n.isEmptySearchNotice,
                  let hit=AppHit(n,terms:[],collection:list.id),seen.insert(hit.text).inserted else {continue}
            hits.append(hit)
            if hits.count>=LocalQuery.matchLimit {break}
        }
        return hits
    }

    func taskNavigation(_ view:AppCollection) -> UIControl? {
        guard view.taskView,collectionList(view)==nil,
              (taskLauncher?.key.contains("task")==true || collectionList(.tasks) != nil),
              !inputs.contains(where:{$0.form.task != nil || ($0.focused && !$0.isBlank)}) else {return nil}
        let matches=controls.filter { n in
            n.form.navigation && !n.form.inList && n.menu.isEmpty && n.link==nil &&
            ["AXTab","AXRadioButton","AXButton"].contains(n.role) && n.value != "1" &&
            AppCollection.named(n.label)==view && Grounding.canOffer(n) && containsVisible(n)
        }
        return matches.count==1 ? matches.first : nil
    }
}

extension AppSearchFilter {
    func apply(to outcome:Execution) -> Execution {
        let result=narrow(outcome)
        // A failed read is never zero. Do not keep private excerpts in
        // the queue when the request only needs the number of matches.
        if countOnly,case .matches(let rows,let source)=result {return .count(rows.count,source)}
        return result
    }

    private func narrow(_ outcome:Execution) -> Execution {
        guard case .matches(let rows,let status)=outcome,!rows.isEmpty,links || including != nil else {return outcome}
        let detector=links ? try? NSDataDetector(types:NSTextCheckingResult.CheckingType.link.rawValue) : nil
        var seen=Set<URL>(),filtered=[AppHit]()
        for row in rows {
            if let including,!(" "+row.text.norm+" ").contains(" "+including.norm+" ") {continue}
            guard links else {filtered.append(row);continue}
            let range=NSRange(row.text.startIndex...,in:row.text)
            let written=detector?.matches(in:row.text,range:range).compactMap(\.url) ?? []
            for url in written+row.links where url.isWeb && !Privacy.sensitive(url.absoluteString) && seen.insert(url).inserted {
                var entry=row
                entry.copyLink=url
                filtered.append(entry)
            }
        }
        let message=links ? "No web links in the matching rows" : "No returned rows mention \(including ?? "that name")"
        return .matches(Array(filtered.prefix(LocalQuery.matchLimit)),filtered.isEmpty ? message : status)
    }
}
