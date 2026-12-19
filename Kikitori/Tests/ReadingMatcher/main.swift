// ReadingMatcher（画面の日本語の言葉に表記をそろえる）の単体テスト。scripts/test-phonetic.sh で実行する。
import Foundation

let screenText = """
西中地所 様 ご担当 有明 様
KallioVoice（カリオボイス）の打ち合わせ資料 佐藤 田中 本日の会議 確認 サーバー
株式会社ミライテック 担当：渡邊 紗希
"""
let terms = ReadingMatcher.extractTerms(screenText)
print("抜き出し:", terms.map { "\($0.text)=\($0.reading)" }.joined(separator: " "))
let m = ReadingMatcher(terms: terms)

let fix: [(String, String)] = [
    ("にしなかじしょの件です", "西中地所の件です"),
    ("西中自署の件です", "西中地所の件です"),
    ("みらいてっくに送ります", "ミライテックに送ります"),
    ("カリオボイスを起動", "カリオボイスを起動"),   // 同じ表記は変えない
    ("かりおぼいすを起動", "カリオボイスを起動"),
]
let keep: [String] = [
    "砂糖を入れる",           // 「佐藤」が画面にあっても、普通の語「砂糖」は変えない
    "本日の会議を確認します",
    "サーバーを再起動する",
    "明け方に出発",
    "未来の話",
]
var ng = 0
for (i, e) in fix {
    let (o, _) = m.apply(i)
    if o == e { print("OK   直す: \(i) → \(o)") } else { print("NG   直す: \(i) → \(o)（期待 \(e)）"); ng += 1 }
}
for i in keep {
    let (o, _) = m.apply(i)
    if o == i { print("OK   直さない: \(i)") } else { print("NG   直さない: \(i) → \(o)"); ng += 1 }
}
let t0 = Date()
let long = String(repeating: "にしなかじしょの件で本日の会議の資料を確認して、みらいてっくに送ります。", count: 5)
for _ in 0..<20 { _ = m.apply(long) }
print(String(format: "約180文字で1回 %.2fms", Date().timeIntervalSince(t0) * 1000 / 20))
print(ng == 0 ? "すべて合格" : "不合格 \(ng)件")
exit(ng == 0 ? 0 : 1)
