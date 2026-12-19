import CoreServices
import Foundation

/// 画面の日本語の言葉（固有名詞など）に、読みが同じで表記が違う認識結果をそろえる（「西中自署」→「西中地所」、
/// 「かりお」→「カリオ」）。英字語は PhoneticMatcher が受け持ち、こちらは漢字・カタカナの語を受け持つ。
/// 読みが**まったく同じ**ときだけ置き換える（近いだけでは置き換えない）。テストからも使えるよう Foundation と CoreServices だけに依存する。
struct ReadingMatcher: Sendable {
    struct Term: Sendable, Hashable {
        var text: String
        var reading: String  // ひらがな
    }

    /// 読み → 表記。同じ読みで表記が2つ以上ある語は、どちらか決められないので使わない。
    private let byReading: [String: String]
    var isEmpty: Bool { byReading.isEmpty }
    var count: Int { byReading.count }

    /// 読みの短い語は偶然に一致しやすいので、ひらがなで3文字以上の語だけ使う。
    static let minReading = 3

    init(terms: [Term]) {
        var map: [String: String] = [:]
        var ambiguous = Set<String>()
        for t in terms where t.reading.count >= Self.minReading && t.text != t.reading {
            if let e = map[t.reading], e != t.text { ambiguous.insert(t.reading) } else { map[t.reading] = t.text }
        }
        for r in ambiguous { map[r] = nil }
        byReading = map
    }

    /// 文の中で、読みが画面の言葉と同じで表記が違う部分（1〜4語のまとまり）を置き換える。
    /// 1語だけのまとまりが macOS の辞書に載っている普通の語（「砂糖」など）なら置き換えない（「佐藤」が画面にあっても）。
    func apply(_ text: String) -> (String, Int) {
        guard !byReading.isEmpty, !text.isEmpty else { return (text, 0) }
        let tokens = Self.tokens(text)
        guard !tokens.isEmpty else { return (text, 0) }
        let ns = text as NSString
        var out = ""
        var last = 0
        var i = 0
        var count = 0
        while i < tokens.count {
            var matched: (end: Int, word: String)?
            var reading = ""
            for j in i..<min(i + 4, tokens.count) {
                // 語の間に別の文字（句読点・英字など）を挟むまとまりは作らない。
                if j > i, tokens[j].range.location != tokens[j - 1].range.location + tokens[j - 1].range.length { break }
                guard let r = tokens[j].reading else { break }
                reading += r
                let span = NSRange(location: tokens[i].range.location,
                                   length: tokens[j].range.location + tokens[j].range.length - tokens[i].range.location)
                let surface = ns.substring(with: span)
                // 文の中での読みと、そのまとまりだけを読んだときの読み（画面の言葉と同じ読み方）の両方で探す。
                // 「西中自署」は文の中では「にし・なか・じしょ」、単独では「にしちゅうじしょ」と読まれることがある。
                let alone = surface.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) ? Self.reading(of: surface) : nil
                if let w = byReading[reading] ?? alone.flatMap({ byReading[$0] }),
                   surface != w, !(j == i && Self.isCommonWord(surface)) { matched = (j, w) }
            }
            if let m = matched {
                out += ns.substring(with: NSRange(location: last, length: tokens[i].range.location - last))
                out += m.word
                last = tokens[m.end].range.location + tokens[m.end].range.length
                count += 1
                i = m.end + 1
            } else {
                i += 1
            }
        }
        guard count > 0 else { return (text, 0) }
        out += ns.substring(from: last)
        return (out, count)
    }

    // MARK: - 画面の言葉を抜き出す

    private static let runRegex = try! NSRegularExpression(pattern: "[\\p{Han}ァ-ヺー々]{2,10}")

    /// 画面のテキストから、漢字・カタカナの言葉（2〜10文字）を抜き出し、読みを付ける。
    /// macOS の辞書に載っている普通の語（「会議」「確認」「サーバー」）は除き、固有名詞らしいものだけ残す。多く出る語から上限まで。
    static func extractTerms(_ text: String, maxTerms: Int = 400, maxCandidates: Int = 600, maxCharacters: Int = 80_000) -> [Term] {
        let t = text.count > maxCharacters ? String(text.prefix(maxCharacters)) : text
        let ns = t as NSString
        var freq: [String: Int] = [:]
        for m in runRegex.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
            let s = ns.substring(with: m.range)
            if s.allSatisfy({ $0 == "ー" }) { continue }
            freq[s, default: 0] += 1
            // 漢字とカタカナが混ざるもの（「株式会社ミライテック」）は、それぞれの部分も言葉として数える。
            for part in scriptParts(s) where part != s && part.count >= 2 { freq[part, default: 0] += 1 }
        }
        var out: [Term] = []
        // 辞書の問い合わせと読みの推定は遅いので、多く出る語から maxCandidates 件だけ調べる。
        for (s, _) in freq.sorted(by: { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }).prefix(maxCandidates) {
            if out.count >= maxTerms { break }
            if isCommonWord(s) { continue }
            for r in readings(of: s) where r.count >= minReading { out.append(Term(text: s, reading: r)) }
        }
        return out
    }

    /// 漢字の部分とカタカナの部分に分ける。
    private static func scriptParts(_ s: String) -> [String] {
        var parts: [String] = []
        var cur = ""
        var curKata: Bool?
        for ch in s {
            let kata = ch.unicodeScalars.allSatisfy { (0x30A1...0x30FA).contains($0.value) || $0 == "ー" }
            if let c = curKata, c != kata { parts.append(cur); cur = "" }
            cur.append(ch); curKata = kata
        }
        if !cur.isEmpty { parts.append(cur) }
        return parts
    }

    // MARK: - 読み

    struct Token { var range: NSRange; var reading: String? }

    /// 日本語の形態素解析で語に分け、それぞれの読み（ひらがな）を付ける。読みが決まらない語（英字・記号）は nil。
    static func tokens(_ text: String) -> [Token] {
        let cf = text as CFString
        let tokenizer = CFStringTokenizerCreate(nil, cf, CFRange(location: 0, length: CFStringGetLength(cf)),
                                                kCFStringTokenizerUnitWord, Locale(identifier: "ja_JP") as CFLocale)
        let ns = text as NSString
        var out: [Token] = []
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            let r = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            let range = NSRange(location: r.location, length: r.length)
            let s = ns.substring(with: range)
            var reading: String?
            if s.unicodeScalars.allSatisfy({ isKanaScalar($0) }) {
                reading = hiragana(s)
            } else if s.unicodeScalars.contains(where: { isJapaneseScalar($0) }),
                      !s.unicodeScalars.contains(where: { $0.isASCII }),
                      let latin = CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String,
                      let h = latin.applyingTransform(.latinToHiragana, reverse: false),
                      h.unicodeScalars.allSatisfy({ isKanaScalar($0) }) {
                reading = h
            }
            out.append(Token(range: range, reading: reading))
        }
        return out
    }

    /// 語の読み（ひらがな）。語全体に読みが付かなければ nil。結果は覚えておく。
    static func reading(of s: String) -> String? {
        if let v = readingCache.withLock({ $0[s] }) { return v }
        let ts = tokens(s)
        let v: String? = !ts.isEmpty && ts.allSatisfy({ $0.reading != nil }) ? ts.compactMap(\.reading).joined() : nil
        readingCache.withLock { $0[s] = v }
        return v
    }
    private static let readingCache = Mutex<[String: String?]>([:])

    /// 画面の言葉の読みの候補。固有名詞は読みを誤って推されることがある（「西中地所」→「にしちゅうじしょ」）ので、
    /// 漢字だけの3〜6文字の語は、2つに分けて読んだもの（「西中」＋「地所」→「にしなかじしょ」）も候補にする。
    static func readings(of s: String) -> [String] {
        var out: [String] = []
        if let r = reading(of: s) { out.append(r) }
        let chars = Array(s)
        if (3...6).contains(chars.count), chars.allSatisfy({ $0.unicodeScalars.allSatisfy { (0x4E00...0x9FFF).contains($0.value) || $0 == "々" } }) {
            for k in 1..<chars.count {
                if let a = reading(of: String(chars[..<k])), let b = reading(of: String(chars[k...])), !out.contains(a + b) { out.append(a + b) }
            }
        }
        return out
    }

    /// カタカナをひらがなにする（長音「ー」はそのまま残す）。
    static func hiragana(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.map { u in
            (0x30A1...0x30F6).contains(u.value) ? Unicode.Scalar(u.value - 0x60)! : u
        }))
    }

    private static func isKanaScalar(_ u: Unicode.Scalar) -> Bool {
        (0x3041...0x3096).contains(u.value) || (0x30A1...0x30FA).contains(u.value) || u == "ー"
    }
    private static func isJapaneseScalar(_ u: Unicode.Scalar) -> Bool {
        isKanaScalar(u) || (0x4E00...0x9FFF).contains(u.value) || (0x3400...0x4DBF).contains(u.value) || u == "々"
    }

    /// macOS の辞書（Dictionary Services）に、この語がまるごと載っているか（結果は覚えておく）。
    static func isCommonWord(_ word: String) -> Bool {
        if let v = cache.withLock({ $0[word] }) { return v }
        let r = DCSGetTermRangeInString(nil, word as CFString, 0)
        let v = r.location == 0 && r.length == (word as NSString).length
        cache.withLock { $0[word] = v }
        return v
    }
    private static let cache = Mutex<[String: Bool]>([:])
}

/// 小さな排他（Synchronization の Mutex は macOS 15 以降。ここでは NSLock で十分）。
final class Mutex<T>: @unchecked Sendable {
    private var value: T
    private let lock = NSLock()
    init(_ v: T) { value = v }
    func withLock<R>(_ f: (inout T) -> R) -> R { lock.lock(); defer { lock.unlock() }; return f(&value) }
}
