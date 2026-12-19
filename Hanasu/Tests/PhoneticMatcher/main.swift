// PhoneticMatcher の単体テスト。scripts/test-phonetic.sh で実行する（アプリとは別にコンパイルする）。
import Foundation

let screen: [PhoneticMatcher.Term] = [
    .init(text: "app.log", kind: .file), .init(text: "latency.jsonl", kind: .file),
    .init(text: "settings.json", kind: .file), .init(text: "test.log", kind: .file),
    .init(text: "ServiceNow", kind: .identifier), .init(text: "PostProcessor", kind: .identifier),
    .init(text: "screenTerms", kind: .identifier), .init(text: "AppDelegate", kind: .identifier),
    .init(text: "refine_corrections", kind: .identifier), .init(text: "MUTB", kind: .acronym),
    .init(text: "JSON", kind: .acronym),
    .init(text: "server", kind: .word), .init(text: "login", kind: .word), .init(text: "instance", kind: .word),
    .init(text: "file", kind: .word), .init(text: "build", kind: .word), .init(text: "swift", kind: .word),
    .init(text: "timeout", kind: .word), .init(text: "engine", kind: .word), .init(text: "screen", kind: .word),
    .init(text: "the", kind: .word), .init(text: "and", kind: .word), .init(text: "Settings", kind: .word),
    .init(text: "latency", kind: .word), .init(text: "process", kind: .word), .init(text: "terms", kind: .word),
]
let m = PhoneticMatcher(terms: screen)

// 直すべき（入力, 期待する出力）
let fix: [(String, String)] = [
    ("アップッドログを確認してください。", "app.logを確認してください。"),
    ("アップロックを確認してください。", "app.logを確認してください。"),
    ("アップドットログを開く", "app.logを開く"),
    ("レイテンシードットジェイソンエルに記録", "latency.jsonlに記録"),
    ("セッティングスドットジェイソンを開く", "settings.jsonを開く"),
    ("ゴーストプロセサーへの処理を見直します。", "PostProcessorへの処理を見直します。"),
    ("ポストプロセッサーの処理", "PostProcessorの処理"),
    ("スクリーンタームズをオフにします", "screenTermsをオフにします"),
    ("スクリーンパームズをオフにします", "screenTermsをオフにします"),
    ("サービスナウのインスタンス", "ServiceNowのインスタンス"),
    ("アップデリゲートを直す", "AppDelegateを直す"),
    ("アップデリヘイトで起動します。", "AppDelegateで起動します。"),  // 実話者（2026-12-03）
    ("エムユーティービーの案件", "MUTBの案件"),
    ("レイテンシードットjソンエルに記録", "latency.jsonlに記録"),
    ("アップドットログ・ファイル", "app.log・ファイル"),
]
// 直してはいけない（普通のカタカナ語、紛らわしいもの）
let keep: [String] = [
    "サーバーログファイルを見る", "アップデートファイルを配る", "ログインボタンを押す", "テストデータベースを作る",
    "アップルストアに行く", "セッティングスクリーンを開く", "デリバリーアプリで頼む",
    "サーバーの設定を変更しました", "ログインしてください", "インスタンスを作る", "ファイルを開く",
    "ビルドが通った", "タイムアウトした", "エンジンを準備", "スクリーンを見る", "ログを見る",
    "プロセスを止める", "レイテンシーが短い", "セッティングを変える", "アップデートします",
    "テストを書く", "アプリを開く", "コミットしない", "デプロイします", "ポストに入れる",
    "サービスを使う", "メールを送る", "ラタンシードジソンルチレンが記録されます", "セピングズドジサンドを",
    "ジェイソンさんに連絡", "ログファイルを見る", "サーバーログを確認", "アップロードする", "スクリーンショットを撮る", "プロセッサーが速い", "セッティングファイル", "サービスデスク", "アップルの製品", "ゴーストタウン", "スイッチを入れる",
]

var fails = 0

// 画面のテキストからの抜き出し
let sample = "tail -f ~/Library/Application Support/KallioVoice/app.log と latency.jsonl。ServiceNow の refine_corrections、MUTB、e.g. v1.2.3 example.com the server"
let got = Set(TermExtractor.extract(sample).map { "\($0.text):\($0.kind)" })
for want in ["app.log:file", "latency.jsonl:file", "ServiceNow:identifier", "refine_corrections:identifier", "MUTB:acronym", "server:word"] {
    let ok = got.contains(want); if !ok { fails += 1 }
    print(ok ? "OK  " : "NG  ", "抜き出し:", want)
}
for bad in ["example.com:file", "the:word", "e.g:file"] {
    let ok = !got.contains(bad); if !ok { fails += 1 }
    print(ok ? "OK  " : "NG  ", "抜き出さない:", bad)
}
for (input, want) in fix {
    let (got, reps) = m.apply(input)
    let ok = got == want
    if !ok { fails += 1 }
    print(ok ? "OK  " : "NG  ", "直す:", input, "→", got, reps.map { "[\($0.from)→\($0.to) d=\(String(format: "%.3f", $0.distance)) 2位=\(String(format: "%.3f", $0.secondDistance))]" }.joined())
}
for input in keep {
    let (got, reps) = m.apply(input)
    let ok = got == input
    if !ok { fails += 1 }
    print(ok ? "OK  " : "NG  ", "直さない:", input, ok ? "" : "→ \(got) " + reps.map { "[\($0.from)→\($0.to) d=\(String(format: "%.3f", $0.distance))]" }.joined())
}
// 辞書の語（よみがなで登録したもの）。綴りではなく、登録した読みで照合する。
let dict = PhoneticMatcher(terms: screen.filter { $0.text != "ServiceNow" } + [
    .init(text: "ServiceNow", kind: .identifier, reading: "さーびすなう"),
    .init(text: "西中地所", kind: .identifier, reading: "にしなかじしょ"),
    .init(text: "Kallio", kind: .identifier, reading: "かりお"),
])
for (input, want) in [("サービスナオのインスタンス", "ServiceNowのインスタンス"), ("ニシナカジショの案件", "西中地所の案件")] {
    let (got, _) = dict.apply(input)
    let ok = got == want
    if !ok { fails += 1 }
    print(ok ? "OK  " : "NG  ", "辞書の読みで直す:", input, "→", got)
}
for input in keep {
    let (got, _) = dict.apply(input)
    if got != input { fails += 1; print("NG   辞書ありで直さない:", input, "→", got) }
}
// 画面の語が多いとき（全ディスプレイで約1000件）の速さと、誤置換が増えないか。
var rng = SystemRandomNumberGenerator()
let syll = ["get","set","user","data","file","view","model","list","item","load","save","node","task","time","name","path","test","main","core","tool"]
var many = screen
for _ in 0..<1000 {
    let a = syll.randomElement(using: &rng)!, b = syll.randomElement(using: &rng)!.capitalized
    many.append(.init(text: a + b, kind: .identifier))
}
let big = PhoneticMatcher(terms: many)
for input in keep {
    let (got, _) = big.apply(input)
    if got != input { fails += 1; print("NG   1000語で直さない:", input, "→", got) }
}
let tb = Date()
for _ in 0..<5 { _ = big.apply("次にアップロックを確認して、サーバーにログインしてからゴーストプロセサーを直します。レイテンシードットジェイソンエルも見ます。") }
print(String(format: "1000語で1文あたり %.1fms", Date().timeIntervalSince(tb) * 1000 / 5))
let t0 = Date()
for _ in 0..<20 { _ = m.apply("次にアップロックを確認して、サーバーにログインしてからゴーストプロセサーを直します。") }
print(String(format: "1文あたり %.2fms", Date().timeIntervalSince(t0) * 1000 / 20))
print(fails == 0 ? "すべて合格" : "不合格 \(fails) 件")
exit(fails == 0 ? 0 : 1)
