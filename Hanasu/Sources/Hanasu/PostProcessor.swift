import Foundation

/// 確定した区間ごとに、その場で整形する（辞書置換・フィラー削除・空白の整理）。
struct PostProcessor: Sendable {
    /// dictionary.json。IME の単語登録のように「よみがな」と「言葉」を並べる（words）。
    /// hints と replace は以前の形式で、設定画面には出さないが、書いてあれば今も効く。
    struct Dictionary: Codable, Sendable {
        struct Word: Codable, Sendable, Hashable {
            var reading: String
            var word: String
        }
        var words: [Word] = []
        var hints: [String] = []
        var replace: [String: String] = [:]

        init() {}
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            words = try c.decodeIfPresent([Word].self, forKey: .words) ?? []
            hints = try c.decodeIfPresent([String].self, forKey: .hints) ?? []
            replace = try c.decodeIfPresent([String: String].self, forKey: .replace) ?? [:]
        }

        /// 以前の形式（replace のキーがかなのもの）を words に移す。かなでないキー（「MuTV」など）は replace に残す。
        mutating func migrate() -> Bool {
            var moved = false
            for (from, to) in replace.sorted(by: { $0.key < $1.key }) where Kana.isKana(from) {
                let w = Word(reading: Kana.hiragana(from), word: to)
                if !words.contains(w) { words.append(w) }
                replace[from] = nil
                moved = true
            }
            // hints のうち日本語の語（「有明」など）は、読みを推して words に移す。英字だけの語は読みが決まらないので残す。
            for h in hints where !words.contains(where: { $0.word == h }) && !h.unicodeScalars.allSatisfy({ $0.isASCII }) {
                words.append(Word(reading: Kana.reading(of: h), word: h))
                moved = true
            }
            hints.removeAll { h in words.contains { $0.word == h } }
            return moved
        }
    }
    struct Fillers: Codable, Sendable {
        /// どこにあっても消す。
        var always: [String] = []
        /// 文頭か読点の直後にあり、後ろに読点か空白が続くときだけ消す（「あの人」などを壊さないため）。
        var standalone: [String] = []
    }

    let dictionary: Dictionary
    private let replacements: [(String, String)]
    private let alwaysRegex: NSRegularExpression?
    private let standaloneRegex: NSRegularExpression?

    /// 音声認識に渡す語彙ヒント（辞書の言葉、hints、置換後の語）。
    var hints: [String] {
        var seen = Set<String>()
        return (dictionary.words.map(\.word) + dictionary.hints + dictionary.replace.values).filter { seen.insert($0).inserted }
    }

    /// 読みの照合（PhoneticMatcher）に使う辞書の語。崩れたカタカナも、読みが近ければ直す。
    var dictionaryTerms: [PhoneticMatcher.Term] {
        dictionary.words.filter { Kana.isKana($0.reading) && !$0.word.isEmpty }
            .map { PhoneticMatcher.Term(text: $0.word, kind: .identifier, reading: $0.reading) }
    }

    init(dictionary: Dictionary, fillers: Fillers) {
        self.dictionary = dictionary
        // よみがなは、ひらがなとカタカナの両方で探す（「さーびすなう」「サービスナウ」→ ServiceNow）。
        var pairs = dictionary.replace.map { ($0.key, $0.value) }
        for w in dictionary.words where w.reading.count >= 2 && !w.word.isEmpty {
            pairs.append((Kana.hiragana(w.reading), w.word))
            pairs.append((Kana.katakana(w.reading), w.word))
        }
        replacements = pairs.sorted { $0.0.count > $1.0.count }
        alwaysRegex = Self.regex(fillers.always) { "(?:\($0))[、,]?\\s*" }
        standaloneRegex = Self.regex(fillers.standalone) { "(^|[。、！？!?]\\s*)(?:\($0))(?:[、,]\\s*|\\s+)" }
    }

    func process(_ segment: String) -> String {
        var s = Self.normalizeSpaces(segment)
        // 先に必ず消すフィラーを消し、その後で文頭に出てきた「あの、」なども消す。
        if let r = alwaysRegex { s = r.stringByReplacingMatches(in: s, range: s.nsRange, withTemplate: "") }
        if let r = standaloneRegex { s = r.stringByReplacingMatches(in: s, range: s.nsRange, withTemplate: "$1") }
        for (from, to) in replacements { s = s.replacingOccurrences(of: from, with: to) }
        s = Self.japaneseAmounts(s)
        s = s.replacingOccurrences(of: "、、", with: "、")
        s = s.replacingOccurrences(of: "、。", with: "。")
        while s.hasPrefix("、") { s.removeFirst() }
        return s
    }

    // MARK: - 読み込み

    static func load() -> PostProcessor {
        var dict: Dictionary = loadJSON("dictionary.json") ?? Dictionary()
        if dict.migrate() {
            save(dict)
            AppLog.write("辞書を「よみがな・言葉」の形式に移した（\(dict.words.count)語、残した replace \(dict.replace.count)件）")
        }
        let fillers: Fillers = loadJSON("fillers.json") ?? Fillers()
        return PostProcessor(dictionary: dict, fillers: fillers)
    }

    /// 設定フォルダのファイルを読む。無ければアプリに同梱した初期サンプルをコピーする。
    private static func loadJSON<T: Decodable>(_ name: String) -> T? {
        let url = Settings.directory.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: url.path),
           let bundled = Bundle.main.url(forResource: (name as NSString).deletingPathExtension, withExtension: "json") {
            try? FileManager.default.copyItem(at: bundled, to: url)
        }
        guard let data = try? Data(contentsOf: url) else { return nil }
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { AppLog.write("\(name) の読み込みに失敗: \(error)"); return nil }
    }

    static var dictionaryURL: URL { Settings.directory.appendingPathComponent("dictionary.json") }

    /// dictionary.json だけを読む（設定画面と辞書の候補の登録で使う）。
    static func loadDictionary() -> Dictionary { loadJSON("dictionary.json") ?? Dictionary() }

    static func save(_ d: Dictionary) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do { try enc.encode(d).write(to: dictionaryURL, options: .atomic) }
        catch { AppLog.write("dictionary.json の書き込みに失敗: \(error)") }
    }

    // MARK: - 金額の書き方

    private static let amountRegex = try! NSRegularExpression(pattern: "(?<![0-9,])([0-9]{1,3}(?:,[0-9]{3})+|[0-9]{5,})(?=円)")

    /// 認識結果の「128,000円」「500,000円」を、日本語の書き方「12万8000円」「50万円」にそろえる（1万円以上の金額だけ）。
    static func japaneseAmounts(_ s: String) -> String {
        let ns = s as NSString
        var out = s
        for m in amountRegex.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
            let digits = ns.substring(with: m.range).replacingOccurrences(of: ",", with: "")
            guard let n = Int(digits), n >= 10_000 else { continue }
            let oku = n / 100_000_000, man = (n / 10_000) % 10_000, rest = n % 10_000
            var t = ""
            if oku > 0 { t += "\(oku)億" }
            if man > 0 { t += "\(man)万" }
            if rest > 0 { t += "\(rest)" }
            out = (out as NSString).replacingCharacters(in: m.range, with: t)
        }
        return out
    }

    // MARK: - 補助

    private static func regex(_ words: [String], _ pattern: (String) -> String) -> NSRegularExpression? {
        let alts = words.filter { !$0.isEmpty }.sorted { $0.count > $1.count }
            .map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        guard !alts.isEmpty else { return nil }
        return try? NSRegularExpression(pattern: pattern(alts))
    }

    private static let cjk = "[\\p{Han}\\p{Hiragana}\\p{Katakana}ー、。！？「」『』（）・]"
    private static let spaceRegex = try! NSRegularExpression(pattern: "(?<=\(cjk))[ \\t]+|[ \\t]+(?=\(cjk))")

    /// 日本語の文字に隣接する空白を消す（英単語同士の間の空白は残す）。
    static func normalizeSpaces(_ s: String) -> String {
        let t = spaceRegex.stringByReplacingMatches(in: s, range: s.nsRange, withTemplate: "")
        // 「改行」で入れた改行の前後の空白も消す。
        // 置き換え先は本物の改行文字にする（テンプレートの "\\n" は「n」になる）。\h は全角空白やノーブレークスペースも含む。
        return newlineSpaceRegex.stringByReplacingMatches(in: t, range: t.nsRange, withTemplate: "\n")
    }
    private static let newlineSpaceRegex = try! NSRegularExpression(pattern: "\\h*\\n\\h*")
}

private extension String {
    var nsRange: NSRange { NSRange(startIndex..., in: self) }
}

/// かなの変換（よみがな用）。
enum Kana {
    static func isKana(_ s: String) -> Bool {
        !s.isEmpty && s.unicodeScalars.allSatisfy { (0x3041...0x30FF).contains($0.value) || $0 == "ー" }
    }
    /// カタカナをひらがなにする。長音「ー」はそのまま残す（applyingTransform は「ー」を「あ」などに変えてしまう）。
    static func hiragana(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.map { u in
            (0x30A1...0x30F6).contains(u.value) ? Unicode.Scalar(u.value - 0x60)! : u
        }))
    }
    static func katakana(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.map { u in
            (0x3041...0x3096).contains(u.value) ? Unicode.Scalar(u.value + 0x60)! : u
        }))
    }
    /// 漢字まじりの文の読みをひらがなで推す（辞書の候補のよみがなに使う。日本語の形態素解析の読みから作る）。
    static func reading(of text: String) -> String {
        if isKana(text) { return hiragana(text) }
        let cf = text as CFString
        let tokenizer = CFStringTokenizerCreate(nil, cf, CFRange(location: 0, length: CFStringGetLength(cf)),
                                                kCFStringTokenizerUnitWord, Locale(identifier: "ja_JP") as CFLocale)
        var out = ""
        var last = 0
        let ns = text as NSString
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            let r = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            if r.location > last { out += ns.substring(with: NSRange(location: last, length: r.location - last)) }
            let token = ns.substring(with: NSRange(location: r.location, length: r.length))
            if let latin = CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String,
               !token.unicodeScalars.allSatisfy({ $0.isASCII }) {
                out += latin.applyingTransform(.latinToHiragana, reverse: false) ?? token
            } else {
                out += token
            }
            last = r.location + r.length
        }
        if last < ns.length { out += ns.substring(from: last) }
        return hiragana(out)
    }
}
