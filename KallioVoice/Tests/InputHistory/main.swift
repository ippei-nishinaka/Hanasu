// InputHistory（貼った文の履歴）の単体テスト。scripts/test-phonetic.sh で実行する。
import Foundation

var ng = 0
func check(_ name: String, _ ok: Bool) {
    print(ok ? "OK   \(name)" : "NG   \(name)")
    if !ok { ng += 1 }
}

var h = InputHistory(limit: 3)
check("最初は空", h.entries.isEmpty)
h.add("一つ目です。")
h.add("二つ目です。")
check("新しい順", h.entries.map(\.text) == ["二つ目です。", "一つ目です。"])
h.add("")
h.add("  \n ")
check("空白だけの文は入れない", h.entries.count == 2)
h.add("三つ目です。")
h.add("四つ目です。")
check("上限を超えたら古いものから消す", h.entries.map(\.text) == ["四つ目です。", "三つ目です。", "二つ目です。"])
h.add("二つ目です。")
check("同じ文は先頭に移して重ねない", h.entries.map(\.text) == ["二つ目です。", "四つ目です。", "三つ目です。"])
h.add("1行目\n2行目")
check("改行を含む文はそのまま持つ", h.entries.first?.text == "1行目\n2行目")
h.clear()
check("消すと空", h.entries.isEmpty)

check("題：改行は空白に", InputHistory.title("山本様\n\nいつもお世話になっております。") == "山本様 いつもお世話になっております。")
check("題：長い文は先頭だけ", InputHistory.title(String(repeating: "あ", count: 40), 30) == String(repeating: "あ", count: 30) + "…")
check("題：短い文はそのまま", InputHistory.title("了解です。") == "了解です。")

print(ng == 0 ? "すべて合格" : "不合格 \(ng)件")
exit(ng == 0 ? 0 : 1)
