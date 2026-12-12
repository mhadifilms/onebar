// Swift/Accelerate implementation of MaximusAILabs TUA-1, single-observation click and
// action heads. Adapted from cu/model.py and cu/lexicon.py, Apache-2.0. See Resources/Models/tua.
import Accelerate
import Foundation
import zlib

struct PointerItem {
    enum Kind: Int { case button, textbox, checkbox, link, dropdown, option, tab, text }
    var kind: Kind
    var label: String
    var value = ""
    var checked = false, focused = false, expanded = false
    var bounds = CGRect.zero
}

private func sumVectors(_ pieces: Vector...) -> Vector {
    var r = pieces[0]
    for part in pieces.dropFirst() { vDSP_vadd(r,1,part,1,&r,1,vDSP_Length(r.count)) }
    return r
}

private func block(_ vector: Vector, _ index: Int, _ size: Int = 192) -> Vector {
    Array(vector[index*size..<(index+1)*size])
}

final class Pointer: @unchecked Sendable {
    static let shared = try? Pointer()
    private let w: [String:Vector]
    private let lexicon: Vector
    private let bpe: [String:(id:Int,rank:Float)]
    private let pattern = try! NSRegularExpression(pattern:#"[^\s,;:!?"()]+|[,;:!?"()]"#)

    init(root: URL = AppResources.root.appendingPathComponent("Models/tua")) throws {
        let invalid = OnebarError("Unrecognized TUA model.")
        let weights = try Weights.read(root.appendingPathComponent("model.safetensors"))
        let data = try Data(contentsOf: root.appendingPathComponent("needle2_embeddings.npy"))
        guard data.count == 128 + 8192 * 512 * 2,
              String(decoding:data[10..<128],as:UTF8.self).contains("'<f2'"),
              weights["ngram.weight"]?.count == 8192*192, weights["pair_w"]?.count == 8,
              weights["k_el.weight"]?.count == 192*192, weights["enc.layers.5.norm2.weight"]?.count == 192
        else { throw invalid }
        w = weights
        lexicon = data.withUnsafeBytes { bytes in
            UnsafeRawBufferPointer(rebasing:bytes[128...]).bindMemory(to:Float16.self).map { Float($0) }
        }
        let raw = try String(contentsOf:root.appendingPathComponent("needle2_tokenizer.vocab"),encoding:.utf8)
        var dictionary = [String:(Int,Float)]()
        let rows = raw.split(separator:"\n")
        guard rows.count == 8192 else { throw invalid }
        for (i,line) in rows.enumerated() {
            guard let tab = line.lastIndex(of:"\t"), let score = Float(line[line.index(after:tab)...]) else { throw invalid }
            dictionary[String(line[..<tab])] = (i,score)
        }
        bpe = dictionary
    }

    private func split(_ text: String) -> [String] {
        pattern.matches(in:text,range:NSRange(text.startIndex...,in:text)).compactMap {
            Range($0.range,in:text).map { String(text[$0]).lowercased() }
        }
    }
    private func pieces(_ word: String) -> [Int] {
        var s = ( "▁" + word ).unicodeScalars.map(String.init)
        while s.count > 1 {
            var highest = -Float.infinity, at = -1
            for i in 0..<(s.count-1) {
                if let v = bpe[s[i]+s[i+1]], v.rank > highest { highest = v.rank; at = i }
            }
            if at == -1 { break }
            s[at] += s.remove(at:at+1)
        }
        var out = [Int]()
        for str in s {
            if let id = bpe[str]?.id { out.append(id) }
            else { for b in str.utf8 { out.append(bpe[String(format:"<0x%02X>",b)]?.id ?? 3) } }
            if out.count >= 6 { break }
        }
        return Array(out.prefix(6)).filter { $0 > 0 }
    }
    private func grams(_ word: String) -> [Int] {
        func hash(_ str: String) -> Int {
            Int(Array(str.utf8).withUnsafeBufferPointer { crc32(0,$0.baseAddress,UInt32($0.count)) } % 8191) + 1
        }
        var ids = [hash("W:" + word)]
        let p = Array(("<"+word+">").unicodeScalars)
        for n in 2...4 where p.count >= n {
            for i in 0...(p.count-n) {
                ids.append(hash("\(n):"+String(String.UnicodeScalarView(p[i..<(i+n)]))))
                if ids.count == 16 { return ids }
            }
        }
        return ids
    }
    private func mean(_ matrix: Vector, _ indices: [Int], width: Int) -> Vector {
        var r = Vector(repeating:0,count:width)
        if indices.isEmpty { return r }
        matrix.withUnsafeBufferPointer { p in
            for index in indices { vDSP_vadd(p.baseAddress! + index*width,1,r,1,&r,1,vDSP_Length(width)) }
        }
        var k = Float(indices.count)
        vDSP_vsdiv(r,1,&k,&r,1,vDSP_Length(width))
        return r
    }

    /// Row-major input × transposed PyTorch linear weights. A batch may be a single row.
    private func linear(_ x: Vector, _ name: String, underscore: Bool = false) -> Vector {
        let p = name + (underscore ? "_" : ".")
        let weight = w[p+"weight"]!, bias = w[p+"bias"]!
        let n = bias.count, k = weight.count/n, m = x.count/k
        var out = Vector(repeating:0,count:m*n)
        cblas_sgemm(CblasRowMajor,CblasNoTrans,CblasTrans,Int32(m),Int32(n),Int32(k),1,x,Int32(k),weight,Int32(k),0,&out,Int32(n))
        out.withUnsafeMutableBufferPointer { p in
            for i in 0..<m { let row = p.baseAddress! + n*i; vDSP_vadd(row,1,bias,1,row,1,vDSP_Length(n)) }
        }
        return out
    }
    private func norm(_ x: Vector, _ name: String) -> Vector {
        let a = w[name+".weight"]!, b = w[name+".bias"]!
        var out = x
        for base in stride(from:0,to:x.count,by:192) {
            var avg: Float = 0, variance: Float = 0
            for i in base..<(base+192) { avg += x[i] }
            avg /= 192
            for i in base..<(base+192) { let d = x[i]-avg; variance += d*d }
            let scale: Float = 1/sqrt(variance/192 + 0.00001)
            for j in 0..<192 { out[base+j] = (x[base+j]-avg)*scale*a[j]+b[j] }
        }
        return out
    }
    private func attend(_ input: Vector, bias: Vector, layer: String) -> Vector {
        let n = input.count/192
        let joint = linear(input,layer+".self_attn.in_proj",underscore:true)
        var output = Vector(repeating:0,count:input.count)
        joint.withUnsafeBufferPointer { qkv in
            output.withUnsafeMutableBufferPointer { out in
                for h in 0..<4 {
                    let q = qkv.baseAddress! + h*48, k = q+192, v = k+192
                    var scores = block(bias,h,n*n)
                    cblas_sgemm(CblasRowMajor,CblasNoTrans,CblasTrans,Int32(n),Int32(n),48,1/sqrt(48),q,576,k,576,1,&scores,Int32(n))
                    for i in 0..<n {
                        let range = (i*n)..<(i*n+n)
                        let peak = scores[range].max()!
                        var total: Float = 0
                        for j in range { scores[j] = expf(scores[j] - peak); total += scores[j] }
                        for j in range { scores[j] /= total }
                    }
                    cblas_sgemm(CblasRowMajor,CblasNoTrans,CblasNoTrans,Int32(n),48,Int32(n),1,scores,Int32(n),v,576,0,out.baseAddress! + h*48,192)
                }
            }
        }
        return linear(output,layer+".self_attn.out_proj")
    }

    func predict(_ instruction: String, items: [PointerItem]) -> (click:Vector, type:Vector) {
        let words = Array(split(String(instruction.prefix(500))).prefix(40))
        let items = Array(items.prefix(48))
        guard !words.isEmpty, !items.isEmpty else { return ([],[]) }
        let labels = items.map { split(String($0.label.prefix(180))) }
        let values = items.map { split(String($0.value.prefix(120))) }
        let vocabulary = Array(Set(words + (labels+values).flatMap { $0.prefix(6) })).sorted()
        var ids = [String:Int](), g = Vector(), p = Vector()
        for (i,s) in vocabulary.enumerated() {
            ids[s] = i
            let word = String(s.prefix(80))
            g += mean(w["ngram.weight"]!,grams(word),width:192)
            p += mean(lexicon,pieces(word),width:512)
        }
        let vectors = sumVectors(linear(g,"word_proj"),linear(p,"lex_proj"))
        let seg = w["seg.weight"]!
        let n = 1 + words.count + items.count
        let start = words.count + 1
        var x = sumVectors(w["act"]!,linear([0,0],"glob_proj"),block(seg,0))
        let pair = w["pair_w"]!
        var bias = Vector(repeating:0,count:4*n*n)
        for (i,word) in words.enumerated() {
            var matches: Vector = [0,0,0]
            for j in items.indices {
                let a: Float = labels[j].contains(word) ? 1 : 0, b: Float = values[j].contains(word) ? 1 : 0
                matches[0] = max(a,matches[0]); matches[1] = max(b,matches[1])
                for h in 0..<4 {
                    let v = a * pair[h*2] + b * pair[h*2+1]
                    bias[h*n*n+(1+i)*n+start+j] = v
                    bias[h*n*n+(start+j)*n+1+i] = v
                }
            }
            x += sumVectors(block(vectors,ids[word]!),block(w["ins_pos.weight"]!,i),linear(matches,"imatch_proj"),block(seg,1))
        }
        func features(_ t: [String]) -> Vector {
            if t.isEmpty { return [0,0] }
            let inWords = t.filter { words.contains($0) }.count
            let contiguous = words.indices.contains { i in words[i...].starts(with:t) }
            return [Float(inWords)/Float(t.count),contiguous ? 1 : 0]
        }
        func pool(_ t: [String]) -> Vector { mean(vectors,t.prefix(6).map { ids[$0]! },width:192) }
        for (i,e) in items.enumerated() {
            let b = e.bounds
            let flags: Vector = [e.checked ? 1:0,e.focused ? 1:0,e.expanded ? 1:0,Float(b.minX),Float(b.minY),Float(b.width),Float(b.height)]
            var phase = Vector(repeating:0,count:32)
            vDSP_mmul(flags,1,w["freqs"]!,1,&phase,1,1,32,7)
            let fourier = phase.map(sinf) + phase.map(cosf) + flags
            x += sumVectors(pool(labels[i]),linear(pool(values[i]),"val_proj"),block(w["role.weight"]!,e.kind.rawValue),
                            linear(fourier,"flag_proj"),linear(features(labels[i])+features(values[i]),"ematch_proj"),block(seg,2))
        }
        // A single stateless observation needs no masked history or batch-padding positions.
        for i in 0..<6 {
            let key = "enc.layers.\(i)"
            x = sumVectors(x,attend(norm(x,key+".norm1"),bias:bias,layer:key))
            var f = linear(norm(x,key+".norm2"),key+".linear1")
            for j in f.indices { f[j] = 0.5*f[j]*(1+erff(f[j]*0.7071067811865476)) }
            x = sumVectors(x,linear(f,key+".linear2"))
        }
        x = norm(x,"norm")
        let a = block(x,0)
        let query = block(linear(a,"q"),0)
        let keys = linear(Array(x[(start*192)...]),"k_el")
        return (items.indices.map { Weights.dot(query,block(keys,$0))/sqrt(192) },linear(a,"type_head"))
    }
}
