# Hanasu（旧 Kikitori・KallioVoice）引き継ぎ（2026-12-03、会社の Mac → 自宅の Mac）

> 2026-12-19 にアプリ名を Kikitori に、2026-12-20 に Hanasu に変えた（Issue #7）。以下の `KallioVoice/` は今の `Hanasu/`、`~/Library/Application Support/KallioVoice/` は `~/Library/Application Support/Hanasu/`（旧名のフォルダは初回起動時に自動で移す）、`build/KallioVoice.app` は `build/Hanasu.app` と読み替える。この文書は当時の記録として残す。

最初に `KallioVoice/CLAUDE.md` を読むこと。仕様と開発メモの正本で、決めたこと・試した結果・残りの課題はすべてそこにある。このファイルは、移すときの手順と、CLAUDE.md に書いていない約束ごとだけをまとめたもの。

## 中身
| フォルダ | 中身 |
|---|---|
| `KallioVoice/`（旧 `LocalVoice/`） | ソース一式（`Sources/`、`Tests/`、`scripts/`、`Resources/`、`Package.swift`、`CLAUDE.md`）とテスト音声（`TestAudio/`）。ビルドの成果物（`.build/`、`build/`）は入れていない |
| `user-data/` | 設定と辞書（`settings.json`、`dictionary.json`、`fillers.json`、`candidates.json`）。ログ（app.log、test.log、latency.jsonl）は入れていない |
| `user-data/recordings/` | 本人の声の録音（90秒・15文、`rec-20261203-161506.caf`）、正解の文（`.truth.tsv`）、誤り率を出すスクリプト（`score.py`） |

## 自宅の Mac での準備
1. **必要なもの**：macOS 26 以降（SpeechAnalyzer と Foundation Models を使うため）、Xcode（Swift 6）、Apple Intelligence をオンにすること（言い直しの清書に使う）。
2. **フォルダを置く**：`KallioVoice/`（旧 `LocalVoice/`）を好きな場所に置く（会社では `~/Kallio/LocalVoice`）。
3. **設定と辞書を置く**：`user-data/` の json を `~/Library/Application Support/KallioVoice/` にコピーする（無ければフォルダを作る）。録音も使うなら `recordings/` ごと同じ場所に置く。
4. **マイクの名前**：`settings.json` の `inputDevice` は会社の Mac の `"MacBook Airのマイク"` になっている。自宅の Mac で違えば、アプリのメニューか設定画面で選び直す。
5. **ビルド**：`./scripts/build-app.sh` → `open build/KallioVoice.app`。署名は、最初に見つかったコード署名 ID（会社では「Shotter Dev」）を使い、無ければ ad-hoc になる。ad-hoc だと再ビルドのたびにマイク・アクセシビリティの許可が外れることがあるので、自宅でも固定の ID を作るとよい（`SIGN_IDENTITY="名前" ./scripts/build-app.sh` で指定できる）。
6. **許可**：マイク、アクセシビリティ（ホットキーと貼り付け）、画面収録（画面の OCR。無くても動く）。システム設定の「プライバシーとセキュリティ」でオンにする。
7. **確かめる**：`./scripts/test-phonetic.sh`（単体テスト、すべて合格になるはず）と、`TestAudio/` のテスト音声（CLAUDE.md の開発メモ「テスト音声」）。

## 約束ごと（会社の Claude の記憶にあったもの）
- ユーザーは、辞書を手で増やす方式を好まない。
- オープンウェイトのモデル（特に Qwen、SenseVoice など中国系）は使わない・提案しない。LLM は Apple の Foundation Models に決めてある。
- 音声とテキストを外部に送らない。`app.log` に認識した本文や画面の文字を書かない（件数だけ）。
- パスワード管理アプリは読まない（画面の語・OCR の対象からも除いてある）。
- テストでスピーカーから音を出さない（会社はオフィスのため。自宅で出してよいかは、その時にユーザーに確かめる）。合成音声は `say -v Kyoko -o file.aiff "…"` でファイルに書き出して流す。
- フォルダは git 管理されていないので、コミットしない（自宅で git を使うかは、その時に決める）。

## 自宅の環境で変わること
- 会社の外部ディスプレイ（DELL U2419HC・P2719H、等倍）が無いので、画面の語・OCR の件数や時間は CLAUDE.md の数字と変わる。
- 会社の Mac は MDM（Jamf）の制限下だった。自宅の Mac では、許可のダイアログの出かたが違うことがある。

## 次にやること
- M4：メール返信モード（CLAUDE.md の「メール返信モード」の節とマイルストーン）。メール返信モードのショートカットは、M4 のときに決める（今は Shift＋右Command）。
- 残っている課題（CLAUDE.md の開発メモより）：「来週の月曜いや、火曜日」が「月曜や火曜日」と意味が変わる、長文の言い直しで前半が消える（RefineGuard で防いでいる）、Office の本文はアクセシビリティで取れず OCR でも英字語は数語だけ、2つの認識を並べた分の CPU の負荷は未計測。
