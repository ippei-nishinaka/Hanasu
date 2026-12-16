import AppKit
import Carbon.HIToolbox
import SwiftUI

/// 設定画面。マイク、言い直しの清書、画面の言葉に表記をそろえる、辞書（よみがな・言葉）を見て直せる。
/// 「保存」で settings.json と dictionary.json に書き、アプリに読み直させる。
@MainActor
final class SettingsWindow {
    private var window: NSWindow?
    /// 保存した後に呼ぶ（AppDelegate が設定を読み直す）。
    var onSave: (() -> Void)?
    /// ショートカットを記録している間 true（AppDelegate が今のホットキーを止める）。
    var onRecordingShortcut: ((Bool) -> Void)?
    /// 最初に開く項目（Pane の rawValue。開発用の URL から）。
    var initialPane: String?

    func show() {
        let view = SettingsView(settings: Settings.load(), dictionary: PostProcessor.loadDictionary(),
                                devices: AudioDevices.inputDevices().map(\.name), models: LlamaModel.available(),
                                pane: initialPane.flatMap(Pane.init(rawValue:)) ?? .general,
                                onRecording: { [weak self] on in self?.onRecordingShortcut?(on) }) { [weak self] s, d in
            s.save()
            Self.saveDictionary(d)
            AppLog.write("設定画面で保存（辞書 \(d.words.count)語）")
            self?.onSave?()
            self?.window?.close()
        } onCancel: { [weak self] in
            self?.window?.close()
        }
        let w = window ?? NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 660),
                                   styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = "KallioVoice の設定"
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: view)
        if window == nil { w.center() }
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    /// 言葉（words）だけを書き換える。以前の形式の hints・replace は、そのまま残す。
    static func saveDictionary(_ d: PostProcessor.Dictionary) {
        var current = PostProcessor.loadDictionary()
        current.words = d.words
        PostProcessor.save(current)
    }
}

/// 設定画面の項目（左の一覧）。
private enum Pane: String, CaseIterable, Identifiable {
    case general, recognition, model, email, dictionary, advanced
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: "一般"
        case .recognition: "認識と仕上げ"
        case .model: "モデル"
        case .email: "メール返信"
        case .dictionary: "辞書"
        case .advanced: "高度な設定"
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .recognition: "waveform"
        case .model: "cpu"
        case .email: "envelope.fill"
        case .dictionary: "character.book.closed.fill"
        case .advanced: "wrench.and.screwdriver.fill"
        }
    }
    var color: Color {
        switch self {
        case .general: .gray
        case .recognition: .blue
        case .model: .purple
        case .email: .orange
        case .dictionary: .green
        case .advanced: .red
        }
    }
}

/// 色の付いた角の丸い四角に白いアイコン（左の一覧と見出しで使う）。
private struct PaneIcon: View {
    let pane: Pane
    var size: CGFloat = 28
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill(pane.color.gradient)
            .frame(width: size, height: size)
            .overlay(Image(systemName: pane.symbol).font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(.white))
    }
}

/// 見出しの下の、角の丸いまとまり（行のあいだに区切り線）。
private struct Card<Content: View>: View {
    let title: String?
    let footer: String?
    @ViewBuilder let content: Content
    init(_ title: String? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title { Text(title).font(.headline) }
            VStack(alignment: .leading, spacing: 0) {
                _VariadicView.Tree(DividedLayout()) { content }
            }
            .padding(.horizontal, 18)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.045)))
            if let footer { Text(footer).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

/// Card の中の行のあいだに区切り線を入れる。
private struct DividedLayout: _VariadicView_MultiViewRoot {
    func body(children: _VariadicView.Children) -> some View {
        let last = children.last?.id
        ForEach(children) { child in
            child.padding(.vertical, 12)
            if child.id != last { Divider() }
        }
    }
}

/// 行：左に名前（と説明）、右に操作。
private struct Row<Control: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder let control: Control
    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 12)
            control
        }
    }
}

private struct SettingsView: View {
    @State var settings: Settings
    @State private var words: [DictionaryEditor.Entry]
    let devices: [String]
    let models: [String]
    let onRecording: (Bool) -> Void
    let onSave: (Settings, PostProcessor.Dictionary) -> Void
    let onCancel: () -> Void

    @State private var pane: Pane = .general
    @State private var activeRecorder: String?
    @State private var confirmClear = false
    @State private var confirmReset = false
    @State private var clearedMessage: String?

    init(settings: Settings, dictionary: PostProcessor.Dictionary, devices: [String], models: [String], pane: Pane = .general,
         onRecording: @escaping (Bool) -> Void,
         onSave: @escaping (Settings, PostProcessor.Dictionary) -> Void, onCancel: @escaping () -> Void) {
        _settings = State(initialValue: settings)
        _words = State(initialValue: DictionaryEditor.entries(from: dictionary))
        _pane = State(initialValue: pane)
        self.devices = devices
        self.models = models
        self.onRecording = onRecording
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        HStack(spacing: 14) {
                            PaneIcon(pane: pane, size: 40)
                            Text(pane.title).font(.system(size: 26, weight: .bold))
                        }
                        .padding(.top, 8)
                        content
                    }
                    .padding(.horizontal, 32)
                    .padding(.vertical, 28)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
                HStack {
                    if sameShortcut {
                        Text("同じショートカットが2つあります").font(.caption).foregroundStyle(.red)
                    }
                    Spacer()
                    Button("キャンセル", action: onCancel).keyboardShortcut(.cancelAction)
                    Button("保存") { onSave(settings, dictionary) }.keyboardShortcut(.defaultAction).disabled(sameShortcut)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 820, minHeight: 600)
        .confirmationDialog("ログと録音を消しますか？", isPresented: $confirmClear) {
            Button("消す", role: .destructive) {
                let n = LogFiles.clear()
                AppLog.write("ログと録音を消した（\(n)ファイル）")
                clearedMessage = "\(n)個のファイルを消しました"
            }
        } message: {
            Text("app.log・debug.log・latency.jsonl・test.log と、デバッグモードで残した録音を消します。元には戻せません。")
        }
        .confirmationDialog("設定をデフォルトに戻しますか？", isPresented: $confirmReset) {
            Button("デフォルトに戻す", role: .destructive) { settings = Settings() }
        } message: {
            Text("ショートカット・マイク・モデル・名乗りと署名などを初めの値に戻します（辞書はそのまま）。「保存」を押すまでは反映しません。")
        }
    }

    // MARK: - 左の一覧

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Pane.allCases) { p in
                Button { pane = p } label: {
                    HStack(spacing: 12) {
                        PaneIcon(pane: p)
                        Text(p.title).font(.system(size: 15)).foregroundStyle(pane == p ? .white : .primary)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(pane == p ? Color.accentColor : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
            Button { confirmReset = true } label: {
                Label("デフォルトに戻す", systemImage: "arrow.counterclockwise").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
        }
        .padding(.horizontal, 12)
        .padding(.top, 44)
        .padding(.bottom, 14)
        .frame(width: 230)
        .background(Color.primary.opacity(0.06))
    }

    // MARK: - 右の中身

    @ViewBuilder private var content: some View {
        switch pane {
        case .general: general
        case .recognition: recognition
        case .model: model
        case .email: email
        case .dictionary: DictionaryEditor(entries: $words)
        case .advanced: advanced
        }
    }

    private var general: some View {
        VStack(alignment: .leading, spacing: 28) {
            Card("起動") {
                Row(title: "Mac にログインしたときに KallioVoice を自動で起動する") {
                    Toggle("", isOn: $settings.launchAtLogin).toggleStyle(.switch).labelsHidden()
                }
            }
            Card("ショートカット", footer: "欄をクリックしてキーを押すと変更できます。同じキーを続けて押すと連続押し（右⌘ ×2、右⌘ ×3 など）として記録します。右Command のような修飾キー1つだけ（押して離す）、Shift を押しながら右Command のような組み合わせ、Option＋Space のような組み合わせを使えます。Esc でやめます。録音中は Enter（または開始と同じショートカット）で確定、Esc でキャンセルします。メール返信は、返信するメールの文を選んでから押すと、その文に返信します（選ばなければ要点だけで作ります）。下書きが出たら、返信を書く欄をクリックして Enter で貼ります。チャットは用件だけで、呼びかけ・挨拶・結びは付けません。入力欄にカーソルが無くて貼れなかったときは、入力欄をクリックしてから「直前の入力を貼り直す」か、メニューバーの「最近の入力」で貼り直せます（履歴はアプリを終了すると消えます）。") {
                ShortcutRecorder(title: "音声入力の開始・停止", spec: required($settings.normalHotKey), activeRecorder: $activeRecorder, onRecording: onRecording)
                ShortcutRecorder(title: "メール返信（宛名・名乗り・署名つき）", spec: required($settings.emailHotKey), activeRecorder: $activeRecorder, onRecording: onRecording)
                ShortcutRecorder(title: "チャット（用件だけ）", spec: required($settings.chatHotKey), activeRecorder: $activeRecorder, onRecording: onRecording)
                ShortcutRecorder(title: "直前の入力を貼り直す", spec: $settings.pasteLastHotKey, clearable: true, activeRecorder: $activeRecorder, onRecording: onRecording)
            }
            Card("マイク") {
                Row(title: "使うマイク") {
                    Picker("", selection: $settings.inputDevice) {
                        Text("システムの既定").tag("")
                        ForEach(devices, id: \.self) { Text($0).tag($0) }
                        if !settings.inputDevice.isEmpty && !devices.contains(settings.inputDevice) {
                            Text("\(settings.inputDevice)（見つからない）").tag(settings.inputDevice)
                        }
                    }
                    .labelsHidden().fixedSize()
                }
            }
        }
    }

    private var recognition: some View {
        VStack(alignment: .leading, spacing: 28) {
            Card("仕上げ") {
                Row(title: "言い直しを清書する", detail: "「いや」「じゃなくて」などの言い直しを、決まりごとで直し、直せないときだけ端末内の LLM を使います。") {
                    Toggle("", isOn: $settings.refineCorrections).toggleStyle(.switch).labelsHidden()
                }
                Row(title: "画面の言葉に表記をそろえる", detail: "英字語や固有名詞など、読みが同じか近い語を、画面に出ている書き方に直します。") {
                    Toggle("", isOn: $settings.screenTerms).toggleStyle(.switch).labelsHidden()
                }
                Row(title: "画面の文字を OCR で補う", detail: "アクセシビリティで読めない文字（Office の本文など）を、画面収録の許可があれば読みます。") {
                    Toggle("", isOn: $settings.screenOCR).toggleStyle(.switch).labelsHidden()
                }
            }
        }
    }

    private var model: some View {
        VStack(alignment: .leading, spacing: 28) {
            Card("使うモデル", footer: "モデルのファイル（.gguf）を Models フォルダに置くと選べます。すべて端末内で動きます。.gguf は使うときに読み込み（約10秒。返信は話している間に進みます）、しばらく使わなければ外してメモリを返します（外している間の清書は Apple のモデルを使います）。返信は、画面から読んだメールを Apple のモデルだと差出人の立場で書いてしまうことがあるため、Gemma 4 をおすすめします。中国系のモデル（Qwen など）は使えない設定にしています。") {
                Row(title: "音声入力の清書") { modelPicker($settings.llmModel) }
                Row(title: "メール返信・チャット") { modelPicker($settings.replyModel) }
                Row(title: "使わなければ外すまでの時間") {
                    Picker("", selection: $settings.llmIdleUnloadMinutes) {
                        Text("5分").tag(5); Text("10分").tag(10); Text("30分").tag(30); Text("外さない").tag(0)
                    }
                    .labelsHidden().fixedSize()
                }
                Row(title: "Models フォルダ") {
                    Button("開く") {
                        try? FileManager.default.createDirectory(at: LlamaModel.directory, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(LlamaModel.directory)
                    }
                }
            }
        }
    }

    private var email: some View {
        VStack(alignment: .leading, spacing: 28) {
            Card("名乗りと署名", footer: "名乗りは、返信文の冒頭の挨拶（お世話になっております。）の直後に入ります。署名は、返信文の最後にそのまま付けます（LLM には書かせません）。チャットには付けません。空にすると入れません。") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("名乗り")
                    editor($settings.emailIntro, height: 54, placeholder: "例：株式会社〇〇の山田です。")
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("署名")
                    editor($settings.emailSignature, height: 120,
                           placeholder: "例：\n――――――――――\n山田 太郎\n株式会社〇〇 営業部\nyamada@example.com\n03-0000-0000")
                }
            }
        }
    }

    private func editor(_ text: Binding<String>, height: CGFloat, placeholder: String) -> some View {
        TextEditor(text: text)
            .font(.body)
            .scrollContentBackground(.hidden)
            .padding(6)
            .frame(height: height)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(alignment: .topLeading) { Placeholder(show: text.wrappedValue.isEmpty, text: placeholder).padding(6) }
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
    }

    private var advanced: some View {
        VStack(alignment: .leading, spacing: 28) {
            Card("デバッグ", footer: "デバッグモードがオンのあいだ、音声入力の音声（recordings フォルダ）と、認識した文・整えた文・LLM の答え（debug.log）を、この Mac の中だけに残します。不具合を調べるためのもので、外には送りません。") {
                Row(title: "デバッグモード（音声と詳細なログを残す）") {
                    Toggle("", isOn: $settings.debugMode).toggleStyle(.switch).labelsHidden()
                }
                Row(title: "ログと録音", detail: clearedMessage ?? "app.log・debug.log・latency.jsonl・test.log と録音を消します（テスト用の正解付きの録音は残します）。") {
                    HStack {
                        Button("フォルダを開く") { NSWorkspace.shared.open(Settings.directory) }
                        Button("消す…", role: .destructive) { confirmClear = true }
                    }
                }
            }
        }
    }

    /// モデルの選択肢（Apple と Models フォルダの .gguf）。
    private func modelPicker(_ selection: Binding<String>) -> some View {
        Picker("", selection: selection) {
            Text("Apple（端末内の Foundation Models）").tag("")
            ForEach(models, id: \.self) { m in
                if LlamaModel.isExcluded(m) { Text("\(m)（使わない設定のモデル）").tag(m).disabled(true) }
                else { Text(m).tag(m) }
            }
            if !selection.wrappedValue.isEmpty && !models.contains(selection.wrappedValue) {
                Text("\(selection.wrappedValue)（見つからない）").tag(selection.wrappedValue)
            }
        }
        .labelsHidden().fixedSize()
    }

    private var sameShortcut: Bool {
        let keys = ([settings.normalHotKey, settings.emailHotKey, settings.chatHotKey] + [settings.pasteLastHotKey].compactMap { $0 })
            .map(\.normalizedIdentity)
        return Set(keys).count < keys.count
    }

    private var dictionary: PostProcessor.Dictionary { DictionaryEditor.dictionary(from: words) }

    /// 必ずあるショートカットを、ShortcutRecorder（nil で「なし」）に渡す形にする。
    private func required(_ b: Binding<HotKeySpec>) -> Binding<HotKeySpec?> {
        Binding(get: { b.wrappedValue }, set: { if let v = $0 { b.wrappedValue = v } })
    }
}

/// 設定画面の辞書：よみがな → 言葉の一覧（よみがな順）と、検索・追加・削除。
private struct DictionaryEditor: View {
    struct Entry: Identifiable { let id = UUID(); var reading: String; var word: String }

    @Binding var entries: [Entry]
    /// よみがな・言葉のどちらかに含まれる語だけを出す。
    @State private var query = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            HStack(spacing: 12) {
                searchField
                Text(query.isEmpty ? "\(entries.count)語" : "\(shown.count) / \(entries.count)語")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                Button {
                    // 追加した行が見えるよう、検索を外して先頭に入れる（並べ替えは保存して開き直したとき）。
                    query = ""
                    entries.insert(Entry(reading: "", word: ""), at: 0)
                } label: { Label("語を追加", systemImage: "plus") }
            }
            Card("よみがな → 言葉（よみがな順）", footer: "よみがなで聞き取れた語を、言葉に置き換えます。読みが少し崩れていても、近ければ直します。音声入力のあとに手で直した語も、登録するとここに入ります。") {
                if shown.isEmpty {
                    Text(entries.isEmpty ? "まだ語がありません" : "「\(query)」を含む語はありません").foregroundStyle(.secondary)
                }
                ForEach(shown) { e in
                    HStack {
                        TextField("よみがな", text: binding(e.id).reading, prompt: Text("さーびすなう")).textFieldStyle(.roundedBorder)
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        TextField("言葉", text: binding(e.id).word, prompt: Text("ServiceNow")).textFieldStyle(.roundedBorder)
                        Button { entries.removeAll { $0.id == e.id } } label: { Image(systemName: "trash").foregroundStyle(.red) }
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("検索", text: $query, prompt: Text("よみがな・言葉で検索")).textFieldStyle(.plain)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
    }

    /// 検索に合う語。よみがなはひらがな・カタカナを区別せず、言葉は大文字・小文字を区別しない。
    /// 入れたばかりの空の行は、検索中でも出す。
    private var shown: [Entry] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return entries }
        let kana = Kana.hiragana(q)
        return entries.filter { e in
            (e.reading.isEmpty && e.word.isEmpty)
                || Kana.hiragana(e.reading).localizedCaseInsensitiveContains(kana)
                || e.word.localizedCaseInsensitiveContains(q)
        }
    }

    /// 行を id で引く（検索で絞った一覧から、元の entries を書き換えるため）。
    private func binding(_ id: UUID) -> Binding<Entry> {
        Binding(get: { entries.first { $0.id == id } ?? Entry(reading: "", word: "") },
                set: { v in if let i = entries.firstIndex(where: { $0.id == id }) { entries[i] = v } })
    }

    /// dictionary.json の語 → 一覧の行（よみがな順）。
    static func entries(from d: PostProcessor.Dictionary) -> [Entry] {
        sortedByReading(d.words).map { Entry(reading: $0.reading, word: $0.word) }
    }

    /// 一覧の行 → 保存する語（よみがなはひらがなに、空の行と重複は除き、よみがな順）。
    static func dictionary(from entries: [Entry]) -> PostProcessor.Dictionary {
        var d = PostProcessor.Dictionary()
        var seen = Set<PostProcessor.Dictionary.Word>()
        for e in entries {
            let reading = Kana.hiragana(e.reading.trimmingCharacters(in: .whitespaces))
            let word = e.word.trimmingCharacters(in: .whitespaces)
            let w = PostProcessor.Dictionary.Word(reading: reading, word: word)
            if !reading.isEmpty && !word.isEmpty && seen.insert(w).inserted { d.words.append(w) }
        }
        d.words = sortedByReading(d.words)
        return d
    }

    /// よみがなの昇順（同じよみがなは言葉の順）。
    static func sortedByReading(_ list: [PostProcessor.Dictionary.Word]) -> [PostProcessor.Dictionary.Word] {
        let ja = Locale(identifier: "ja_JP")
        return list.sorted {
            let r = $0.reading.compare($1.reading, options: [.caseInsensitive, .widthInsensitive], locale: ja)
            if r != .orderedSame { return r == .orderedAscending }
            return $0.word.compare($1.word, options: .caseInsensitive, locale: ja) == .orderedAscending
        }
    }
}

/// ショートカットを記録する欄。押されたキーを HotKeySpec にする（修飾キー単体、または修飾キー＋キー。続けて押すと連続押し）。
private struct ShortcutRecorder: View {
    let title: String
    @Binding var spec: HotKeySpec?
    /// 「なし」にできる（× で外す）。
    var clearable = false
    @Binding var activeRecorder: String?
    let onRecording: (Bool) -> Void
    @State private var recording = false
    @State private var monitor: Any?
    @State private var originalSpec: HotKeySpec?
    /// 記録中に押されたキーと連続回数（同じキーを続けて押すたびに増え、しばらく押さなければ確定して閉じる）。
    @State private var stagedKey: String?
    @State private var stagedModifiers: [String] = []
    @State private var stagedCount = 0
    @State private var finalizeTimer: Timer?
    /// 修飾キーだけの候補（押してから、他のキーを挟まずに離したら1回と数える）。最後に押した修飾キーがキー、先に押していたものが修飾キー
    /// （Shift を押したまま右Command → 「Shift＋右Command」）。
    @State private var pendingModifier: String?
    @State private var pendingOthers: [String] = []

    private static let consecutiveWindow: TimeInterval = 0.45

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Button { recording ? stop() : start() } label: {
                Text(labelText)
                    .font(.system(size: (recording && stagedCount == 0) || (!recording && spec == nil) ? 13 : 17, weight: .medium))
                    .foregroundStyle(recording ? Color.accentColor : spec == nil ? .secondary : .primary)
                    .frame(width: 260, height: 34)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(recording ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: recording ? 2 : 1))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .overlay(alignment: .trailing) {
                if clearable, spec != nil, !recording {
                    Button { spec = nil } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("ショートカットを外す")
                    .padding(.trailing, 10)
                }
            }
        }
        .onChange(of: activeRecorder) { _, current in
            if recording, current != title { stop(notify: false) }
        }
        .onDisappear { stop() }
    }

    private var labelText: String {
        if recording {
            return stagedCount > 0 ? (spec.map(Self.symbols) ?? "キーを押してください…") : "キーを押してください…"
        }
        return spec.map(Self.symbols) ?? "なし（クリックして設定）"
    }

    /// 欄に出す記号（「右⌘」「右⌘ ×2」「⇧ 右⌘」「⌥ Space」）。
    static func symbols(_ spec: HotKeySpec) -> String { spec.symbols() }

    private func start() {
        originalSpec = spec
        stagedKey = nil
        stagedModifiers = []
        stagedCount = 0
        pendingModifier = nil
        pendingOthers = []
        recording = true
        activeRecorder = title
        onRecording(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { e in
            onMain { handle(e) }
            return nil  // 記録中のキーは画面のほかの部分に渡さない
        }
    }

    private func stop(notify: Bool = true) {
        guard recording else { return }
        finalizeTimer?.invalidate()
        finalizeTimer = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
        pendingModifier = nil
        pendingOthers = []
        stagedKey = nil
        stagedModifiers = []
        stagedCount = 0
        if activeRecorder == title { activeRecorder = nil }
        if notify { onRecording(false) }
    }

    private func recordPress(key: String, modifiers: [String]) {
        if stagedKey == key, stagedModifiers == modifiers {
            stagedCount += 1
        } else {
            stagedKey = key
            stagedModifiers = modifiers
            stagedCount = 1
        }
        spec = HotKeySpec(key: key, modifiers: modifiers, count: stagedCount)
        scheduleFinalize()
    }

    private func scheduleFinalize() {
        finalizeTimer?.invalidate()
        finalizeTimer = Timer.scheduledTimer(withTimeInterval: Self.consecutiveWindow, repeats: false) { _ in
            onMain { stop() }
        }
    }

    private func handle(_ e: NSEvent) {
        if e.type == .keyDown {
            if e.isARepeat { return }
            pendingModifier = nil
            pendingOthers = []
            if Int(e.keyCode) == kVK_Escape {
                spec = originalSpec
                stop()
                return
            }
            guard let key = HotKeyManager.keyCodes.first(where: { $0.value == UInt32(e.keyCode) && $0.key != "esc" })?.key
            else { NSSound.beep(); return }
            let mods = Self.modifierNames(e.modifierFlags)
            // 修飾キーなしで使えるのはファンクションキーだけ（普通の文字キーを奪わないため）。
            guard !mods.isEmpty || (key.hasPrefix("f") && key.count > 1) else { NSSound.beep(); return }
            recordPress(key: key, modifiers: mods)
            return
        }
        // flagsChanged：修飾キーを押して、他のキーを挟まずに離したら1回と数える。続けて押すと連続押しになる。
        let name = HotKeyManager.modifierKeyTable.first(where: { $0.value.0 == e.keyCode && !$0.key.hasSuffix("cmd") })?.key
        let flags = e.modifierFlags.intersection([.command, .option, .control, .shift])
        if let name, let (_, mask) = HotKeyManager.modifierKeyTable[name] {
            let isDown = e.modifierFlags.rawValue & mask != 0
            if isDown {
                let own = name.contains("command") ? "command" : name.contains("option") ? "option" : name.contains("shift") ? "shift" : "control"
                let others = Self.modifierNames(flags).filter { $0 != own }
                if others.count <= 2 {
                    pendingModifier = name
                    pendingOthers = others
                    // 次のタップを押している途中で確定タイマーが切れないよう、離すまで止めておく。
                    finalizeTimer?.invalidate()
                } else {
                    pendingModifier = nil
                    pendingOthers = []
                    if stagedCount > 0 { scheduleFinalize() }
                }
            } else if pendingModifier == name {
                let others = pendingOthers
                pendingModifier = nil
                pendingOthers = []
                recordPress(key: name, modifiers: others)
            } else if flags.isEmpty, stagedCount > 0 {
                scheduleFinalize()
            }
        }
    }

    static func modifierNames(_ f: NSEvent.ModifierFlags) -> [String] {
        var m: [String] = []
        if f.contains(.control) { m.append("control") }
        if f.contains(.option) { m.append("option") }
        if f.contains(.shift) { m.append("shift") }
        if f.contains(.command) { m.append("command") }
        return m
    }

    /// 表示用の名前（「右Command」「右Command ×2」「Option＋Space」）。
    static func name(_ spec: HotKeySpec) -> String { spec.displayName() }
}

/// TextEditor が空のときに出す薄い字の例（TextEditor には placeholder が無いため）。クリックは下の欄に通す。
private struct Placeholder: View {
    let show: Bool
    let text: String
    var body: some View {
        if show {
            Text(text)
                .font(.body)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .allowsHitTesting(false)
        }
    }
}
