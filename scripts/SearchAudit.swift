import AppKit
@testable import onebar

// Read-only. Exercise the real query parser and installed app catalog. Do not
// launch applications, change the pasteboard, activate a panel or send a query.
@main enum SearchAudit {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        let catalog = Catalog.read()
        let planner = Planner(catalog:catalog)
        let emoji = EmojiIndex.shared
        let root = AppResources.root.appendingPathComponent("Unicode")
        let names = try String(contentsOf:root.appendingPathComponent("emoji-test.txt"),encoding:.utf8)
        let codes = try String(contentsOf:root.appendingPathComponent("emoji-keywords.tsv"),encoding:.utf8)
        var counts = [String:Int](), failures = [String:Int]()
        func record(_ group:String, _ passed:Bool, _ message:@autoclosure ()->String) {
            counts[group,default:0]+=1
            if !passed {
                failures[group,default:0]+=1
                if failures[group]! <= 15 {print("FAIL",group,message())}
            }
        }
        func check(_ kind:String,_ query:String,_ expected:String) {
            let q = LocalQuery(query,catalog:catalog)
            let result = emoji.search(q,limit:1).first?.0.glyph
            record(kind,q.focus == .emoji && !q.canAskJev && result == expected,
                   "\(query): expected \(expected), got \(result ?? "—"), scope \(q.focus?.rawValue ?? "nil")")
        }
        for row in names.split(separator:"\n") where row.contains("; fully-qualified") {
            guard let delimiter = row.firstIndex(of:"#") else {fatalError("Missing Unicode name")}
            let fields = row[row.index(after:delimiter)...].split(separator:" ",maxSplits:2)
            check("Unicode names","emoji "+fields[2],String(fields[0]))
        }
        for row in codes.split(separator:"\n") where !row.hasPrefix("# ") {
            let fields = row.split(separator:"\t",omittingEmptySubsequences:false)
            for code in fields[1].split(separator:"|") {check("Shortcodes",":"+code+":",String(fields[0]))}
        }
        let apps = Dictionary(grouping:catalog.apps,by:\.key).values.filter { $0.count == 1 }.map { $0[0] }
        for app in apps {
            for prefix in ["","launch "] {
                let text = prefix + app.name.lowercased()
                let q = LocalQuery(text,catalog:catalog)
                let first = planner.suggestions(text,local:q).max { $0.score < $1.score }
                let correct:Bool
                if case .open(let hit) = first?.action {correct = hit.url == app.url}
                else {correct = false}
                record("App names",correct,text+" selected "+(first?.row.title ?? "—"))
            }
        }
        precondition((counts["Unicode names"] ?? 0) >= 3944 && (counts["Shortcodes"] ?? 0) >= 7007 && !apps.isEmpty)
        for group in counts.keys.sorted() {
            let n = counts[group]!
            print("\(group): \(n - failures[group,default:0])/\(n) first results")
        }
        if failures.values.contains(where:{$0 > 0}) {exit(1)}
    }
}
