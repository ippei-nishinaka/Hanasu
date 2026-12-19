import Foundation

/// 手直しから集めた辞書の候補（candidates.json）。登録するかはユーザーが選ぶ。
@MainActor
final class CandidateStore {
    struct Pending: Codable, Sendable {
        var from: String
        var to: String
        var count: Int
        var lastSeen: Date
        var correction: Correction { Correction(from: from, to: to) }
    }
    private struct File: Codable {
        var pending: [Pending] = []
        /// 「今後聞かない」にしたもの。
        var ignored: [Correction] = []
    }

    private var file = File()
    private static var url: URL { Settings.directory.appendingPathComponent("candidates.json") }

    var pending: [Pending] { file.pending.sorted { $0.lastSeen > $1.lastSeen } }

    init() {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: Self.url), let f = try? dec.decode(File.self, from: data) { file = f }
    }

    /// 候補を足す。辞書に登録済みのものと「今後聞かない」にしたものは除き、聞くべき候補を返す。
    func add(_ found: [Correction], dictionary: PostProcessor.Dictionary) -> [Correction] {
        var ask: [Correction] = []
        for c in found {
            let reading = Kana.reading(of: c.from)
            if dictionary.replace[c.from] == c.to || dictionary.words.contains(where: { $0.word == c.to && $0.reading == reading })
                || file.ignored.contains(c) { continue }
            if let i = file.pending.firstIndex(where: { $0.correction == c }) {
                file.pending[i].count += 1
                file.pending[i].lastSeen = Date()
            } else {
                file.pending.append(Pending(from: c.from, to: c.to, count: 1, lastSeen: Date()))
            }
            ask.append(c)
        }
        save()
        return ask
    }

    /// 辞書に「よみがな（直される前の語の読み）・言葉（直した後の語）」として登録し、候補から外す。
    func register(_ c: Correction) {
        var dict = PostProcessor.loadDictionary()
        let w = PostProcessor.Dictionary.Word(reading: Kana.reading(of: c.from), word: c.to)
        if !dict.words.contains(w) { dict.words.append(w) }
        PostProcessor.save(dict)
        remove(c)
        AppLog.write("辞書に登録（\(dict.words.count)語）")
    }

    /// 候補から外す（今回は登録しない）。次にまた同じ直しをしたら、また聞く。
    func remove(_ c: Correction) {
        file.pending.removeAll { $0.correction == c }
        save()
    }

    /// 候補から外し、今後は聞かない。
    func ignore(_ c: Correction) {
        remove(c)
        if !file.ignored.contains(c) { file.ignored.append(c) }
        save()
    }

    private func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        try? enc.encode(file).write(to: Self.url, options: .atomic)
    }
}
