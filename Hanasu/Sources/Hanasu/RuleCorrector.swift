import Foundation

/// 言い直しを、LLM を使わずに決まりごとで直す（一瞬で終わり、勝手な言い換えも起きない）。
/// 「A、いや、B」「AじゃなくてB」「A違う。B」「A間違えたB」「A、訂正、B」の A を B に置き換え、言い直しの語を消す。
/// 言い直しが文の頭にあり、A がもっと前の文に出ていれば、その前の A を B に置き換えて、言い直しの文を消す
/// （「…東ホールで決まりました。東じゃなくて西ホールです。」→「…西ホールで決まりました。」）。
/// 形が合わないもの・自信がないものは直さずに残し、呼び出し側が LLM に回す。テストからも使えるよう Foundation だけに依存する。
enum RuleCorrector {
    struct Fix: Equatable { var wrong: String; var right: String; var farBack: Bool }

    /// 言い直しの語（長いものから試す）。
    static let words = ["ではなくて", "じゃなくて", "ではなく", "間違えた", "間違い", "違った", "違う", "ちがった", "ちがう", "訂正", "いや", "あっ", "あ"]
    /// 「あ」「あっ」は普通の言葉にも多いので、A と B の両方が数字を含むときだけ言い直しとみなす（「10万、あ、12万8000円」）。
    private static let numericOnly: Set<String> = ["あ", "あっ"]
    /// 言い直しの前後に挟まることがあるつなぎ言葉・言いよどみ（A と B を探すときに飛ばす）。
    /// 「3時、えーっと、いや4時」「3時、いや、えっと、4時」「3時、ちょっと待って、違う4時」など。長いものから試す。
    static let fillers: [String] = [
        // え系
        "え", "えー", "えーー", "えっ", "えと", "えっと", "えーと", "えーっと", "ええ", "ええと", "ええっと", "えーとですね", "えっとですね",
        // あ系
        "あ", "あー", "あーー", "あっ", "あの", "あのー", "あのう", "あのですね", "あれ", "あれっ", "あれー", "ああ",
        // う・ん系
        "う", "うー", "うーん", "うーむ", "うむ", "うん", "うんと", "うーんと", "ん", "んー", "んーと", "んと", "んっと",
        // お系
        "お", "おー", "おっ", "おっと",
        // その・まあ・なんか系
        "その", "そのー", "まあ", "まー", "まぁ", "まあー", "なんか", "なんだっけ", "なんだろう", "なんていうか", "なんて言うか",
        "ほら", "ほー", "そうだ", "そうそう", "そうですね", "ですね", "でー",
        // 言いよどみ・謝り
        "ちょっと", "ちょっと待って", "待って", "ごめん", "ごめんなさい", "すみません", "すいません", "失礼", "失礼しました",
        // 伸ばす音の書き方の揺れ（「あのー」が「あのお」と認識される など）
        "あのお", "そのお", "えっとお", "えーとお", "ええとお", "うーんとお", "んーとお", "まあね", "えーっとですね",
    ].sorted { $0.count > $1.count }

    /// 語の区切りになる助詞など（A は後ろから、B は前から、ここで止める）。
    private static let particles: [String] = ["から", "まで", "より", "なら", "だけ", "ごろ", "です", "でした", "だ", "は", "が", "を", "に", "で", "と", "の", "も", "へ", "や", "か", "ね", "よ"]
    private static let punct = Set("、。，．,.！？!? 　\n「」『』（）()[]［］：:→・*|/")
    private static let honorifics = ["さん", "様", "さま", "くん", "ちゃん", "氏"]
    /// 句点が付かなかった文末の言葉（認識結果で「…できるのかな運じゃなくて分」のように文がつながることがある）。
    private static let sentenceEnds = ["かな", "かね", "ですね", "ですよ", "です", "ます", "ました", "でした", "ください", "だよ", "だね", "よね"]

    /// 直した文と、直した箇所。直せなければ nil。
    static func correct(_ text: String) -> (String, [Fix])? {
        var s = text
        var fixes: [Fix] = []
        // 1か所ずつ直して、残りがあればもう一度探す（最大5か所）。
        for _ in 0..<5 {
            guard let (next, fix) = correctOnce(s) else { break }
            s = next
            fixes.append(fix)
        }
        return fixes.isEmpty ? nil : (s, fixes)
    }

    /// 言い直しらしいか：言い直しの語の前に「直される語」、後ろに「直した語」（漢字・カタカナ・数字・英字の語）があるか。
    /// つなぎ言葉と句読点は飛ばして見る。「まあ、いいや。えっと、それは…」「違うと思います」「それはいやです」は言い直しではない。
    /// 決まりごとで直せなかった文を LLM に回すかどうかの判定に使う（言い直しでない文を LLM が削ることがあった）。
    static func looksLikeCorrection(_ text: String, words: [String]) -> Bool {
        let chars = Array(text)
        for w in (words + Self.words).sorted(by: { $0.count > $1.count }) where !w.isEmpty {
            var i = 0
            while i < chars.count {
                guard matches(chars, at: i, w) else { i += 1; continue }
                // 前：句読点・空白・つなぎ言葉を飛ばし、語の文字（または敬称の終わり）であること。
                var p = i
                var moved = true
                while moved {
                    moved = false
                    while p > 0, punct.contains(chars[p - 1]) { p -= 1; moved = true }
                    if let f = fillers.first(where: { endsWith(chars, at: p, $0) }), p - f.count > 0,
                       isWordChar(chars, p - f.count - 1) || punct.contains(chars[p - f.count - 1]) { p -= f.count; moved = true }
                }
                let before = p > 0 && (isWordChar(chars, p - 1) || honorifics.contains { endsWith(chars, at: p, $0) })
                // 後ろ：句読点・空白・つなぎ言葉を飛ばし、語の文字であること。
                var q = i + w.count
                moved = true
                while moved {
                    moved = false
                    while q < chars.count, punct.contains(chars[q]) { q += 1; moved = true }
                    if let f = fillers.first(where: { matches(chars, at: q, $0) }), q + f.count < chars.count { q += f.count; moved = true }
                }
                let after = q < chars.count && isWordChar(chars, q)
                if before && after { return true }
                i += w.count
            }
        }
        return false
    }

    private static func correctOnce(_ text: String) -> (String, Fix)? {
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            guard let w = words.first(where: { matches(chars, at: i, $0) }) else { i += 1; continue }
            let wEnd = i + w.count
            // A：言い直しの語の前（読点・空白を飛ばす）。敬称（さん・様…）と、漢字・カタカナ・数字・英字が続く部分。
            var aEnd = i
            // 言い直しの語の前の読点・空白と、つなぎ言葉（「3時、あ、いや4時」の「あ」）を飛ばす。
            var skipped = true
            while skipped {
                skipped = false
                while aEnd > 0, chars[aEnd - 1] == "、" || chars[aEnd - 1] == " " || chars[aEnd - 1] == "　" { aEnd -= 1; skipped = true }
                if let f = fillers.first(where: { endsWith(chars, at: aEnd, $0) }), aEnd - f.count > 0, isWordChar(chars, aEnd - f.count - 1) || chars[aEnd - f.count - 1] == "、" {
                    aEnd -= f.count; skipped = true
                }
            }
            var aStart = aEnd
            if let h = honorifics.first(where: { endsWith(chars, at: aStart, $0) }) { aStart -= h.count }
            while aStart > 0, isWordChar(chars, aStart - 1), aEnd - aStart < 12 { aStart -= 1 }
            // A の前は、文の始め・句読点・助詞（ひらがな）でなければならない（語の途中から切らない）。
            if aStart > 0, !punct.contains(chars[aStart - 1]), !isHiragana(chars[aStart - 1]) { i += 1; continue }
            // B：言い直しの語の後ろ（句読点・空白を飛ばす）。漢字・カタカナ・数字・英字が続く部分と、敬称。
            var bStart = wEnd
            // 言い直しの語の後ろの句読点と、つなぎ言葉（「いや、えっと、4時」の「えっと」）を飛ばす。
            var skippedB = true
            while skippedB {
                skippedB = false
                while bStart < chars.count, punct.contains(chars[bStart]) { bStart += 1; skippedB = true }
                if let f = fillers.first(where: { matches(chars, at: bStart, $0) }), bStart + f.count < chars.count,
                   isWordChar(chars, bStart + f.count) || punct.contains(chars[bStart + f.count]) {
                    bStart += f.count; skippedB = true
                }
            }
            var bEnd = bStart
            while bEnd < chars.count, isWordChar(chars, bEnd), bEnd - bStart < 15 { bEnd += 1 }
            if bEnd > bStart, let h = honorifics.first(where: { matches(chars, at: bEnd, $0) }) { bEnd += h.count }
            // B の後ろは、文の終わり・句読点・助詞（です・なら・から…）でなければならない（「困った」の「困」で切らない）。
            if bEnd < chars.count, !punct.contains(chars[bEnd]), !particles.contains(where: { matches(chars, at: bEnd, $0) }) { i += 1; continue }
            let a = String(chars[aStart..<aEnd]), b = String(chars[bStart..<bEnd])
            guard isNounLike(a), isNounLike(b), a != b, !a.hasSuffix(b), !b.isEmpty else { i += 1; continue }
            if numericOnly.contains(w), !(a.contains(where: \.isNumber) && b.contains(where: \.isNumber)) { i += 1; continue }

            // 言い直しが文の頭にあれば、前の文の A を直す。
            // 句点の後ろか、句点が付かなかった文末の言葉（かな・です・ます・ください…）の直後なら、文の頭とみなす。
            let atSentenceStart = aStart == 0 || "。！？!?\n".contains(chars[aStart - 1])
                || sentenceEnds.contains { endsWith(chars, at: aStart, $0) }
            // 前の文に A が無ければ、その場で置き換える（「1月、いや、2月の初旬で」）。
            if atSentenceStart, aStart > 0, let fixed = replaceEarlier(chars, before: aStart, wrong: a, right: b) {
                // 言い直しの文（B の後ろの「です。」なども）を消す。
                var sentEnd = bEnd
                while sentEnd < chars.count, !"。！？!?\n".contains(chars[sentEnd]) { sentEnd += 1 }
                let rest = Array(chars[bEnd..<sentEnd])
                // B の後ろが「です」「だ」程度なら、言い直しだけの文とみなして消す。それ以外は前の文を直さない。
                if !(rest.isEmpty || ["です", "でした", "だ", "で", "ね"].contains(String(rest))) {
                    let out = String(chars[..<aStart]) + b + String(chars[bEnd...])
                    return (out, Fix(wrong: a, right: b, farBack: false))
                }
                var head = fixed
                if sentEnd < chars.count {
                    // 前の文に句点が無かった（「…できるのかな」）ときは、言い直しの文と一緒に消える句点を前の文に付け直す。
                    if let last = head.last, !"。！？!?\n".contains(last) { head.append(chars[sentEnd]) }
                    sentEnd += 1
                }
                let out = String(head) + String(chars[sentEnd...])
                return (out, Fix(wrong: a, right: b, farBack: true))
            }
            let out = String(chars[..<aStart]) + b + String(chars[bEnd...])
            return (out, Fix(wrong: a, right: b, farBack: false))
        }
        return nil
    }

    /// 前の文に出ている A（最後のもの）を B に置き換える。A の後ろが B の終わりと重なる分（「東ホール」と「西ホール」の「ホール」）は B に含める。
    private static func replaceEarlier(_ chars: [Character], before limit: Int, wrong a: String, right b: String) -> [Character]? {
        let head = String(chars[..<limit])
        guard let r = head.range(of: a, options: .backwards) else { return nil }
        let start = head.distance(from: head.startIndex, to: r.lowerBound)
        let end = start + a.count
        // A の直後に続く文字と、B の後半の重なり。
        let following = Array(chars[end..<limit])
        let bc = Array(b)
        var overlap = 0
        for k in stride(from: min(bc.count - 1, following.count), through: 1, by: -1) where Array(bc.suffix(k)) == Array(following.prefix(k)) {
            overlap = k; break
        }
        var out = Array(chars[..<start]) + bc + Array(chars[(end + overlap)..<limit])
        // 前の文の終わりの句読点はそのまま。
        while let last = out.last, last == " " || last == "　" { out.removeLast() }
        return out
    }

    private static func matches(_ chars: [Character], at i: Int, _ w: String) -> Bool {
        let wc = Array(w)
        guard i + wc.count <= chars.count else { return false }
        return Array(chars[i..<(i + wc.count)]) == wc
    }

    /// chars[pos-1] と chars[pos] の間が A の始まり（前が句読点か助詞の終わり）か。
    private static func isBoundary(_ chars: [Character], before pos: Int) -> Bool {
        let prev = chars[pos - 1]
        if punct.contains(prev) { return !(prev == "," && pos >= 2 && chars[pos - 2].isNumber) }
        return particles.contains { p in
            let pc = Array(p)
            return pos >= pc.count && Array(chars[(pos - pc.count)..<pos]) == pc
        }
    }

    /// chars[pos] から先が B の終わり（句読点か助詞）か。
    private static func isBoundary(_ chars: [Character], at pos: Int) -> Bool {
        let c = chars[pos]
        if punct.contains(c) { return !(c == "," && pos + 1 < chars.count && chars[pos + 1].isNumber && pos > 0 && chars[pos - 1].isNumber) }
        return particles.contains { matches(chars, at: pos, $0) }
    }

    /// 語を作る文字か（漢字・カタカナ・長音・数字・英字。数字の間の「,」も含める）。
    private static func isWordChar(_ chars: [Character], _ k: Int) -> Bool {
        let c = chars[k]
        if c == ",", k > 0, k + 1 < chars.count, chars[k - 1].isNumber, chars[k + 1].isNumber { return true }
        if c.isNumber || c.isASCII && c.isLetter { return true }
        return c.unicodeScalars.allSatisfy { u in
            (0x4E00...0x9FFF).contains(u.value) || (0x3400...0x4DBF).contains(u.value) || u == "々"
                || (0x30A1...0x30FA).contains(u.value) || u == "ー" || (0xFF10...0xFF19).contains(u.value) || (0xFF21...0xFF5A).contains(u.value)
        }
    }
    private static func isHiragana(_ c: Character) -> Bool { c.unicodeScalars.allSatisfy { (0x3041...0x3096).contains($0.value) } }
    private static func endsWith(_ chars: [Character], at end: Int, _ w: String) -> Bool {
        let wc = Array(w)
        return end >= wc.count && Array(chars[(end - wc.count)..<end]) == wc
    }

    /// 名詞らしいか：空でなく、ひらがなだけでなく、敬称を除いた終わりがひらがなでない（「困った」「かも」などを除く）。
    private static func isNounLike(_ s: String) -> Bool {
        guard !s.isEmpty else { return false }
        var t = s
        for h in honorifics where t.hasSuffix(h) && t.count > h.count { t = String(t.dropLast(h.count)) }
        guard let last = t.unicodeScalars.last else { return false }
        if (0x3041...0x3096).contains(last.value) { return false }
        return !t.unicodeScalars.allSatisfy { (0x3041...0x3096).contains($0.value) || $0 == "ー" }
    }
}
