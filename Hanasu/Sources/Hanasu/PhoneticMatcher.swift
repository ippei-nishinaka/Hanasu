import Foundation
import CoreServices

/// 認識結果のカタカナ連続を、画面から拾った英字語（ScreenTerms）と読みの近さで照合し、
/// 十分に近く紛らわしくないときだけ英字語に置き換える。LLM は使わない。
///
/// 誤置換（普通のカタカナ語が画面の語に化ける）を避けることを最優先にする：
/// - カタカナ連続がまるごと macOS の辞書にある語（サーバー、ログイン）なら置き換えない。
/// - 辞書の語の組み合わせ（アップ＋ロック）や、ただの英単語（server）が相手のときは基準を厳しくする。
/// - 1位と2位の近さに差がないときは置き換えない。
///
/// アプリ外のテスト（scripts/test-phonetic.sh）でもそのままコンパイルできるよう、Foundation と CoreServices だけを使う。
struct PhoneticMatcher: Sendable {
    struct Term: Sendable, Hashable {
        enum Kind: Int, Sendable, Comparable {
            case word        // ただの英単語（3文字以上）
            case acronym     // MUTB, JSON
            case identifier  // snake_case, camelCase, ServiceNow
            case file        // app.log, latency.jsonl
            static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
        }
        var text: String
        var kind: Kind
        /// 読み（ひらがな・カタカナ）。辞書の語のように読みがわかっているときは、綴りから推す代わりにこれを使う。
        var reading: String? = nil
    }

    struct Replacement: Sendable {
        var from: String
        var to: String
        var distance: Double
        var secondDistance: Double
    }

    struct Options: Sendable {
        /// 置き換えてよい距離の上限（読みの長さで割った値）。
        var maxDistance = 0.25
        /// 辞書の語の組み合わせのカタカナや、ただの英単語が相手のときの上限。
        var strictDistance = 0.16
        /// 2位（別の語）との距離の差がこれ未満なら置き換えない。
        var minMargin = 0.08
        /// 照合するカタカナ連続の最短の長さ（カナの数）。
        var minKana = 3
        /// 照合に使う読みの最短の長さ（ローマ字の文字数）。
        var minKeyLength = 5
    }

    private struct Candidate: Sendable {
        var term: Term
        var keys: [[UInt8]]
        var lowered: String
    }

    private let candidates: [Candidate]
    private let options: Options
    /// カタカナ語が辞書にあるか（既定は macOS の辞書）。テストでは差し替えられる。
    private let isKnownWord: @Sendable (String) -> Bool

    var isEmpty: Bool { candidates.isEmpty }

    init(terms: [Term], options: Options = Options(),
         isKnownWord: @escaping @Sendable (String) -> Bool = PhoneticMatcher.systemDictionaryContains) {
        self.options = options
        // 同じ部分を何度も辞書に問い合わせるので、結果を覚えておく。
        let cache = KnownWordCache()
        self.isKnownWord = { w in cache.lookup(w, isKnownWord) }
        candidates = terms.compactMap { t in
            let keys = Self.readingKeys(t).filter { $0.count >= options.minKeyLength }
            return keys.isEmpty ? nil : Candidate(term: t, keys: keys.map { Array($0.utf8) }, lowered: t.text.lowercased())
        }
    }

    // MARK: - 置き換え

    func apply(_ text: String) -> (String, [Replacement]) {
        guard !candidates.isEmpty else { return (text, []) }
        let ns = text as NSString
        var out = ""
        var last = 0
        var done: [Replacement] = []
        for m in Self.runRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let run = ns.substring(with: m.range)
            guard let (replaced, reps) = match(run) else { continue }
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last)) + replaced
            last = m.range.location + m.range.length
            done += reps
        }
        guard !done.isEmpty else { return (text, []) }
        out += ns.substring(from: last)
        return (out, done)
    }

    /// カタカナ連続1つを照合する。まるごと、または2つに分けた片方・両方を置き換える。
    private func match(_ run: String) -> (String, [Replacement])? {
        let chars = Array(run)
        guard kanaCount(chars[...]) >= options.minKana, !isKnownWord(run) else { return nil }
        // まるごとの照合と、2つに分けた照合（「スクリーン」＋崩れた語、崩れた語＋「ファイル」など）の近いほうを使う。
        var choice: (String, [Replacement], Double)?
        if let r = best(chars[...]) {
            if r.distance == 0 { return (r.to, [r]) }
            choice = (r.to, [r], r.distance)
        }
        for i in 2..<max(2, chars.count - 1) {
            let r = chars[i...]
            if r.first == "・" || r.first == "." { continue }
            // 区切りの中黒は残す（「アップドットログ・ファイル」→「app.log・ファイル」）。
            let sep = chars[i - 1] == "・" ? "・" : ""
            let l = chars[..<(sep.isEmpty ? i : i - 1)]
            // 分けたときは区切りの位置を選べるぶん偶然に合いやすいので、厳しい基準で照合する。
            // 普通の語の組み合わせになる側（「テストデータ」＋ベース）は置き換えない（testData などに化けるため）。
            let lm = isCompoundOfKnownWords(l) ? nil : best(l, strictOnly: true)
            let rm = isCompoundOfKnownWords(r) ? nil : best(r, strictOnly: true)
            guard lm != nil || rm != nil else { continue }
            // 置き換えない側は、辞書にある語でなければならない（崩れた残りを放置しない）。
            if lm == nil && !isKnownWord(String(l)) { continue }
            if rm == nil && !isKnownWord(String(r)) { continue }
            let reps = [lm, rm].compactMap { $0 }
            let score = reps.map(\.distance).reduce(0, +) / Double(reps.count)
            if choice == nil || score < choice!.2 {
                choice = ((lm?.to ?? String(l)) + sep + (rm?.to ?? String(r)), reps, score)
            }
        }
        return choice.map { ($0.0, $0.1) }
    }

    /// この部分のカタカナにいちばん近い語。基準を満たさなければ nil。
    private func best(_ part: ArraySlice<Character>, strictOnly: Bool = false) -> Replacement? {
        let s = String(part)
        guard kanaCount(part) >= options.minKana, let first = part.first, first != "ー", first != "ッ" else { return nil }
        if isKnownWord(s) { return nil }  // 普通のカタカナ語はそのまま
        let key = Self.normalize(Self.romanize(s))
        guard key.count >= options.minKeyLength else { return nil }
        let k = Array(key.utf8)
        // 置き換えの判定に要るのは、上限＋差（margin）までの距離だけ。それより遠いものは 1 として打ち切る。
        let cutoff = options.maxDistance + options.minMargin

        var scored: [(String, Term, Double)] = []
        for c in candidates {
            var d = 1.0
            for key in c.keys { d = min(d, Self.distance(k, key, cutoff: cutoff)) }
            if d < 1 { scored.append((c.lowered, c.term, d)) }
        }
        // 同じ綴り（大文字小文字違い）は1つにまとめ、構造のある語を優先する。
        var byText: [String: (Term, Double)] = [:]
        for (t, term, d) in scored {
            if let e = byText[t], e.1 < d || (e.1 == d && e.0.kind >= term.kind) { continue }
            byText[t] = (term, d)
        }
        let ranked = byText.values.sorted { $0.1 < $1.1 }
        guard let top = ranked.first else { return nil }
        let second = ranked.count > 1 ? ranked[1].1 : 1
        // ただの英単語（latency, server）はカタカナ語として話すのが普通なので置き換え先にしない。
        // 2位の候補としては数え、構造のある語との取り違えを防ぐ。
        guard top.0.kind != .word else { return nil }
        let strict = strictOnly || isCompoundOfKnownWords(part)
        let limit = strict ? options.strictDistance : options.maxDistance
        guard top.1 <= limit, second - top.1 >= options.minMargin else { return nil }
        return Replacement(from: s, to: top.0.text, distance: top.1, secondDistance: second)
    }

    private func kanaCount(_ s: ArraySlice<Character>) -> Int {
        s.filter { !"ァィゥェォャュョッー・.".contains($0) }.count
    }

    /// 前から辞書の語で切っていって、2つの辞書の語だけでできているか（アップ＋ロック、サーバー＋ログ）。
    /// 3つ以上に切れるものは数えない。2文字の語（デリ、ヘイ…）が多いので、崩れた読み「アップデリヘイト」（AppDelegate）まで
    /// 「アップ＋デリ＋ヘイト」に切れてしまい、厳しい基準で直せなくなるため（2026-12-03 実話者で確認）。
    private func isCompoundOfKnownWords(_ part: ArraySlice<Character>) -> Bool {
        var rest = String(part)
        var pieces = 0
        while !rest.isEmpty {
            var found = 0
            for n in stride(from: rest.count, through: 2, by: -1) where isKnownWord(String(rest.prefix(n))) {
                found = n; break
            }
            if found == 0 { return false }
            pieces += 1
            if pieces > 2 { return false }
            rest = String(rest.dropFirst(found))
        }
        return true
    }

    // MARK: - 辞書

    private final class KnownWordCache: @unchecked Sendable {
        private let lock = NSLock()
        private var map: [String: Bool] = [:]
        func lookup(_ w: String, _ f: (String) -> Bool) -> Bool {
            if let v = lock.withLock({ map[w] }) { return v }
            let v = f(w)
            lock.withLock { map[w] = v }
            return v
        }
    }

    /// macOS の辞書（Dictionary Services）に、この語がまるごと載っているか。
    @Sendable static func systemDictionaryContains(_ word: String) -> Bool {
        let r = DCSGetTermRangeInString(nil, word as CFString, 0)
        return r.location == 0 && r.length == (word as NSString).length
    }

    // MARK: - 読み

    /// カタカナ連続（長音・促音・中黒を含む。間の「.」や、カタカナに挟まれた英字1〜2文字「レイテンシードットjソン」も含める）。
    private static let runRegex = try! NSRegularExpression(
        pattern: "[ァ-ヺー](?:[ァ-ヺー]|[・.](?=[ァ-ヺ])|[A-Za-z]{1,2}(?=[ァ-ヺー]))*")

    /// カタカナをローマ字にする（「アップッドログ」→「appuddorogu」）。「.」は「dotto」、英字は文字の名前で読む。
    static func romanize(_ kana: String) -> String {
        var s = ""
        for c in kana.replacingOccurrences(of: ".", with: "ドット").replacingOccurrences(of: "・", with: "") {
            if c.isASCII, c.isLetter, let name = letterNames[Character(c.lowercased())] { s += name } else { s.append(c) }
        }
        let m = NSMutableString(string: s)
        CFStringTransform(m, nil, kCFStringTransformLatinKatakana, true)
        CFStringTransform(m, nil, kCFStringTransformStripCombiningMarks, false)
        return (m as String).lowercased()
    }

    /// 両方の読みを同じ形にそろえる：l→r、v→b、sh→s、促音・長音（同じ文字の連続）を1つにする など。
    static func normalize(_ s: String) -> String {
        var t = s.lowercased()
        for (a, b) in [("tsu", "tu"), ("shi", "si"), ("chi", "ti"), ("sh", "s"), ("ch", "t"), ("ts", "t"),
                       ("j", "z"), ("l", "r"), ("v", "b"), ("fu", "hu"), ("f", "h"), ("dzu", "zu"),
                       ("wo", "o"), ("ye", "e"), ("thi", "si")] {
            t = t.replacingOccurrences(of: a, with: b)
        }
        var out = ""
        for c in t where c.isLetter && c.isASCII {
            if out.last != c { out.append(c) }
        }
        return out
    }

    /// 語から、カタカナで聞き取られたときの読みの候補を作る（正規化済み）。
    static func readingKeys(_ term: Term) -> [String] {
        if let r = term.reading, !r.isEmpty {
            // romanize はカタカナを前提にしているので、ひらがなの読みはカタカナにしてから読む。
            let key = normalize(romanize(r.applyingTransform(.hiraganaToKatakana, reverse: false) ?? r))
            return key.isEmpty ? [] : [key]
        }
        // 「.」でパーツに分け、各パーツを語に分ける（snake_case, camelCase, 数字の境目）。
        let parts = term.text.split(separator: ".", omittingEmptySubsequences: true).map(String.init)
        var withDot: [String] = [""]
        var noDot: [String] = [""]
        for (i, part) in parts.enumerated() {
            let readings = partReadings(part, isExtension: i > 0)
            func extend(_ acc: [String], sep: String) -> [String] {
                Array(acc.flatMap { a in readings.map { a + (a.isEmpty ? "" : sep) + $0 } }.prefix(12))
            }
            withDot = extend(withDot, sep: "dotto")
            noDot = extend(noDot, sep: "")
        }
        var seen = Set<String>()
        return (withDot + (parts.count > 1 ? noDot : [])).map(normalize).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private static func partReadings(_ part: String, isExtension: Bool) -> [String] {
        var acc = [""]
        for w in splitWords(part) {
            var r: [String] = []
            let isUpper = w.allSatisfy { $0.isUppercase || $0.isNumber }
            if w.allSatisfy(\.isNumber) {
                r = [w.compactMap { digitReadings[$0] }.joined()]
            } else if isUpper && w.count <= 6 {
                r = [spell(w)]
                if w.count >= 3 && w.lowercased().contains(where: { "aeiou".contains($0) }) { r.append(kanaize(w)) }
            } else {
                r = [kanaize(w)]
                // 拡張子（jsonl, md）は1文字ずつ読まれることもある。
                if isExtension && w.count <= 5 { r.append(spell(w)) }
            }
            acc = Array(acc.flatMap { a in r.map { a + $0 } }.prefix(6))
        }
        return acc
    }

    /// snake_case, kebab-case, camelCase, CamelCase, 数字の境目で分ける（「HTTPServer」→ HTTP, Server）。
    static func splitWords(_ s: String) -> [String] {
        var words: [String] = []
        var cur = ""
        let chars = Array(s)
        for (i, c) in chars.enumerated() {
            if c == "_" || c == "-" || c == " " {
                if !cur.isEmpty { words.append(cur); cur = "" }
                continue
            }
            if let p = cur.last {
                let next = i + 1 < chars.count ? chars[i + 1] : nil
                let boundary = (p.isLowercase && c.isUppercase)
                    || (p.isUppercase && c.isUppercase && (next?.isLowercase ?? false))
                    || (p.isNumber != c.isNumber)
                if boundary { words.append(cur); cur = "" }
            }
            cur.append(c)
        }
        if !cur.isEmpty { words.append(cur) }
        return words
    }

    private static let letterNames: [Character: String] = [
        "a": "ei", "b": "bii", "c": "sii", "d": "dii", "e": "ii", "f": "efu", "g": "jii", "h": "eichi",
        "i": "ai", "j": "jei", "k": "kei", "l": "eru", "m": "emu", "n": "enu", "o": "oo", "p": "pii",
        "q": "kyuu", "r": "aaru", "s": "esu", "t": "tii", "u": "yuu", "v": "bui", "w": "daburyuu",
        "x": "ekkusu", "y": "wai", "z": "zetto",
    ]
    private static let digitReadings: [Character: String] = [
        "0": "zero", "1": "wan", "2": "tsuu", "3": "surii", "4": "foo", "5": "faibu",
        "6": "shikkusu", "7": "sebun", "8": "eito", "9": "nain",
    ]

    /// 1文字ずつの読み（MUTB → emuyuutiibii）。
    static func spell(_ w: String) -> String {
        w.lowercased().compactMap { letterNames[$0] ?? digitReadings[$0] }.joined()
    }

    /// 英単語の綴りを、カタカナ化されたときの読みに近いローマ字にする（大まかな規則）。
    /// 例：log → rogu、processor → purosessaa、latency → reitenshii に近い形。
    static func kanaize(_ word: String) -> String {
        var w = word.lowercased()
        let rules: [(String, String)] = [
            ("tion", "shon"), ("sion", "jon"), ("ture", "chaa"), ("ph", "f"), ("th", "s"), ("ck", "k"),
            ("qu", "kw"), ("x", "kus"), ("wh", "w"), ("kn", "n"),
            ("ce", "se"), ("ci", "si"), ("cy", "sii"), ("c", "k"),
            ("ee", "ii"), ("ea", "ii"), ("oo", "uu"), ("ou", "au"), ("ow", "au"), ("ay", "ei"), ("ey", "ei"), ("ai", "ei"),
            ("igh", "ai"), ("ge", "je"), ("gi", "ji"),
        ]
        for (a, b) in rules { w = w.replacingOccurrences(of: a, with: b) }
        // 語末の er/or/ar → aa、子音の後の y → ii、語末の le → ru、語末の黙字 e を落とす。
        for (a, b) in [("er", "aa"), ("or", "aa"), ("ar", "aa"), ("ir", "aa"), ("ur", "aa")] {
            if w.hasSuffix(a) { w = String(w.dropLast(2)) + b }
            w = w.replacingOccurrences(of: a + "s", with: b + "zu")
        }
        // 子音の前の er/ir/ur → aa（service → saabisu）、or → oo（port → pooto）、ar → aa。
        w = w.replacingOccurrences(of: "(?:er|ir|ur|ar)(?=[^aeiouy])", with: "aa", options: .regularExpression)
        w = w.replacingOccurrences(of: "or(?=[^aeiouy])", with: "oo", options: .regularExpression)
        if w.hasSuffix("le") && w.count > 3 { w = String(w.dropLast(2)) + "ru" }
        if w.hasSuffix("y") && w.count > 2 { w = String(w.dropLast()) + "ii" }
        if w.hasSuffix("e") && w.count > 3, let p = w.dropLast().last, !isVowel(p) { w = String(w.dropLast()) }
        // 母音の続かない子音に母音を足す（t, d の後は o、それ以外は u。n はそのまま「ン」）。
        let cs = Array(w)
        var out = ""
        for (i, c) in cs.enumerated() {
            out.append(c)
            guard c.isLetter, !isVowel(c), c != "n", c != "y" else { continue }
            let next = i + 1 < cs.count ? cs[i + 1] : nil
            if let n = next, isVowel(n) || n == "y" || (n == "h" && "sc".contains(c)) || (n == c) { continue }
            if c == "s" && next == "h" { continue }
            if c == "t" && next == "s" { continue }
            out.append(c == "t" || c == "d" ? "o" : "u")
        }
        return out
    }

    private static func isVowel(_ c: Character) -> Bool { "aeiou".contains(c) }

    // MARK: - 距離

    /// 文字どうしの置き換えの重さ（ASCII の表）。母音同士や似た子音は 0.5。
    private static let subCost: [Double] = {
        var t = [Double](repeating: 1, count: 128 * 128)
        let vowels = Array("aeiou".utf8)
        for x in 0..<128 { t[x * 128 + x] = 0 }
        for x in vowels { for y in vowels where x != y { t[Int(x) * 128 + Int(y)] = 0.5 } }
        for p in ["kg", "td", "sz", "pb", "hb", "rd", "mn", "tz", "dz"] {
            let u = Array(p.utf8)
            t[Int(u[0]) * 128 + Int(u[1])] = 0.5
            t[Int(u[1]) * 128 + Int(u[0])] = 0.5
        }
        return t
    }()
    private static let indelCost: [Double] = {
        var t = [Double](repeating: 1, count: 128)
        for v in "aeiou".utf8 { t[Int(v)] = 0.5 }
        return t
    }()

    /// 読みの重み付き編集距離を、長いほうの長さで割った値（0 が同じ、1 がまったく違う）。
    /// 母音同士の取り違えや、母音の有無、似た子音（k/g, t/d, s/z, p/b, h/b）は安く数える。
    /// cutoff を超えるとわかった時点で 1 を返す（多くの語と比べるときに速くするため）。
    static func distance(_ a: [UInt8], _ b: [UInt8], cutoff: Double = 1) -> Double {
        if a.isEmpty || b.isEmpty { return 1 }
        let maxLen = Double(max(a.count, b.count))
        let limit = cutoff * maxLen
        if Double(abs(a.count - b.count)) * 0.5 > limit { return 1 }
        return subCost.withUnsafeBufferPointer { sub in
            indelCost.withUnsafeBufferPointer { indel in
                var prev = [Double](repeating: 0, count: b.count + 1)
                var cur = prev
                for j in 1...b.count { prev[j] = prev[j - 1] + indel[Int(b[j - 1] & 127)] }
                for i in 1...a.count {
                    let ai = Int(a[i - 1] & 127)
                    let da = indel[ai]
                    cur[0] = prev[0] + da
                    var rowMin = cur[0]
                    for j in 1...b.count {
                        let bj = Int(b[j - 1] & 127)
                        let v = min(prev[j] + da, cur[j - 1] + indel[bj], prev[j - 1] + sub[ai * 128 + bj])
                        cur[j] = v
                        if v < rowMin { rowMin = v }
                    }
                    if rowMin > limit { return 1 }
                    swap(&prev, &cur)
                }
                let d = prev[b.count] / maxLen
                return d > cutoff ? 1 : d
            }
        }
    }
}
