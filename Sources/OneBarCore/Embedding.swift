import Foundation
import Accelerate

typealias Vector = [Float]

/// Reads the float32 subset used by the pinned public checkpoints. No executable model code.
enum Weights {
    static func read(_ url: URL) throws -> [String:Vector] {
        let data = try Data(contentsOf:url, options:.mappedIfSafe)
        let invalid = OnebarError("Invalid local model weights.")
        guard data.count > 8 else { throw invalid }
        let size = data.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
        guard size < data.count - 8, size < 10_000_000 else { throw invalid }
        let first = Int(size) + 8
        guard let header = try JSONSerialization.jsonObject(with:data[8..<first]) as? [String:Any] else { throw invalid }
        var tensors: [String:Vector] = [:]
        for (key,item) in header where key != "__metadata__" {
            guard let item = item as? [String:Any], item["dtype"] as? String == "F32",
                  let offsets = item["data_offsets"] as? [Int], offsets.count == 2,
                  offsets[0] >= 0, offsets[1] > offsets[0], offsets[1] <= (data.count - first),
                  offsets[0] % 4 == 0, offsets[1] % 4 == 0 else { throw invalid }
            tensors[key] = data.withUnsafeBytes { bytes in
                Array(UnsafeRawBufferPointer(rebasing:bytes[(first+offsets[0])..<(first+offsets[1])]).bindMemory(to:Float.self))
            }
        }
        return tensors
    }

    static func dot(_ a: Vector, _ b: Vector) -> Float {
        guard a.count == b.count && !a.isEmpty else { return 0 }
        var product: Float = 0
        vDSP_dotpr(a,1,b,1,&product,vDSP_Length(a.count))
        return product
    }
}

/// A native implementation of the pinned Model2Vec wordpiece and mean-pooling path.
final class Potion: @unchecked Sendable {
    static let shared = try? Potion()
    private let vocab: [String:Int]
    private let table: Vector
    init(root: URL = AppResources.root.appendingPathComponent("Models/potion")) throws {
        let tokenizer = try Data(contentsOf:root.appendingPathComponent("tokenizer.json"))
        let json = try JSONSerialization.jsonObject(with:tokenizer) as? [String:Any]
        let model = json?["model"] as? [String:Any]
        guard let vocab = model?["vocab"] as? [String:Int],
              let data = try Weights.read(root.appendingPathComponent("model.safetensors"))["embeddings"],
              vocab.count * 256 == data.count, vocab.values.allSatisfy({ $0 >= 0 && $0 < vocab.count })
        else { throw OnebarError("Local word index is unavailable.") }
        self.vocab = vocab
        self.table = data
    }

    private func pieces(_ word: String) -> [Int] {
        if let token = vocab[word] { return [token] }
        guard word.utf8.count <= 96 else { return [] }
        var start = word.startIndex, ids = [Int]()
        while start < word.endIndex {
            var end = word.endIndex
            let prefix = start == word.startIndex ? "" : "##"
            while end > start && vocab[prefix + word[start..<end]] == nil { end = word.index(before:end) }
            guard end > start, let id = vocab[prefix + word[start..<end]] else { return [] }
            ids.append(id)
            start = end
        }
        return ids
    }

    func encode(_ s: String) -> Vector {
        var result = Vector(repeating:0, count:256)
        let ids = String(s.prefix(750)).words.prefix(64).flatMap(pieces)
        table.withUnsafeBufferPointer { p in
            for id in ids {
                vDSP_vadd(p.baseAddress! + id * 256, 1, result, 1, &result, 1, 256)
            }
        }
        var length = sqrt(Weights.dot(result,result))
        if length > 0 { vDSP_vsdiv(result,1,&length,&result,1,256) }
        return result
    }
}
