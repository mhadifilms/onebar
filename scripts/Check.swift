import AppKit
import Foundation
import ApplicationServices

/// Run read-only parser, ranking, search and UI diagnostics without registering the shortcut.
@main enum Check {
    @MainActor static func main() async {
        _ = NSApplication.shared
        let args = Array(CommandLine.arguments.dropFirst())
        guard let mode = args.first else { return }
        if mode == "inspect" { UserDefaults.standard.register(defaults:["allowHelper":true]) }
        let catalog = Catalog.read()
        print("catalog",catalog.apps.count,"browser",catalog.defaultBrowser?.name ?? "-",catalog.browsers.map(\.name),"ax",AXIsProcessTrusted(), "paste", NSPasteboard.general.accessBehavior.rawValue)
        let planner = Planner(catalog:catalog)
        for text in args.dropFirst() {
            let q = LocalQuery(text,catalog:catalog)
            let rows = planner.suggestions(text,local:q).sorted { $0.score > $1.score }
            switch mode {
            case "plan","jev","shape":
                print(q.privateQuery ? "private" : text, q.focus?.rawValue ?? "-",q.kind ?? "-", q.source ?? "-", q.privateQuery ? "-" : "\(q.keyphrase) \(q.keywords)")
                for r in rows.prefix(3) { print(" ",r.score, r.action.route.rawValue, r.row.title, r.row.detail); if case .web(let d) = r.action { print(" ", d.url) } }
                if q.focus == .emoji { print(EmojiIndex.shared.search(q).map { $0.0.glyph + $0.0.name }) }
                if mode != "plan" {
                    do {
                        let t=Date()
                        let decision = try await Jev.shared.decide(text:text,local:q,proposals:rows.map(\.action.route),exactHistory:false,explicit:mode == "jev")
                        print("Jev",decision,-t.timeIntervalSinceNow*1000)
                    } catch {print(error.localizedDescription)}
                }
            case "resolve":
                guard case .web(let web) = rows.first?.action, let search = web.search, let host = web.officialHost, let follow = web.follow else { print("No website");continue }
                let t = Date()
                let res = await LinkResolver(search:search,domain:host,description:follow).publishedPage()
                print(res?.absoluteString ?? "no match",Int(-t.timeIntervalSinceNow*1000),"ms")
            case "file":
                let search = Spotlight()
                var didReport = false
                let start = Date()
                search.search(q) { found in
                    print("Results",found.count, "ms",Int(-start.timeIntervalSinceNow*1000),"names matching",found.filter { $0.url.lastPathComponent.norm.contains(q.keyphrase.norm) }.count,"protected",found.filter(\.sensitive).count)
                    didReport = true
                }
                while search.running && -start.timeIntervalSinceNow < 4 { try? await Task.sleep(nanoseconds:100_000_000) }
                if !didReport { print("no response") }
            case "inspect","native":
                let terms = text.components(separatedBy:"|")
                guard let app = catalog.exact(terms[0]), let pid = Desktop.currentPID(app) else {print("No target",terms[0]); continue}
                do {
                    let target: UITransport
                    if mode == "native" { target = NativeAccessibility(pid:pid) }
                    else if let adapter = try await HelperBridge.attach(app:app,pid:pid,allowStart:false) {target = adapter}
                    else { print("No helper"); continue }
                    let t = Date()
                    let view = try await target.read(menu:[])
                    let safe = view.controls.filter { $0.actionable && ($0.editable || $0.label.has(terms.count > 1 ? terms[1] : #"^(new chat|new message|menu|add task|search|search in app|new tab|file|compose|clipboard history|find|new window|view)$"#)) }
                    print(app.name, "controls",view.controls.count,"actionable",view.controls.filter(\.actionable).count,"ms",Int(-t.timeIntervalSinceNow*1000))
                    for n in safe.prefix(18) { print(" ",n.role,String(n.label.prefix(65)),n.focused ? "focused":"",n.editable ? (n.isBlank ? "empty" : "occupied") : "") }
                } catch { print(app.name,error.localizedDescription) }
            default: break
            }
        }
    }
}
