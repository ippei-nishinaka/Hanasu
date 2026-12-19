import Foundation

/// 言い直しを示す語が含まれるときだけ、LLM を通すと判定する。
struct CorrectionDetector: Sendable {
    static let defaultWords = ["いや", "じゃなくて", "違う", "訂正", "間違えた"]

    let words: [String]

    init(words: [String] = CorrectionDetector.defaultWords) {
        self.words = words.filter { !$0.isEmpty }
    }

    /// 言い直しの語を含み、しかも言い直しの形（前に直される語、後ろに直した語）になっているときだけ LLM に回す
    /// （「まあ、いいや。」「違うと思います」を LLM に渡すと、LLM が文を削ることがあった）。
    func needsRefine(_ text: String) -> Bool {
        words.contains { text.contains($0) } && RuleCorrector.looksLikeCorrection(text, words: words)
    }

    /// 清書の単位。文（。！？で区切る）ごとに分け、言い直しの語で始まる文は直前の文とまとめる。
    struct Unit: Equatable, Sendable {
        var text: String
        var needsRefine: Bool
    }

    func units(_ text: String) -> [Unit] {
        var sentences: [String] = []
        var cur = ""
        for ch in text {
            cur.append(ch)
            if "。！？!?\n".contains(ch) { sentences.append(cur); cur = "" }
        }
        if !cur.isEmpty { sentences.append(cur) }

        // 「3時違う。4時で」のように言い直しの語の後ろで文が切れた場合は、次の文ともまとめる。
        var out: [Unit] = []
        var mergeNext = false
        for s in sentences {
            if (mergeNext || startsWithCorrection(s)), let last = out.indices.last {
                out[last].text += s
                out[last].needsRefine = true
            } else {
                out.append(Unit(text: s, needsRefine: needsRefine(s)))
            }
            mergeNext = endsWithCorrection(s)
        }
        return out
    }

    /// 文が言い直しの語で終わる（訂正後の内容が次の文にある）か。
    func endsWithCorrection(_ text: String) -> Bool {
        var t = Substring(text)
        while let c = t.last, "、。！？!? 　".contains(c) { t = t.dropLast() }
        return words.contains { t.hasSuffix($0) }
    }

    /// 文が言い直しの語で始まる（直前の文を訂正している）か。
    func startsWithCorrection(_ text: String) -> Bool {
        let t = text.drop { "、。 　".contains($0) }
        return words.contains { t.hasPrefix($0) }
    }
}
