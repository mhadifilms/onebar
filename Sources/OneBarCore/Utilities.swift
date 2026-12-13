import AppKit
import Foundation

extension String {
    var clean: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var folded: String {
        folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‑", with: "-")
    }
    var words: [String] { folded.split { !$0.isLetter && !$0.isNumber }.map(String.init) }
    var norm: String { words.joined(separator: " ") }
    var pretty: String { guard let head = first else { return self }; return head.uppercased() + dropFirst() }
    var re: String { NSRegularExpression.escapedPattern(for: self) }
    func has(_ regex: String) -> Bool { range(of: regex, options: [.regularExpression, .caseInsensitive]) != nil }
    func replacing(_ regex: String, with replacement: String = "") -> String {
        replacingOccurrences(of: regex, with: replacement, options: [.regularExpression, .caseInsensitive]).clean
    }
    func captures(_ regex: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: regex, options: [.caseInsensitive]),
              let found = re.firstMatch(in: self, range: NSRange(startIndex..., in: self)) else { return nil }
        return (0..<found.numberOfRanges).map { i in
            guard let range = Range(found.range(at: i), in: self) else { return "" }
            return String(self[range]).clean
        }
    }
    func limited(_ max: Int) -> String { count <= max ? self : String(prefix(max - 1)) + "…" }

    /// Bounded edit distance with adjacent transpositions.
    func edits(to target: String, limit: Int = 2) -> Int {
        let x = Array(self), y = Array(target)
        guard abs(x.count - y.count) <= limit, !x.isEmpty, !y.isEmpty else {
            return Swift.min(limit + 1, Swift.max(x.count, y.count))
        }
        var last = Array(0...y.count), before = last
        for i in 1...x.count {
            var row = [i]
            for j in 1...y.count {
                var v = Swift.min(last[j]+1, row[j-1]+1, last[j-1] + (x[i-1] == y[j-1] ? 0 : 1))
                if i > 1, j > 1, x[i-1] == y[j-2], x[i-2] == y[j-1] { v = Swift.min(v, before[j-2]+1) }
                row.append(v)
            }
            if row.min()! > limit { return limit + 1 }
            before = last
            last = row
        }
        return last.last!
    }
}

enum AppResources {
    static var root: URL {
        let bundled = Bundle.main.resourceURL ?? Bundle.main.bundleURL
        if FileManager.default.fileExists(atPath: bundled.appendingPathComponent("Models").path) { return bundled }
        #if DEBUG
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources")
        #else
        return bundled
        #endif
    }
}

struct OnebarError: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct DesktopApp: Hashable, Sendable {
    let name: String
    let url: URL
    let bundleID: String
    let isBrowser: Bool
    let names: [String]
    let key: String
    init(_ name: String, url: URL? = nil, id: String = "", browser: Bool = false, aliases: [String] = []) {
        self.name = name
        self.url = url ?? URL(fileURLWithPath: "/Applications/\(name).app")
        self.bundleID = id
        self.isBrowser = browser
        self.key = name.norm
        let split = name.replacingOccurrences(of: #"([a-z])([A-Z])"#, with: "$1 $2", options: .regularExpression).norm
        var alt = [key, split, key.replacingOccurrences(of:" ", with:"")] + aliases.map(\.norm)
        // Installed display names and bundle names often differ by a version
        // suffix, product edition or publisher. Keep the full aliases as well.
        for alias in alt {
            let stem=alias.replacing(#"(?:\s+(?:20\d\d|beta|preview|nightly|dev|canary))+$"#)
            if stem.count>=4 {alt.append(stem)}
            if let first=key.words.first,stem.hasPrefix(first+" "),stem.words.count>=3,
               aliases.contains(where:{!$0.norm.hasPrefix(first+" ") && stem.contains($0.norm) && $0.norm.count>=4}) {
                alt.append(String(stem.dropFirst(first.count+1)))
            }
        }
        if let last = key.words.last, browser, last.count > 2, key.words.count == 2,
           !["beta","nightly","dev","browser","bridge","testing"].contains(last) { alt.append(last) }
        if let first = key.words.first, key.words.count == 2, ["beta","nightly","pro","dev"].contains(key.words.last ?? ""), first.count >= 4 { alt.append(first) }
        self.names = Array(Set(alt.filter { !$0.isEmpty })).sorted { $0.count > $1.count }
    }
    func score(_ normalized: String) -> Int {
        guard !normalized.isEmpty else { return 0 }
        var best = 0
        for n in names {
            if n == normalized { return n == key ? 100 : 98 }
            if n.hasPrefix(normalized) { best = max(best, 92 - min(n.count - normalized.count, 12)) }
            else if normalized.contains(" "),n.contains(" ") {
                let query = normalized.split(separator:" "), name = n.split(separator:" ")
                if name.count >= query.count && zip(name,query).allSatisfy({ $0.0.hasPrefix($0.1) }) {
                    best = max(best,84)
                }
            }
            else if n.contains(" " + normalized) { best = max(best, 76) }
            else if normalized.count >= 2 && n.contains(normalized) { best = max(best, 65) }
            else if normalized.count > 1 && n.split(separator: " ").compactMap(\.first).starts(with: normalized) { best = max(best, 68) }
            else if normalized.count >= 4 && abs(n.utf8.count - normalized.utf8.count) <= 1 && n.edits(to:normalized,limit:1) == 1 { best = max(best, 63) }
        }
        return best
    }
}

struct Catalog: Sendable {
    let apps: [DesktopApp]
    let defaultBrowser: DesktopApp?
    var runningPaths=Set<String>()
    var browsers: [DesktopApp] { apps.filter(\.isBrowser) }

    private static let installRoots = Set(FileManager.default.urls(for:.applicationDirectory,
        in:[.localDomainMask,.userDomainMask]).map(\.standardizedFileURL.path))

    static func isLaunchable(_ url:URL, backgroundOnly:Bool, runningRegular:Bool) -> Bool {
        guard url.isFileURL, url.pathExtension.lowercased() == "app",
              !url.path.lowercased().contains(".app/contents/") else { return false }
        // Some apps start as daemons and create a regular GUI on demand. A
        // direct installation must be discoverable before the first launch.
        return !backgroundOnly || runningRegular ||
            installRoots.contains(url.deletingLastPathComponent().standardizedFileURL.path)
    }

    static func read() -> Catalog {
        let ws = NSWorkspace.shared
        let fm = FileManager.default
        let web = URL(string: "https://www.example.com/")!
        let defaultURL = ws.urlForApplication(toOpen: web)?.resolvingSymlinksInPath()
        let handlers = ws.urlsForApplications(toOpen: web)
        // Media players can register HTTPS to play streams. Actual browser
        // candidates also advertise HTML, or have been set as the default.
        let handlerIDs = Set(handlers.compactMap { url -> String? in
            guard let bundle = Bundle(url:url),
                  let docs = bundle.object(forInfoDictionaryKey:"CFBundleDocumentTypes") as? [[String:Any]],
                  docs.contains(where:{ entry in
                      let identifiers = entry["LSItemContentTypes"] as? [String] ?? []
                      let extensions = entry["CFBundleTypeExtensions"] as? [String] ?? []
                      return identifiers.contains("public.html") || extensions.contains("html")
                  }) else { return nil }
            return bundle.bundleIdentifier
        })
        let running = ws.runningApplications.filter { $0.activationPolicy == .regular }
            .compactMap { $0.bundleURL?.resolvingSymlinksInPath() }
        let regularPaths = Set(running.map(\.path))
        var paths = handlers + running
        let roots = fm.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask, .systemDomainMask]) +
            [URL(fileURLWithPath:"/System/Applications"), URL(fileURLWithPath:"/System/Library/CoreServices/Applications"),
             URL(fileURLWithPath:"/System/Library/CoreServices/Finder.app")]
        for root in Set(roots) {
            if root.pathExtension == "app" { paths.append(root); continue }
            if let iter = fm.enumerator(at: root, includingPropertiesForKeys: [.isApplicationKey],
                                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
                for case let u as URL in iter {
                    if u.pathExtension.lowercased() == "app" { paths.append(u); iter.skipDescendants() }
                    else if iter.level >= 4 { iter.skipDescendants() }
                }
            }
        }
        var seen = Set<String>(), apps = [DesktopApp]()
        if let defaultURL { paths.insert(defaultURL, at: 0) }
        for url in paths {
            let url = url.resolvingSymlinksInPath()
            guard !url.path.hasPrefix("/Volumes/") || fm.isReadableFile(atPath:url.path),
                  let b = Bundle(url: url), let id = b.bundleIdentifier,
                  id != "com.mhadifilms.onebar",
                  isLaunchable(url, backgroundOnly:(b.object(forInfoDictionaryKey:"LSBackgroundOnly") as? Bool) == true,
                               runningRegular:regularPaths.contains(url.path)),
                  b.executableURL != nil, seen.insert(id).inserted else { continue }
            let file = url.deletingPathExtension().lastPathComponent
            let display = (b.object(forInfoDictionaryKey:"CFBundleDisplayName") as? String)?.clean
            let name = display?.isEmpty == false && display!.count < 60 ? display! : file
            let aliases = [file, b.object(forInfoDictionaryKey:"CFBundleName") as? String ?? ""]
            apps.append(DesktopApp(name, url:url, id:id, browser: handlerIDs.contains(id) || url == defaultURL, aliases: aliases))
        }
        let byName=Dictionary(grouping:apps,by:\.key)
        // Several yearly releases can have the same display name. Keep
        // the visible version in suggestions and in every review.
        apps=apps.map { app in
            let file=app.url.deletingPathExtension().lastPathComponent
            guard (byName[app.key]?.count ?? 0)>1,file.norm != app.key else {return app}
            return DesktopApp(file,url:app.url,id:app.bundleID,browser:app.isBrowser,aliases:app.names)
        }
        return Catalog(apps: apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending },
                       defaultBrowser: apps.first { $0.url == defaultURL },runningPaths:regularPaths)
    }

    func matching(_ raw: String, limit: Int = 4) -> [(DesktopApp,Int)] {
        let n = raw.norm
        guard !n.isEmpty, n.count <= 80 else { return [] }
        return Array(apps.compactMap { app -> (DesktopApp, Int)? in
            let s = app.score(n)
            return s == 0 ? nil : (app, s)
        }.sorted { a,b in
            if a.1 != b.1 {return a.1 > b.1}
            if a.0.name.count != b.0.name.count {return a.0.name.count < b.0.name.count}
            return a.0.key < b.0.key
        }.prefix(limit))
    }
    func exact(_ n: String) -> DesktopApp? {
        let n = n.norm
        return apps.first { $0.key == n } ?? apps.first { $0.names.contains(n) }
    }
}

enum Privacy {
    static func sensitive(_ text: String) -> Bool {
        text.has(#"\b(recovery|backup|security|authentication|verification|login|2fa|access|one[ -]?time|emergency|rescue)[\s_-]*(?:codes?|keys?|phrases?|passwords?|tokens?|pins?)\b|\b(recovery|private key|passwords?|passcode|passphrase|authenticator|otp|seed phrase|secret|credentials?|mnemonic|keychain|api[-_ ]?key|bearer|auth[-_ ]?token|credit card|social security|ssn|cvv|pin number|2fa|mfa|totp)\b"#) || secretValue(text)
    }
    static func sensitiveFilename(_ url: URL) -> Bool {
        let name = url.deletingPathExtension().lastPathComponent
        return sensitive(name.norm) || secretValue(name,filename:true)
    }
    static func secretValue(_ text: String, filename: Bool = false) -> Bool {
        let t = String(text.prefix(100_000))
        if t.has(#"-----BEGIN [\w ]*PRIVATE KEY|(?:^|[^\w])(?:sk-|gh[pousr]_|github_pat_|xox[baprs]-|AKIA)[\w\-]{8,}|\b\w*(?:PASSWORD|PRIVATE_KEY|TOKEN|SECRET|API_KEY)\s*[:=]|\beyJ[\w-]{10,}\.[\w-]{10,}\.|(?:\d[ -]?){15,19}\b|^\s*\d{4,10}\s*$|(?:^|\n)(?=.*\d)(?:[\da-z]{4,8}-){3,}[\da-z]{4,8}\s*$|\bhttps?://[^/\s:]+:[^/\s]+@|[?&](?:access_token|api[_-]?key|token|password|secret|signature|auth|sessionid|X-Amz-Credential)="#) {return true}
        if t.count >= 16 && t.has(#"^[a-z0-9_+=/@:!\-]{16,}$"#) && !t.has(#"^https?://"#) && t.has(#"\d"#) {
            // Numbered footage and screenshots often resemble long opaque strings.
            // The exception is for file stems only, after explicit secret patterns.
            if filename, t.has(#"^(?:[a-z]{2,20}[-_]){1,5}\d{3,8}(?:[-_](?:[a-z]{2,20}|\d{1,8})){0,5}$"#),
               !t.norm.has(#"\b(?:key|auth|private|api|code|pin|token|secret|backup|session|login|access|pwd|pass|secure)\b"#) { return false }
            return true
        }
        if (10...200).contains(t.count), !t.has(#"\s|^https?://|^/"#) {
            let chars = t.unicodeScalars
            let kinds = [CharacterSet.uppercaseLetters, .lowercaseLetters,.decimalDigits,
                         CharacterSet(charactersIn:"!@#$%^&*()_+=~?{}")].filter { set in chars.contains(where:set.contains) }
            if kinds.count == 4 {return true}
        }
        return false
    }
}
