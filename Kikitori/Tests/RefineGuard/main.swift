// RefineGuard.keepsFacts（数字・英字語・辞書の語が変わっていないか）の単体テスト。scripts/test-phonetic.sh で実行する。
import Foundation

let words = ["いや", "じゃなくて", "違う", "訂正", "間違えた"]
let protected = ["ServiceNow", "西中地所"]
// (入力, LLM の出力, 受け入れるべきか)
let cases: [(String, String, Bool)] = [
    ("予算は500,000円間違えた600,000円です。", "予算は600,000円です。", true),        // 言い直しで消える数字はよい
    ("予算は500,000円です。", "予算は50万円です。", false),                             // 新しい数字を作った
    ("会議は3時からです。", "会議は4時からです。", false),
    ("AppDelegateで起動します。", "アップデリゲートで起動します。", false),             // 英字語が消えた
    ("app.logを確認してください。", "app.logを確認してください。", true),
    ("詳細は https://example.com/a を見てください", "詳細はを見てください", false),       // URL が消えた
    ("西中地所の件です。", "西中自所の件です。", false),                                  // 辞書の語が消えた
    ("ServiceNowじゃなくてSalesforceで", "Salesforceで", true),                         // 訂正される側の英字語は消えてよい
    ("資料をSlackで送ります", "資料をTeamsで送ります", false),                            // 新しい英字語
    ("１０時じゃなくて11時からです", "11時からです", true),                               // 全角の数字
]
var ng = 0
for (i, o, expect) in cases {
    let got = RefineGuard.keepsFacts(input: i, output: o, words: words, protected: protected)
    if got == expect { print("OK   \(expect ? "通す" : "捨てる"): \(i) → \(o)") } else { print("NG   \(i) → \(o)（期待 \(expect)、結果 \(got)）"); ng += 1 }
}
print(ng == 0 ? "すべて合格" : "不合格 \(ng)件")
exit(ng == 0 ? 0 : 1)
