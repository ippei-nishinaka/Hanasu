import AppKit
import ApplicationServices

/// 辞書の候補（「サービス内」→「ServiceNow」など）。
struct Correction: Codable, Sendable, Hashable {
    var from: String
    var to: String
}

/// 貼り付けた後、入力欄の文字をアクセシビリティ API で見張り、
/// 貼り付けた範囲が手で直されたら、その差分を辞書の候補として返す。
@MainActor
final class CorrectionLearner {
    var onCorrections: (([Correction]) -> Void)?

    private var task: Task<Void, Never>?
    private let pollInterval: Duration = .milliseconds(500)
    /// 直したあと、この時間触られなければ直し終えたとみなす。
    private let settleTime: Duration = .seconds(4)
    private let maxWatch: Duration = .seconds(90)

    /// 貼り付けた直後に呼ぶ。前の見張りは、その時点の結果で締める。
    func watch(pasted: String) {
        finish()
        task = Task { await run(pasted) }
    }

    /// 次の録音を始めるときなどに呼ぶ。それまでの直しは候補にする。
    func finish() {
        task?.cancel()
        task = nil
    }

    private func run(_ pasted: String) async {
        // 貼り付け先のアプリが Cmd+V を処理し終えるのを待つ。
        try? await Task.sleep(for: .milliseconds(300))
        guard let el = Self.focusedElement(), let v0 = Self.value(of: el), let sel = Self.selectedRange(of: el) else {
            AppLog.write("手直しの見張り: この入力欄は文字を読み取れない")
            return
        }
        let doc0 = v0 as NSString
        let p = pasted as NSString
        let start = sel.location - p.length
        guard start >= 0, start + p.length <= doc0.length,
              doc0.substring(with: NSRange(location: start, length: p.length)) == pasted else {
            AppLog.write("手直しの見張り: 貼り付けた位置を特定できない")
            return
        }
        // 貼り付けた範囲の前後は、直す前と同じままのはず。
        let head = doc0.substring(to: start)
        let tail = doc0.substring(from: start + p.length)

        let clock = ContinuousClock()
        let deadline = clock.now + maxWatch
        var previous = v0
        var lastChange = clock.now
        var corrected: String?

        while !Task.isCancelled, clock.now < deadline {
            try? await Task.sleep(for: pollInterval)
            if Task.isCancelled { break }
            guard let cur = Self.focusedElement(), CFEqual(cur, el), let v = Self.value(of: el) else { break }
            if v != previous { previous = v; lastChange = clock.now }
            let doc = v as NSString
            let headLen = (head as NSString).length, tailLen = (tail as NSString).length
            if doc.length >= headLen + tailLen,
               doc.substring(to: headLen) == head,
               doc.substring(from: doc.length - tailLen) == tail {
                corrected = doc.substring(with: NSRange(location: headLen, length: doc.length - headLen - tailLen))
            }
            if let c = corrected, c != pasted, clock.now - lastChange > settleTime { break }
        }

        guard let c = corrected, c != pasted else { return }
        let found = Self.corrections(from: pasted, to: c)
        AppLog.write("手直しを検出 候補\(found.count)件")
        if !found.isEmpty { onCorrections?(found) }
    }

    // MARK: - 差分

    /// 文字の種類（英数字・カタカナ・ひらがな・漢字）のまとまりで比べ、置き換わった部分を取り出す。
    static func corrections(from a: String, to b: String) -> [Correction] {
        let x = tokens(a), y = tokens(b)
        let n = x.count, m = y.count
        var lcs = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                lcs[i][j] = x[i] == y[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
            }
        }
        var result: [Correction] = []
        var i = 0, j = 0
        var fromBuf = "", toBuf = ""
        func flush() {
            var f = fromBuf.trimmingCharacters(in: .whitespaces)
            var t = toBuf.trimmingCharacters(in: .whitespaces)
            fromBuf = ""; toBuf = ""
            // 前後で共通するひらがな（助詞など）は外す: 「あいてに → 相手に」→「あいて → 相手」
            while let a = f.last, let b = t.last, a == b, kind(a) == .hiragana, f.count > 1, t.count > 1 {
                f.removeLast(); t.removeLast()
            }
            while let a = f.first, let b = t.first, a == b, kind(a) == .hiragana, f.count > 1, t.count > 1 {
                f.removeFirst(); t.removeFirst()
            }
            guard !f.isEmpty, !t.isEmpty, f != t, f.count <= 20, t.count <= 30,
                  f.contains(where: { $0.isLetter || $0.isNumber }),
                  t.contains(where: { $0.isLetter || $0.isNumber }) else { return }
            result.append(Correction(from: f, to: t))
        }
        while i < n || j < m {
            if i < n, j < m, x[i] == y[j] {
                flush(); i += 1; j += 1
            } else if j < m, i == n || lcs[i][j + 1] >= lcs[i + 1][j] {
                toBuf += y[j]; j += 1
            } else {
                fromBuf += x[i]; i += 1
            }
        }
        flush()
        return result
    }

    private enum Kind { case latin, katakana, hiragana, han, other }

    private static func kind(_ c: Character) -> Kind {
        guard let u = c.unicodeScalars.first else { return .other }
        switch u.value {
        case 0x30A0...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F: return .katakana
        case 0x3040...0x309F: return .hiragana
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x3005: return .han
        default:
            if c.isASCII, c.isLetter || c.isNumber || c == "-" || c == "." || c == "&" { return .latin }
            if c.isLetter || c.isNumber { return .latin }  // 全角英数字など
            return .other
        }
    }

    /// 同じ種類の文字のまとまりに分ける。英単語の間の空白は、英字のまとまりに含める（"Program Architect"）。
    static func tokens(_ s: String) -> [String] {
        let chars = Array(s)
        var out: [String] = []
        var cur = ""
        var curKind: Kind?
        for (idx, c) in chars.enumerated() {
            var k = kind(c)
            if c == " ", curKind == .latin, idx + 1 < chars.count, kind(chars[idx + 1]) == .latin { k = .latin }
            if k == curKind, k != .other { cur.append(c) }
            else {
                if !cur.isEmpty { out.append(cur) }
                cur = String(c); curKind = k
            }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    // MARK: - アクセシビリティ

    private static func focusedElement() -> AXUIElement? {
        let sys = AXUIElementCreateSystemWide()
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return (ref as! AXUIElement)
    }

    private static func value(of el: AXUIElement) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXValueAttribute as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    private static func selectedRange(of el: AXUIElement) -> CFRange? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(ref as! AXValue, .cfRange, &range) else { return nil }
        return range
    }
}
