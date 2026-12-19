// DeleteTracker（録音中に Delete で消した文字を、認識の書き換え後も消したままにする）の単体テスト。scripts/test-phonetic.sh で実行する。
import Foundation

// 手順：("u", 文) は認識の文が変わった、("d", 回数) は Delete を押した。最後に apply() が期待どおりか。
enum Step { case u(String), d(Int) }
let cases: [(String, [Step], String)] = [
    ("末尾を消す", [.u("今日は晴れ"), .d(2)], "今日は"),
    ("消してから続けて話す", [.u("今日は晴れ"), .d(2), .u("今日は晴れ雨です")], "今日は雨です"),
    ("言い直し → 正確な認識で書き換わる", [.u("明日の会議は散字から"), .d(4), .u("明日の会議は散字から3時から"),
        .u("明日の会議は3時から3時から")], "明日の会議は3時から"),
    ("改行も消せる", [.u("1行目\n"), .d(1), .u("1行目\n2行目")], "1行目2行目"),
    ("空のときは何もしない", [.d(3), .u("テスト")], "テスト"),
    ("全部消す", [.u("あいう"), .d(5)], ""),
    ("画面の語への置き換えで長さが変わる", [.u("サービスナウで確認しますね"), .d(1), .u("サービスナウで確認しますねはい"),
        .u("ServiceNowで確認しますねはい")], "ServiceNowで確認しますはい"),
    ("前のほうが書き換わっても後ろの印は残る", [.u("きょうはいい天気"), .d(2), .u("きょうはいい天気です"),
        .u("今日はいい天気です")], "今日はいいです"),
    ("消していなければ書き換えにそのまま従う", [.u("あいう"), .u("かきく")], "かきく"),
]
var ng = 0
for (name, steps, expect) in cases {
    var t = DeleteTracker()
    for s in steps {
        switch s {
        case .u(let text): t.update(text)
        case .d(let n): for _ in 0..<n { t.deleteLast() }
        }
    }
    let got = t.apply()
    if got == expect { print("OK   \(name): \(got.debugDescription)") }
    else { print("NG   \(name): \(got.debugDescription)（期待 \(expect.debugDescription)）"); ng += 1 }
}
// 表示用：確定した部分と途中経過に分けて出せる
var t = DeleteTracker()
t.update(Array("確定した") + Array("途中"))
t.deleteLast(); t.deleteLast(); t.deleteLast()
let parts = (t.apply(0..<4), t.apply(4..<6))
if parts == ("確定し", "") { print("OK   分けて表示: \(parts)") } else { print("NG   分けて表示: \(parts)"); ng += 1 }
print(ng == 0 ? "すべて合格" : "不合格 \(ng)件")
exit(ng == 0 ? 0 : 1)
