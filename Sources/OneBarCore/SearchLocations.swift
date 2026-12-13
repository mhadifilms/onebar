import Foundation

/// Spotlight remains the source of general document search. These rules
/// decide which local files onebar may also decode in the background.
struct SearchLocations: Sendable, Equatable {
    static let enabledKey = "automaticContents"
    static let includeKey = "contentSearchFolders"
    static let excludeKey = "excludedSearchFolders"
    static let protectedNames = ["Desktop", "Documents", "Downloads"]
    private static let skip = Set([
        "library","applications","system","music","public","node_modules","deriveddata","pods",
        "caches","contents","__pycache__","site-packages","dist-packages","vendor","bower_components",
        "miniconda3","anaconda3","build","dist","bin","obj","pkg","target","trash"
    ])
    private static let packages = Set(["app","bundle","framework","xcodeproj","xcworkspace","photoslibrary",
        "aplibrary","imovielibrary","fcpbundle","musiclibrary","tvlibrary","photolibrary","sparsebundle","plugin","pkg"])
    static let media = Set(["jpg","jpeg","png","heic","heif","webp","tif","tiff","gif","avif",
                                    "mov","mp4","m4v","pdf","srt","vtt"])
    var enabled: Bool
    let home: URL
    private(set) var included: [URL]
    private(set) var excluded: [URL]

    init(enabled: Bool = true, home: URL = FileManager.default.homeDirectoryForCurrentUser,
         included: [URL] = [], excluded: [URL] = []) {
        self.enabled=enabled
        self.home=home.standardizedFileURL
        self.included=Self.unique(included)
        self.excluded=Self.unique(excluded)
    }
    init(defaults:UserDefaults) {
        func paths(_ key:String) -> [URL] {
            (defaults.stringArray(forKey:key) ?? []).filter{$0.hasPrefix("/")}.map{URL(fileURLWithPath:$0,isDirectory:true)}
        }
        self.init(enabled:defaults.object(forKey:Self.enabledKey) as? Bool ?? true,
                  included:paths(Self.includeKey),excluded:paths(Self.excludeKey))
    }
    func save(_ defaults:UserDefaults) {
        defaults.set(enabled,forKey:Self.enabledKey)
        defaults.set(included.map(\.path),forKey:Self.includeKey)
        defaults.set(excluded.map(\.path),forKey:Self.excludeKey)
    }
    private static func unique(_ urls:[URL]) -> [URL] {
        var paths=Set<String>()
        return urls.filter(\.isFileURL).map(\.standardizedFileURL).filter{paths.insert($0.path).inserted}
    }
    static func contains(_ root:URL,_ url:URL)->Bool {
        let path=root.standardizedFileURL.path
        let candidate=url.standardizedFileURL.path
        return candidate==path || candidate.hasPrefix(path+"/")
    }
    func isExcluded(_ url:URL) -> Bool {
        guard !excluded.isEmpty else {return false}
        // Exclusions should also apply when a user types a differently
        // capitalized path into the bar on a case-insensitive volume.
        let path=url.standardizedFileURL.path.lowercased()
        return excluded.contains {
            let root=$0.path.lowercased()
            return path==root || path.hasPrefix(root+"/")
        }
    }
    @discardableResult mutating func include(_ url:URL) -> Bool {
        let root=url.standardizedFileURL
        guard root.path != home.path,ContentReader.validFolder(root), !isExcluded(root) else {return false}
        if !included.contains(where:{$0.path==root.path}) {included.append(root)}
        return true
    }
    mutating func forget(_ url:URL) {
        included.removeAll{$0.path==url.standardizedFileURL.path}
    }
    @discardableResult mutating func exclude(_ url:URL) -> Bool {
        let root=url.standardizedFileURL
        guard root.isFileURL,root.path != "/",root.path != home.path,
              root.path==root.resolvingSymlinksInPath().path else {return false}
        if !isExcluded(root) {excluded.append(root)}
        return true
    }
    mutating func unexclude(_ url:URL) {
        excluded.removeAll{$0.path==url.standardizedFileURL.path}
    }

    static func skipsDirectory(_ component:String) -> Bool {
        let name=component.lowercased()
        return name.hasPrefix(".") || skip.contains(name) || packages.contains((name as NSString).pathExtension)
    }

    /// Pure metadata filtering. Do not probe protected paths to find out
    /// whether macOS would display a consent dialog.
    func root(for url:URL) -> URL? {
        guard enabled, url.isFileURL, !isExcluded(url), ContentReader.Kind(url) != nil else {return nil}
        // FileManager and FSEvents can return /private/var for a /var
        // selection. Normalize both sides before checking path boundaries.
        guard !url.path.split(separator:"/").contains("..") else {return nil}
        let path=url.standardizedFileURL.path
        let chosen=included.first{path.hasPrefix($0.path+"/")}
        let base=chosen ?? home
        guard path.hasPrefix(base.path+"/") else {return nil}
        let parts=path.dropFirst(base.path.count+1).split(separator:"/")
        guard let first=parts.first, !parts.contains(where:{$0.hasPrefix(".")}) else {return nil}
        if chosen == nil {
            guard Self.media.contains(url.pathExtension.lowercased()),
                  !Self.protectedNames.contains(where:{$0.caseInsensitiveCompare(String(first)) == .orderedSame}) else {return nil}
        }
        for component in parts.dropLast() {
            if Self.skipsDirectory(String(component)) {return nil}
        }
        let directories=parts.dropLast().joined(separator:" ")
        guard directories.isEmpty || !Privacy.sensitive(directories.norm) else {return nil}
        if let chosen {return chosen}
        return parts.count==1 ? home : home.appendingPathComponent(String(first),isDirectory:true)
    }
}
