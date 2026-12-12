import Foundation
import AppKit

/// Follows only an official link that exists in the live result page or its publisher's public sitemap.
/// No search API, private browser data, or generated launch URLs.
struct LinkResolver {
    let search: String
    let domain: String
    let description: String
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil; c.urlCache = nil; c.httpShouldSetCookies = false
        c.timeoutIntervalForResource = 4
        return URLSession(configuration:c,delegate:LocalRedirectGuard(),delegateQueue:nil)
    }()
    var query: [String] {
        let drop = Set(["the","an","a","for","new","official","announcement","launch","page","release","by","of","and","open","link"] + domain.words)
        return search.words.filter { !drop.contains($0) }
    }
    var wantsLaunch: Bool { description.has(#"\b(launch|announcement|release|blog|post)\b"#) }
    static let announcements = Set(["introducing","announcing","released","releasing","launch","launching","launches","unveiling","release","introduce","announces","presenting","availability"])
    func quality(_ url:URL,title:String = "") -> Int {
        guard url.scheme?.lowercased() == "https",url.belongs(to:domain), url.port == nil, url.query == nil,
              !url.path.has(#"\.(?:exe|pkg|dmg|zip|gz|tar|mobileconfig)$|/(?:logout|delete|redirect|signup|account|login)/"#)
        else { return 0 }
        let terms = query
        let slug = url.lastPathComponent.words
        let words = Set(slug + title.words)
        guard !terms.isEmpty,terms.allSatisfy(words.contains) else { return 0 }
        let headline = !Self.announcements.isDisjoint(with:words)
        if wantsLaunch && !headline { return 0 }
        var s = headline ? 50 : 10
        if slug.joined().contains(terms.joined()) { s += 20 }
        if url.pathComponents.count <= 4 { s += 10 }
        if !words.isDisjoint(with:["review","safety","card","system","pricing","faq","documentation"]) { s -= 35 }
        return s - max(0,slug.count-terms.count-1)
    }
    func select(_ links:[(URL,String)]) -> URL? {
        let ranked = links.map { ($0.0,quality($0.0,title:$0.1)) }.filter { $0.1 >= (wantsLaunch ? 48 : 15) }.sorted { $0.1 > $1.1 }
        guard let top = ranked.first else { return nil }
        if ranked.dropFirst().contains(where:{ $0.0 != top.0 && $0.1 == top.1 }) { return nil }
        return top.0
    }
    private func publishedLinks(_ map:URL) async throws -> [URL] {
        guard map.host == domain,map.isWeb,map.scheme == "https",map.port == nil,map.query == nil else {return []}
        let (data,response) = try await Self.session.data(from:map)
        try Task.checkCancellation()
        guard let r = response as? HTTPURLResponse,r.statusCode == 200,data.count < 15_000_000 else {return []}
        let content = String(decoding:data,as:UTF8.self)
        let regex = try NSRegularExpression(pattern:#"<loc>\s*(https://[^<\s]+)\s*</loc>"#,options:.caseInsensitive)
        return regex.matches(in:content,range:NSRange(content.startIndex...,in:content)).prefix(15000).compactMap { match in
            guard let range = Range(match.range(at:1),in:content),let link = URL(string:String(content[range])),link.belongs(to:domain) else { return nil }
            return link
        }
    }
    func publishedPage() async -> URL? {
        // Background fetching is limited to recognized public domains. A user-entered
        // arbitrary host is only ever opened directly by their chosen browser.
        guard Website.known.contains(where:{$0.host == domain}), !Privacy.sensitive(search),
              let base = URL(string:"https://\(domain)/sitemap.xml") else { return nil }
        do {
            let root = try await publishedLinks(base)
            if let result = select(root.map{($0,"")}) { return result }
            let kinds = ["release","product","blog","news","post","article","index"]
            let maps = root.filter { $0.absoluteString.contains("sitemap") && !Set($0.path.words).isDisjoint(with:kinds) }.sorted {
                let first = $0.path.words, second = $1.path.words
                return (kinds.firstIndex(where:first.contains) ?? 100) < (kinds.firstIndex(where:second.contains) ?? 100)
            }
            for map in maps.prefix(3) {
                try Task.checkCancellation()
                if let rows = try? await publishedLinks(map),let best = select(rows.map {($0,"")}) { return best }
            }
        } catch {}
        return nil
    }
}

enum WebRunner {
    static func run(_ d:WebDestination, defaultBrowser:DesktopApp?) async throws -> Execution {
        try await Desktop.open(d.url,in:d.browser)
        guard let search = d.search,let follow = d.follow else { return .opened }
        guard let host = d.officialHost else { return .handoff("Results are open. I couldn’t confirm an official domain.",nil) }
        let resolver = LinkResolver(search:search,domain:host,description:follow)
        async let map = resolver.publishedPage()
        var result: URL?
        let browser = d.browser ?? defaultBrowser
        if let browser {
            try await Task.sleep(nanoseconds:400_000_000)
            if let pid = await Desktop.currentPID(browser),
               let driver = try? await Desktop.transport(browser,pid:pid,allowStart:false) {
                for _ in 0..<3 {
                    try Task.checkCancellation()
                    if let page = try? await driver.read(menu:[]),page.pid == pid {
                        result = resolver.select(page.controls.compactMap { n in
                            guard n.role == "AXLink", let url = n.link else { return nil }
                            return (url,n.label)
                        })
                        if result != nil { break }
                    }
                    try await Task.sleep(nanoseconds:200_000_000)
                }
            }
        }
        let published = await map
        try Task.checkCancellation()
        guard let page = result ?? published, page.belongs(to:host) else {
            return .handoff("Google results are open. I couldn’t verify an official match.",nil)
        }
        if let browser {
            let foreground = await MainActor.run { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
            guard foreground == browser.bundleID else { return .handoff("The browser lost focus. I stopped at the search results.",nil) }
        }
        try await Desktop.open(page,in:d.browser)
        return .opened
    }
}
