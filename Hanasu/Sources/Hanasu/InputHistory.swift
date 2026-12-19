import Foundation

/// 貼った文の履歴（Issue #3：入力欄にカーソルが無いまま話して貼り付けが空振りしても、後から呼び出せるように）。
/// アプリのメモリの中だけに持ち、ファイルにもログにも書かない（終了すると消える）。新しい順、最大 limit 件。
/// 同じ文をもう一度入れたら、前のものを消して先頭に移す。
struct InputHistory {
    struct Entry: Equatable {
        let text: String
        let date: Date
    }

    let limit: Int
    /// 新しい順。
    private(set) var entries: [Entry] = []

    init(limit: Int = 20) { self.limit = limit }

    /// 空白だけの文は入れない。
    mutating func add(_ text: String, date: Date = Date()) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        entries.removeAll { $0.text == text }
        entries.insert(Entry(text: text, date: date), at: 0)
        if entries.count > limit { entries.removeLast(entries.count - limit) }
    }

    mutating func clear() { entries = [] }

    /// メニューに出す短い題（改行は空白にし、先頭から n 文字）。
    static func title(_ text: String, _ n: Int = 30) -> String {
        let flat = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        return flat.count > n ? String(flat.prefix(n)) + "…" : flat
    }
}
