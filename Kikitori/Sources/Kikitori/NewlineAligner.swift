import Foundation

/// 「改行」の位置合わせ。DictationTranscriber の結果（改行文字が入っている）を、正確なほうの認識結果と突き合わせ、
/// 改行を入れる場所を決める。テストからも使えるよう Foundation だけに依存する。
///
/// 改行の前後の文字（句読点と空白は除いて最大5文字ずつ）を突き合わせ、前後の両方が合う切れ目（句読点の後ろ）に入れる。
/// 2つの認識は細かく食い違う（「3行目」と「2行目」、「3」の聞き落とし）ので、片側ごとに1文字の食い違い・抜けは許す（その後ろが2文字以上合うとき）。
/// 正確なほうが切れ目に別の文字（「開業コード」の「開業」）を出していれば、前後の両方は合わないので入れない
/// （「改行」を言葉として話したとみなす）。
enum NewlineAligner {
    struct Result {
        var segments: [String]?
        /// 本文を含まない調べ用の数（app.log に書く）。
        var stats: String
    }

    static let ignore = Set("、。，．,.！？!? 　\n")

    /// allowTrailing：文の終わりにも入れる（録音中の表示用。「改行」と言った直後、続きを話す前から改行を見せる）。
    static func align(segments: [String], dictation: String, allowTrailing: Bool = false) -> Result {
        let dict = Array(dictation)
        let found = dict.filter { $0 == "\n" }.count
        guard found > 0, !segments.isEmpty else { return Result(segments: nil, stats: "見つけた \(found)") }
        var spoken = 0, unmatched = 0
        let acc = Array(segments.joined())
        var inserts = Set<Int>()
        for (i, ch) in dict.enumerated() where ch == "\n" {
            let before = Array(dict[..<i].filter { !ignore.contains($0) }.suffix(5))
            let after = Array(dict[(i + 1)...].filter { !ignore.contains($0) }.prefix(5))
            var best: (pos: Int, score: Int)?
            var sawOneSide = false
            for p in 0...acc.count {
                // 切れ目は、句読点・空白の後ろか前、文の始め・終わりだけ。
                guard p == acc.count || p == 0 || ignore.contains(acc[p - 1]) || ignore.contains(acc[p]) else { continue }
                let l = matchSuffix(Array(acc[..<p].filter { !ignore.contains($0) }), before)
                let r = matchPrefix(Array(acc[p...].filter { !ignore.contains($0) }), after)
                guard l >= 1, r >= 1 || after.isEmpty else { if l >= 1 || r >= 1 { sawOneSide = true }; continue }
                if l + r > (best?.score ?? 2) { best = (p, l + r) }
            }
            if best == nil { if sawOneSide { spoken += 1 } else { unmatched += 1 } }
            if var p = best?.pos {
                // 句読点の後ろに入れる（「です。\n」）。
                while p < acc.count, "、。！？!?".contains(acc[p]) { p += 1 }
                if p < acc.count || !after.isEmpty || allowTrailing { inserts.insert(p) }
            }
        }
        let stats = "見つけた \(found)、入れた \(inserts.count)（位置 \(inserts.sorted().map(String.init).joined(separator: ","))/\(acc.count)文字）、言葉とみなした \(spoken)、合わせられない \(unmatched)"
        guard !inserts.isEmpty else { return Result(segments: nil, stats: stats) }
        // 区間ごとに分け直す。
        var out: [String] = []
        var base = 0
        for seg in segments {
            var chars = Array(seg)
            for off in inserts.filter({ $0 > base && $0 <= base + chars.count }).sorted(by: >) { chars.insert("\n", at: off - base) }
            out.append(String(chars))
            base += seg.count
        }
        return Result(segments: out, stats: stats)
    }

    /// 先頭から合う文字数。最初の食い違い1つ（1文字違う・片方に1文字多い）は、その後ろが2文字以上合えば許す
    /// （合った文字だけ数える）。例：「3行目です」と「行目です」（片方が「3」を聞き落とした）は4文字合う。
    static func matchPrefix(_ a: [Character], _ b: [Character]) -> Int {
        let n = exactPrefix(a[...], b[...])
        guard n < a.count, n < b.count else { return n }
        var m = 0
        for (da, db) in [(1, 1), (1, 0), (0, 1)] where n + da <= a.count && n + db <= b.count {
            m = max(m, exactPrefix(a[(n + da)...], b[(n + db)...]))
        }
        return m >= 2 ? n + m : n
    }

    static func matchSuffix(_ a: [Character], _ b: [Character]) -> Int {
        matchPrefix(a.reversed(), b.reversed())
    }

    private static func exactPrefix(_ a: ArraySlice<Character>, _ b: ArraySlice<Character>) -> Int {
        var n = 0
        var i = a.startIndex, j = b.startIndex
        while i < a.endIndex, j < b.endIndex, a[i] == b[j] { n += 1; i += 1; j += 1 }
        return n
    }
}
