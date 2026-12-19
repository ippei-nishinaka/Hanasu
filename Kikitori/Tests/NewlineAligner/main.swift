// NewlineAligner（「改行」の位置合わせ）の単体テスト。scripts/test-phonetic.sh で実行する。
import Foundation

// (正確なほうの区間, DictationTranscriber の結果, 期待する出力)
let cases: [([String], String, String)] = [
    (["お疲れ様です。本日の会議の件です。よろしくお願いします。"], "お疲れ様です。\n本日の会議の件です。\nよろしくお願いします。",
     "お疲れ様です。\n本日の会議の件です。\nよろしくお願いします。"),
    // 2つの認識が1文字食い違う（2026-12-05 実話者：2つ目の改行が入らなかった）
    (["テストです。2行目です。2行目です。"], "テストです。\n2行目です。\n3行目です。", "テストです。\n2行目です。\n2行目です。"),
    // 改行を見つける側が「3」を聞き落とし、改行が2つ続いた（2026-12-06 実話者）
    (["テストです。 2行目です。 3行目です。"], "ベストです。\n2行目です。\n\n行目です。", "テストです。\n 2行目です。\n 3行目です。"),
    (["1行目です。 2行目です。"], "1個目です。\n2行目です。", "1行目です。\n 2行目です。"),
    (["資料を送りました。", "ご確認ください。"], "資料を送りました。\nご確認ください。", "資料を送りました。\nご確認ください。"),
    // 「改行」を言葉として話した（正確なほうは「開業コード」）→ 入れない
    (["まるで夢のようです。点数は満点でした。開業コードを確認します。"], "まるで夢のようです。点数は満点でした。\nコードを確認します。",
     "まるで夢のようです。点数は満点でした。開業コードを確認します。"),
    // 改行が無い
    (["今日は晴れです。"], "今日は晴れです。", "今日は晴れです。"),
]
var ng = 0
for (segs, dict, expected) in cases {
    let r = NewlineAligner.align(segments: segs, dictation: dict)
    let out = (r.segments ?? segs).joined()
    if out == expected { print("OK   \(expected.debugDescription)") }
    else { print("NG   \(out.debugDescription)（期待 \(expected.debugDescription)） \(r.stats)"); ng += 1 }
}
// 録音中の表示：「改行」と言った直後（続きをまだ話していない）でも文の終わりに改行を見せる
do {
    let r = NewlineAligner.align(segments: ["お疲れ様です。", ""], dictation: "お疲れ様です。\n", allowTrailing: true)
    let out = (r.segments ?? []).joined()
    if out == "お疲れ様です。\n" { print("OK   表示: 文の終わりの改行") } else { print("NG   表示: \(out.debugDescription)"); ng += 1 }
    let r2 = NewlineAligner.align(segments: ["お疲れ様です。"], dictation: "お疲れ様です。\n")
    if r2.segments == nil { print("OK   貼付: 文の終わりの改行は入れない") } else { print("NG   貼付: 文の終わりに改行を入れた"); ng += 1 }
}
print(ng == 0 ? "すべて合格" : "不合格 \(ng)件")
exit(ng == 0 ? 0 : 1)
