# KallioVoice

Mac のどのアプリでも、ショートカットを押して話すと、整えた日本語を今の入力欄に貼り付ける音声入力アプリです。
音声認識も文章の整形も **すべて Mac の中** で動き、音声も文字も外部に送りません（メニューバー常駐）。

- 話している間から、画面下の HUD に文字が出る。止めてから貼り付けまで約0.1秒（言い直しを LLM で直すときは約0.3〜1秒）
- 「えーと」などのつなぎ言葉を消す。「3時、いや4時」「渋谷じゃなくて恵比寿」のような言い直しは、後の言い方だけを残す
- 「改行」「まる」「てん」で、改行・。・、が入る
- 画面に出ている英字語や固有名詞（app.log、ServiceNow、西中地所 など）に表記をそろえる
- メール返信：選んだメールの文と話した要点から返信文を作る（宛名・名乗り・署名つき）。下書きを確かめてから Enter で貼る
- チャット：話した用件だけを貼る（呼びかけ・挨拶・結びを外す）
- 入力欄にカーソルが無くて貼れなかった文は、メニューの「最近の入力」から貼り直せる

仕様と開発メモの正本は [CLAUDE.md](CLAUDE.md)。

## 必要なもの

- Apple Silicon の Mac、macOS 26 以降（SpeechAnalyzer と Foundation Models を使う）
- Xcode（Swift 6。2026-12-07 時点は Xcode 27.2 でビルド）。Command Line Tools だけでもビルドできる（下の「ビルド」）
- Apple Intelligence をオン（Apple のモデルで清書するとき）
- 清書とメール返信に .gguf のモデルを使う場合は、メモリ 24GB 程度と空き容量（Gemma 4 26B A4B で 14.6GB）

## ビルドと起動

```bash
./scripts/build-app.sh
open build/KallioVoice.app
```

- `build/KallioVoice.app` にまとめて署名する。署名は Apple の開発用証明書（Apple Development。Xcode の Settings › Accounts で Apple ID を追加し、Manage Certificates で作る）があればそれを、無ければ最初に見つかったコード署名 ID を使う（`SIGN_IDENTITY="名前" ./scripts/build-app.sh` で指定）。開発用証明書で「unable to build chain」と出るときは、Apple の中間証明書 [AppleWWDRCAG3.cer](https://www.apple.com/certificateauthority/AppleWWDRCAG3.cer) をキーチェーンに入れる。ad-hoc 署名だと、ビルドのたびにマイク・アクセシビリティの許可が外れることがあるので、キーチェーンアクセスの「証明書アシスタント」で自己署名のコード署名証明書を作っておくとよい。
- Xcode が無く Command Line Tools だけの場合、build-app.sh は入っている macOS 26 系の SDK を自動で使う（Command Line Tools 27 の macOS 27 SDK では SwiftUI のマクロのプラグインが無くビルドできないため）。
- 同梱の llama.cpp（.gguf 用）は、開発用証明書で署名すればアプリと同じ Team ID になり、ライブラリの検証を外さずに読み込める。自己署名の ID（Team ID なし）のときだけ、entitlements でライブラリの検証を外す。
- 署名する ID を変えると、マイク・アクセシビリティ・画面収録・入力監視の許可をやり直す必要がある。

## 許可（システム設定 › プライバシーとセキュリティ）

| 許可 | 用途 | 無いと |
|---|---|---|
| マイク | 録音 | 使えない |
| アクセシビリティ | ホットキー、貼り付け、画面の文字を読む、選んだ文を読む | 貼り付けられない |
| 画面収録 | 画面の OCR（アクセシビリティで読めない文字を補う） | OCR だけ使わない |
| 入力監視 | Caps Lock を Command に割り当てているとき、右Command と見分ける | Caps Lock でも始まる |

ビルドし直して許可が外れたように見えるときは `tccutil reset Accessibility local.kallio.KallioVoice` のあと許可し直す。

## 使い方

| 操作 | キー |
|---|---|
| 音声入力の開始・停止 | 右Command をタップ（トグル） |
| メール返信 | Shift を押しながら右Command |
| チャット（用件だけ） | Option を押しながら右Command |
| 録音を終えて貼り付け | Enter（もう一度ショートカットでも可） |
| 認識した文を1文字消す（録音中。押し続けると続けて消す） | Delete |
| キャンセル | Esc |
| 直前の入力を貼り直す | 既定はなし（設定画面で決める） |

ショートカットは メニューバーの KallioVoice ›「設定…」で変えられる。押している間だけ録音する方式（ホールド）にもできる（settings.json の `activation`）。

### 言い直し

「A、いや、B」「AじゃなくてB」「A違う。B」「A間違えたB」「A、訂正、B」（間につなぎ言葉が入ってもよい）は、決まりごとで B に直す。前の文に出た語を後から言い直すこともできる（「…東ホールで決まりました。東じゃなくて西ホールです。」→「…西ホールで決まりました。」）。決まりごとで直せない言い直しだけ、端末内の LLM で清書する。

### メール返信

1. 返信するメールの本文を選ぶ（ドラッグで選択。選ばなければ要点だけでメールを作る）
2. Shift＋右Command で要点を話す（例：「山本さん宛て。11日の10時でお願いします。資料は前日までに送ります。」）。HUD に「返信元：選んだ文 N文字「…」」か「返信元なし」が出るので、返信元が合っているか話しながら確かめられる
3. 止めると、返信文（宛名・挨拶・名乗り・本文・結び）を作りながら HUD に流し、できたら署名を付けた下書きを HUD に出す
4. 返信を書く欄をクリックして Enter で貼る（Esc でやめる）。貼った文はクリップボードにも残るので、貼れていなければ ⌘V

返信元は使う人が選んだ文だけ（画面全体は読まない）。選んだ文が返信欄の中（Outlook の引用など）にあり、選んだまま Enter を押したときは、選んだ文は消さず、その前に入れる。

### チャット（用件だけ）

1. Slack・Teams・Discord などの入力欄にカーソルを置く
2. Option＋右Command で用件を話す（例：「田中さん、お疲れ様です。画面の部分は今日の17時までに共有します。よろしくお願いします。」）
3. 止めると、通常と同じく整えてから、呼びかけ・挨拶・結びを外して貼り付ける（例：「画面の部分は今日の17時までに共有します。」）

LLM で書き直さず、先頭の呼びかけ・宛先（「田中さん、」「@tanaka」「〇〇さんへ」「〇〇さん宛て」）・挨拶と末尾の結び（「よろしくお願いします」「以上です」など）は外す（「レビューをよろしくお願いします」のような用件の一部や、「山田さんに確認します」の「〇〇さんに」は残す）。

### 貼れなかったとき（最近の入力）

入力欄にカーソルが無いまま話すと、貼り付けは何も起こらずに終わる。そのときは入力欄をクリックしてから、

- メニューバーの KallioVoice ›「最近の入力」で文を選ぶ（カーソルの位置に貼り、クリップボードにも入る）
- または「直前の入力を貼り直す」ショートカット（設定 › 一般 › ショートカットで決める。既定はなし）

履歴は貼った文の新しい順に20件まで。アプリのメモリの中だけに持ち、ファイルにもログにも書かない（終了すると消える）。「履歴を消す」でその場で消せる。

### 返信に使うモデル

設定 › モデル の「メール返信・チャット」で選ぶ（今はメール返信だけが使う）。既定は Gemma 4（Models フォルダにあれば）。メール返信の録音を始めたときに読み込み（約10秒。話している間に進む）、使わなければ外す。Apple のモデルは、メールに対して差出人の立場で書いてしまうことがあった。音声入力の清書のモデルは別に選べる。

### 設定画面（メニュー ›「設定…」）

- **ショートカット**：音声入力、メール返信、チャット、直前の入力を貼り直す（× で外す）
- **メール返信**：名乗り（挨拶の直後に入る）と署名（最後にそのまま付く）
- **一般**：ログイン時に自動で起動する
- **マイク**
- **モデル**：清書と返信に使う LLM。既定は Apple のモデル。`~/Library/Application Support/KallioVoice/Models/` に .gguf を置くと選べる（中国系のモデルは使えない設定）。.gguf は言い直しの語が聞こえたときに読み込み、10分使わなければ外してメモリを返す
- **仕上げ**：言い直しの清書、画面の言葉に表記をそろえる
- **辞書**：よみがな → 言葉（よみがな順。よみがな・言葉で検索できる）
- **高度な設定**：デバッグモード（音声と、認識した文・整えた文を debug.log に残す。端末内だけ）、ログと録音を消す

## ファイル

`~/Library/Application Support/KallioVoice/`

| ファイル | 中身 |
|---|---|
| settings.json | 設定 |
| dictionary.json、fillers.json | 辞書、つなぎ言葉 |
| candidates.json | 手で直した語から作った辞書の候補 |
| app.log | 動作のログ（時間と件数だけ。話した内容は書かない） |
| latency.jsonl | 遅延の計測 |
| debug.log、recordings/ | デバッグモードのときだけ。本文と音声を含む |
| Models/ | .gguf のモデル |

## 開発

```bash
./scripts/test-phonetic.sh   # 照合・言い直し・改行・安全策・Delete・チャット・履歴の単体テスト
open -g "kalliovoice://testfile?path=/abs/TestAudio/k11.aiff&screen=/abs/TestAudio/screen.txt"   # 音声ファイルを流して試す
open -g "kalliovoice://testfile?mode=email&path=/abs/要点.aiff&reply=/abs/メール.txt"          # メール返信を試す（reply=選んだ文の代わり）
open -g "kalliovoice://testfile?mode=email&path=/abs/要点.aiff&review=1"                        # 下書きを HUD に出して待つ。答えは kalliovoice://review?ok=1（貼る）|ok=0（やめる）
open -g "kalliovoice://testfile?mode=chat&path=/abs/用件.aiff"                                   # チャットを試す
```

テスト音声の結果は test.log（本文を含む）、遅延は latency.jsonl。テスト音声は `say -v Kyoko -o file.aiff "…"` で作る（スピーカーから音を出さない）。

URL スキーム：`kalliovoice://toggle | start | stop | cancel`（`?mode=email|chat`）と `kalliovoice://history?paste=1`（直前の入力を貼り直す。`n=2` で2番目、`paste=1` を付けなければクリップボードに入れるだけ）は BetterTouchTool などから呼べる。開発用に `setasr`、`recordtests`、`screenprobe`、`settings`、`requestscreen` がある（CLAUDE.md）。

## 構成

```
マイク → AVAudioEngine → SpeechAnalyzer（速い認識・正確な認識・改行を見つける認識）
      → 辞書・つなぎ言葉 → 画面の言葉に表記をそろえる → 改行 → 言い直し（決まりごと → 必要なら LLM）
      → クリップボード＋Cmd+V
```

詳しくは CLAUDE.md の「構成要素」と「開発メモ」。
