import Foundation

/// LLM の清書結果が「言い直しの部分を直しただけ」かを確かめる安全策。
/// 言い直しの語から離れた場所で内容が消えたり足されたりした場合は、壊れているとみなして整形前を使う。
enum RefineGuard {
    /// 言い直しの語の前で、消えてよい文字数（訂正される側の語句）。
    static let before = 15
    /// 言い直しの語の後ろで、変わってよい文字数（助詞の調整など）。
    static let after = 6
    /// それ以外の場所で変わってよい文字数（句読点と空白は数えない）。
    static let strayLimit = 2

    static func accept(input: String, output: String, words: [String]) -> Bool {
        let a = Array(input), b = Array(output)
        guard !b.isEmpty, b.count <= a.count + 10 else { return false }

        // 言い直しの語の周りだけ、変更を許す。
        var allowed = [Bool](repeating: false, count: a.count + 1)
        for w in words where !w.isEmpty {
            var from = input.startIndex
            while let r = input.range(of: w, range: from..<input.endIndex) {
                let lo = input.distance(from: input.startIndex, to: r.lowerBound)
                let hi = input.distance(from: input.startIndex, to: r.upperBound)
                for i in max(0, lo - before)...min(a.count, hi + after) { allowed[i] = true }
                from = r.upperBound
            }
        }

        var stray = 0
        for op in align(a, b) {
            switch op {
            case .deleted(let i) where !allowed[i] && !isPunct(a[i]): stray += 1
            case .inserted(let j, let at) where !allowed[at] && !isPunct(b[j]): stray += 1
            default: break
            }
        }
        return stray <= strayLimit
    }

    /// 言い直しの無い文を整えたとき（試験中）：句読点と空白を除いて、変わった文字（消えた＋足された）が
    /// 入力の文字数の 20%（最低2文字）以内なら受け入れる。聞き間違いの1〜2語の訂正は通し、言い換えは捨てる。
    static let naturalRatio = 0.2
    static func acceptNatural(input: String, output: String) -> Bool {
        let a = Array(input), b = Array(output)
        guard !b.isEmpty, b.count <= a.count + 10 else { return false }
        var changed = 0
        for op in align(a, b) {
            switch op {
            case .deleted(let i) where !isPunct(a[i]): changed += 1
            case .inserted(let j, _) where !isPunct(b[j]): changed += 1
            default: break
            }
        }
        let content = a.filter { !isPunct($0) }.count
        return changed <= max(2, Int(Double(content) * naturalRatio))
    }

    // MARK: - 事実の検査（数字・URL・英字語・辞書の語）

    private static let numberRegex = try! NSRegularExpression(pattern: "[0-9０-９][0-9０-９,，.．]*")
    private static let asciiRegex = try! NSRegularExpression(pattern: "[A-Za-z][A-Za-z0-9._@/:+-]*[A-Za-z0-9]|[A-Za-z]{2,}")

    /// LLM の結果で、数字・URL・メール・英字語・辞書の語が変わっていないか（比べたアプリの IntegrityValidator に倣う）。
    /// - 出力の数字は、すべて入力にあるものでなければならない（言い直しで消えるのはよいが、新しい数字は作らない）。
    /// - 入力の英字語（URL・メール・識別子を含む）と辞書の語は、出力にも残っていなければならない。
    ///   ただし言い直しの語のすぐ前（訂正される側、前15文字）にあるものは消えてよい。
    /// - 出力の英字語は、すべて入力にあるものでなければならない（AppDelegate をカタカナにする、などを防ぐ）。
    static func keepsFacts(input: String, output: String, words: [String], protected: [String]) -> Bool {
        let inNums = Set(tokens(numberRegex, input).map(normalizeNumber))
        for n in tokens(numberRegex, output) where !inNums.contains(normalizeNumber(n)) { return false }
        let inAscii = tokens(asciiRegex, input), outAscii = Set(tokens(asciiRegex, output))
        for w in outAscii where !inAscii.contains(w) { return false }
        let correctable = correctableRanges(input, words: words)
        func mayDrop(_ w: String) -> Bool {
            var from = input.startIndex
            while let r = input.range(of: w, range: from..<input.endIndex) {
                let lo = input.distance(from: input.startIndex, to: r.lowerBound)
                if !correctable.contains(where: { $0.contains(lo) }) { return false }
                from = r.upperBound
            }
            return true
        }
        for w in Set(inAscii) where !output.contains(w) && !mayDrop(w) { return false }
        for w in protected where w.count >= 2 && input.contains(w) && !output.contains(w) && !mayDrop(w) { return false }
        return true
    }

    private static func tokens(_ re: NSRegularExpression, _ s: String) -> [String] {
        re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range, in: s).map { String(s[$0]) } }
    }

    private static func normalizeNumber(_ s: String) -> String {
        s.applyingTransform(.fullwidthToHalfwidth, reverse: false)?.replacingOccurrences(of: ",", with: "") ?? s
    }

    /// 言い直しの語の前15文字（訂正される側）の範囲。
    private static func correctableRanges(_ s: String, words: [String]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        for w in words where !w.isEmpty {
            var from = s.startIndex
            while let r = s.range(of: w, range: from..<s.endIndex) {
                let lo = s.distance(from: s.startIndex, to: r.lowerBound)
                out.append(max(0, lo - before)..<lo)
                from = r.upperBound
            }
        }
        return out
    }

    private static func isPunct(_ c: Character) -> Bool { "、。，．,.！？!? 　「」".contains(c) }

    private enum Op { case kept, deleted(Int), inserted(Int, at: Int) }

    /// 最長共通部分列で突き合わせ、消えた文字と足された文字（入力側のどの位置か）を返す。
    private static func align(_ a: [Character], _ b: [Character]) -> [Op] {
        let n = a.count, m = b.count
        var dp = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                dp[i][j] = a[i] == b[j] ? dp[i + 1][j + 1] + 1 : max(dp[i + 1][j], dp[i][j + 1])
            }
        }
        var ops: [Op] = []
        var i = 0, j = 0
        while i < n || j < m {
            if i < n, j < m, a[i] == b[j] { ops.append(.kept); i += 1; j += 1 }
            else if j < m, i == n || dp[i][j + 1] >= dp[i + 1][j] { ops.append(.inserted(j, at: i)); j += 1 }
            else { ops.append(.deleted(i)); i += 1 }
        }
        return ops
    }
}
