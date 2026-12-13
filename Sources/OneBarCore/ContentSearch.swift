import Foundation

/// One page, frame, subtitle cue, or passage. Keep the original for snippets,
/// but normalize just once while reading the file.
struct ContentPassage: Sendable {
    let text: String
    let key: String
    let source: String
    let time:Double?
    init(_ text:String, source:String,time:Double? = nil) {
        self.time=time
        self.text = text.replacing(#"\s+"#,with:" ")
        key = " " + text.norm + " "
        self.source = source
    }
}

/// A content match needs evidence in the body. Embeddings refine the order
/// among lexical matches. Similar subject matter alone isn't enough.
struct ContentQuery: Sendable {
    let terms: [String]
    let literal: String?
    private let phrase: String
    private let vector: Vector

    init?(_ query:LocalQuery) {
        guard !query.privateQuery,query.path == nil,query.filename == nil,!query.isFolderShortcut else {return nil}
        let literal = query.exactPhrase?.norm
        let words = (literal?.words ?? query.keywords).filter { $0.count > 1 && $0.utf8.count <= 80 }
        var seen = Set<String>()
        let unique = Array(words.filter { seen.insert($0).inserted }.prefix(8))
        guard !unique.isEmpty,unique.joined(separator:" ").count >= 3 else {return nil}
        self.terms = unique
        self.literal = literal
        phrase = literal ?? words.prefix(8).joined(separator:" ")
        vector = Potion.shared?.encode(phrase) ?? []
    }

    struct Match {
        let score:Int
        let excerpt:String
        let source:String
        let time:Double?
    }

    func best(in passages:[ContentPassage]) -> Match? {
        var best: (Int,ContentPassage,String)?
        let verbatim = " " + phrase + " "
        for part in passages {
            if Task.isCancelled {return nil}
            let key = part.key
            if key.contains(verbatim) {
                best = (158,part,terms[0])
                break
            }
            guard literal == nil else {continue}
            let hits = terms.filter { key.contains(" "+$0+" ") || ($0.count >= 4 && key.contains(" "+$0)) }
            // No typo expansion for a short word or a weakly related passage.
            guard hits.count >= max(1,terms.count-1) || (terms.count == 1 && terms[0].count >= 6 && key.contains(" "+terms[0].prefix(3))) else {continue}
            var score = 136
            var anchor = hits.first
            if hits.count < terms.count {
                guard let missing = terms.first(where:{!hits.contains($0)}) else {continue}
                let similar = missing.count >= 5 && missing.count <= 30 ? key.split(separator:" ").first(where:{ w in
                    abs(w.count-missing.count) <= 1 && w.first == missing.first && String(w).edits(to:missing,limit:1) <= 1
                }) : nil
                if let similar { score = 121; anchor = anchor ?? String(similar) }
                else if hits.count >= 2 && hits.count*3 >= terms.count*2 {score = 94}
                else {continue}
            }
            if hits.count >= 2, let first=hits.first,let start=key.range(of:" "+first) {
                let range=key[start.lowerBound...].prefix(120)
                if hits.allSatisfy({range.contains(" "+$0)}) {score += 7}
            }
            if let anchor, score > (best?.0 ?? 0) {best=(score,part,anchor)}
        }
        guard let (score,part,anchor)=best else {return nil}
        let excerpt = Self.snippet(part.text,around:anchor)
        let semantic = Weights.dot(vector,Potion.shared?.encode(excerpt) ?? [])
        return Match(score:score+Int(max(0,min(1,semantic))*8),excerpt:excerpt,source:part.source,time:part.time)
    }

    static func snippet(_ text:String,around word:String) -> String {
        let range=text.range(of:word,options:[.caseInsensitive,.diacriticInsensitive,.widthInsensitive])
        let start=range.map {text.index($0.lowerBound,offsetBy:-32,limitedBy:text.startIndex) ?? text.startIndex} ?? text.startIndex
        let value=String(text[start...].prefix(140)).replacing(#"\s+"#,with:" ")
        return (start == text.startIndex ? "" : "…") + value + (text[start...].count > 140 ? "…" : "")
    }
}
