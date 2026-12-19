/// 録音中に Delete で消した文字を覚えておき、認識の文が書き換わっても（途中経過の書き直し・停止時の正確な認識・
/// 画面の語への置き換え）、同じところを消したままにする。
///
/// 認識の文（消す前の文）が変わるたびに update で渡す。前の文と新しい文を比べ（前後の一致＋間は最長共通部分列）、
/// 消した文字の印を新しい文の同じ文字へ移す。書き換わった区間の中の印は、区間の長さの比で移す
/// （「散字から」を消して「3時から」と言い直し、停止時に正確な認識で「3時から3時から」になったら、前の「3時から」を消す）。
struct DeleteTracker {
    private(set) var raw: [Character] = []
    private var deleted: [Bool] = []
    /// 消した文字の数（Delete を押して消せた回数）。
    private(set) var presses = 0

    var hasDeletions: Bool { deleted.contains(true) }

    mutating func reset() {
        raw = []; deleted = []; presses = 0
    }

    /// 認識の文（消す前）が変わったら呼ぶ。
    mutating func update(_ text: String) { update(Array(text)) }

    mutating func update(_ new: [Character]) {
        guard new != raw else { return }
        defer { raw = new }
        guard hasDeletions else { deleted = Array(repeating: false, count: new.count); return }
        deleted = Self.carry(deleted, from: raw, to: new)
    }

    /// 見えている最後の文字を消す。消せたら true。
    @discardableResult
    mutating func deleteLast() -> Bool {
        guard let i = deleted.lastIndex(of: false) else { return false }
        deleted[i] = true
        presses += 1
        return true
    }

    /// 消した文字を除いた文。
    func apply() -> String { apply(0..<raw.count) }

    /// 文の一部（raw の位置の範囲）から、消した文字を除いたもの。
    func apply(_ range: Range<Int>) -> String {
        let r = range.clamped(to: 0..<raw.count)
        var s = ""
        for i in r where !deleted[i] { s.append(raw[i]) }
        return s
    }

    /// 前の文の印を、新しい文の位置へ移す。
    static func carry(_ marks: [Bool], from old: [Character], to new: [Character]) -> [Bool] {
        var out = Array(repeating: false, count: new.count)
        // 前の一致・後ろの一致
        var p = 0
        while p < old.count, p < new.count, old[p] == new[p] { p += 1 }
        var s = 0
        while s < old.count - p, s < new.count - p, old[old.count - 1 - s] == new[new.count - 1 - s] { s += 1 }
        for i in 0..<p { out[i] = marks[i] }
        for k in 0..<s { out[new.count - 1 - k] = marks[old.count - 1 - k] }
        let oa = p, ob = old.count - s, na = p, nb = new.count - s
        guard ob > oa, marks[oa..<ob].contains(true) else { return out }
        // 間：最長共通部分列で対応を取り、対応した文字は印をそのまま移す。対応しない区間は長さの比で移す。
        let pairs = (ob - oa) * (nb - na) <= 250_000 ? lcsPairs(Array(old[oa..<ob]), Array(new[na..<nb])) : []
        var prevO = oa, prevN = na
        func gap(_ o0: Int, _ o1: Int, _ n0: Int, _ n1: Int) {
            guard o1 > o0, n1 > n0 else { return }
            for j in o0..<o1 where marks[j] {
                out[n0 + (j - o0) * (n1 - n0) / (o1 - o0)] = true
            }
        }
        for (o, n) in pairs {
            gap(prevO, oa + o, prevN, na + n)
            out[na + n] = marks[oa + o]
            prevO = oa + o + 1; prevN = na + n + 1
        }
        gap(prevO, ob, prevN, nb)
        return out
    }

    /// 最長共通部分列の対応（a の位置, b の位置）。
    static func lcsPairs(_ a: [Character], _ b: [Character]) -> [(Int, Int)] {
        let n = a.count, m = b.count
        guard n > 0, m > 0 else { return [] }
        var dp = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                dp[i][j] = a[i] == b[j] ? dp[i + 1][j + 1] + 1 : max(dp[i + 1][j], dp[i][j + 1])
            }
        }
        var out: [(Int, Int)] = []
        var i = 0, j = 0
        while i < n, j < m {
            if a[i] == b[j] { out.append((i, j)); i += 1; j += 1 }
            else if dp[i + 1][j] >= dp[i][j + 1] { i += 1 }
            else { j += 1 }
        }
        return out
    }
}
