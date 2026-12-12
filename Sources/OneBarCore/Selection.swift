import AppKit
import Foundation

/// A request for context is explicit and anchored to the end of the command.
/// "this afternoon", "this week's notes" and other ordinary prose stay literal.
enum SelectionReference: Equatable, Sendable {
    case automatic, text, link, file
    static let noun = #"(?:text|selection|passage|paragraph|quote|link|url|tab|page|webpage|document|file)"#
    static let phrase = #"(?:this(?:\s+"# + noun + #")?|(?:(?:the|my)\s+)?(?:selected|current)\s+"# + noun + #")"#
    static func parse(_ input:String) -> Self? {
        if input.has(#"^(?:what does this mean|what this means)\??$"#) {return .automatic}
        guard let words = input.clean.captures(#"(?:^|\s)("# + phrase + #")[?.!]*$"#) else {return nil}
        switch words[1].words.last {
        case "this":return .automatic
        case "link","url","tab","page","webpage": return .link
        case "document","file": return .file
        default: return .text
        }
    }
    func accepts(_ content:SelectionContent) -> Bool {
        self == .automatic || self == content.kind || (self == .text && content.kind == .link)
    }
}

struct SelectionContent: Equatable, Sendable {
    let kind: SelectionReference
    let value: String
    let origin: String
    var summary: String {
        switch kind {
        case .file: return "\(origin) · File path only"
        case .link: return "\(origin) · Link"
        default: return "\(origin) · Selected text"
        }
    }
    static let unavailable = OnebarError("Select text, a file or a web page first.")
    static let protected = OnebarError("Private or unsupported selection. Nothing was included.")
    static let tooLong = OnebarError("Choose a shorter selection, up to 1,200 characters.")

    static func checked(_ raw:String,kind:SelectionReference = .text,origin:String) throws -> SelectionContent {
        guard !raw.isEmpty else {throw unavailable}
        guard raw.utf8.count <= 4000, raw.count <= 1200 else {throw tooLong}
        // The executor writes to single-line fields. Never turn a line break
        // into a Return, even when the source was a multiline selection.
        let text = raw.replacing(#"[\r\n\t\p{Zl}\p{Zp}]+"#,with:" ")
        guard Grounding.transferable(text),!Privacy.sensitive(raw),!Privacy.sensitive(text),
              !text.has(#"[\u202a-\u202e\u2066-\u2069]"#),
              ClipSafety.allowed(Clip(text,source:origin)) else {throw protected}
        let url = URL(string:text)
        if kind == .link || text.has(#"^https?://"#) {
            guard let url,url.isWeb,!text.has(#"\s"#),!Privacy.sensitive(text.removingPercentEncoding ?? text),
                  ClipSafety.allowed(Clip(text.removingPercentEncoding ?? text,source:origin)) else {throw protected}
            return SelectionContent(kind:.link,value:text,origin:origin)
        }
        guard kind != .file || (raw == text && text.hasPrefix("/")) else {throw protected}
        return SelectionContent(kind:kind,value:text,origin:origin)
    }

    static func file(_ url:URL,origin:String) throws -> SelectionContent {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              !Privacy.sensitiveFilename(url), !Privacy.sensitive(url.path.norm),
              Spotlight.safeToOpen(url),
              (try? url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true else {throw protected}
        return try checked(url.path,kind:.file,origin:origin)
    }

    /// Called only when the separate "Use current copy" result is chosen.
    @MainActor static func currentCopy(_ board:NSPasteboard) throws -> SelectionContent {
        let generation = board.changeCount
        guard !ClipSafety.excluded((board.types ?? []).map(\.rawValue),source:"Clipboard"),
              board.pasteboardItems?.count == 1 else { throw protected }
        let content:SelectionContent
        if board.availableType(from:[.fileURL]) != nil {
            guard let files = board.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL],
                  files.count == 1 else {throw unavailable}
            content = try file(files[0],origin:"Clipboard")
        } else {
            guard let text = board.string(forType:.string) ?? board.string(forType:.URL) else {throw unavailable}
            content = try checked(text,origin:"Clipboard")
        }
        guard board.changeCount == generation else {throw DesktopProblem.stale}
        return content
    }
}

extension UIRequest {
    var reference: SelectionReference? {draft.flatMap(SelectionReference.parse)}

    func including(_ content:SelectionContent) throws -> UIRequest {
        guard let reference,reference.accepts(content),let draft else {throw SelectionContent.unavailable}
        let bare = draft.has("^" + SelectionReference.phrase + #"[?.!]*$"#)
        let updated = bare ? content.value : draft+" — "+content.value
        guard Grounding.transferable(updated), !Privacy.sensitive(updated) else {throw SelectionContent.protected}
        switch self {
        case .message(let name,_):return .message(person:name,body:updated)
        case .ask(let feature,_):return .ask(feature:feature,prompt:updated)
        case .add(let kind,_):return .add(kind:kind,text:updated)
        default: throw SelectionContent.unavailable
        }
    }
}

struct SelectionSource: Sendable {
    let app: DesktopApp
    let pid: pid_t

    @MainActor static func frontmost(in catalog: Catalog) -> Self? {
        guard let active = NSWorkspace.shared.frontmostApplication,
              active.processIdentifier != getpid(), let bundle = active.bundleIdentifier, let url = active.bundleURL else {return nil}
        let app = catalog.apps.first { $0.bundleID == bundle } ??
            DesktopApp(active.localizedName ?? url.deletingPathExtension().lastPathComponent,url:url,id:bundle)
        return SelectionSource(app:app,pid:active.processIdentifier)
    }

    @MainActor func read(_ kind:SelectionReference) async throws -> SelectionContent {
        func checkSource() throws {
            try Task.checkCancellation()
            guard let active = NSWorkspace.shared.frontmostApplication, active.processIdentifier == pid,
                  active.bundleIdentifier == app.bundleID else {throw DesktopProblem.stale}
        }
        try checkSource()
        guard !ClipSafety.excluded([],source:app.name) else {throw SelectionContent.protected}
        let transport = try await Desktop.transport(app,pid:pid,allowStart:false)
        try checkSource()
        let content = try await transport.selection(kind,from:app)
        try checkSource()
        return content
    }
}
