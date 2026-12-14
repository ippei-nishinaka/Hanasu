import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    /// 通常（音声入力）、メール返信（選んだメールに宛名・名乗り・署名つきで返す）、チャット（話した用件だけ。
    /// 呼びかけ・挨拶・結びを外す）。ショートカットで決める。
    enum Mode: String {
        case normal, email, chat
        /// 録音中に言い直しの清書を先回りしてよいモード（チャットは通常と同じく整える）。
        var refines: Bool { self != .email }
        /// HUD に出す名前。
        var label: String {
            switch self { case .normal: ""; case .email: "メール返信"; case .chat: "チャット" }
        }
    }

    enum State: Equatable { case idle, recording(Mode), finishing }

    let permissions = PermissionManager()
    let hotkeys = HotKeyManager()
    let audio = AudioCapture()
    /// 開発用：ここに録音を音声ファイルとして残す（kalliovoice://recordtests?on=1）。
    var recordDir: URL?
    let settingsWindow = SettingsWindow()
    /// 今の録音の音声の入口（録音中にマイクを切り替えるとき、同じ入口につなぎ直す）。
    var currentSink: AudioSink?
    let engine: TranscriptionEngine = SpeechAnalyzerEngine()
    let hud = OverlayHUD()
    let latency = LatencyLogger()
    var settings = Settings.load()
    var processor = PostProcessor.load()
    let paster = PasteHelper()
    /// 貼った文の履歴（メモリの中だけ。ファイルにもログにも書かない。Issue #3）。
    var history = InputHistory()
    let learner = CorrectionLearner()
    let candidates = CandidateStore()
    let prompt = CorrectionPrompt()
    var detector = CorrectionDetector()
    var refiner: LLMRefiner?
    /// 設定を読み直すたびに増やす（読み込み中の古い .gguf を使わないため）。
    var llmGeneration = 0
    var ggufState: GgufState = .none
    /// 読み込んでいる（読み込み中の）.gguf のファイル名。
    var ggufFile: String?
    var lastLLMUse = ContinuousClock.now
    var ggufIdleTimer: Timer?
    var ggufWarming = false
    /// メール返信：返信元（選んでいた文）を読むタスクと、返信文を作るタスク。
    var emailSourceTask: Task<SelectionReader.Result?, Never>?
    var composeTask: Task<(String?, LLMRefiner.Outcome), Never>?
    var composeCancelled = false
    /// 返信文を作っている（または、そのためにモデルの読み込みを待っている）間 true。Esc でやめられる。
    var composing = false
    /// メール返信の下書きを HUD で見せて、Enter（貼る）か Esc（やめる）を待っている間の続き。
    var reviewContinuation: CheckedContinuation<Bool, Never>?
    /// 開発用：テスト音声でも下書きを見せて待つ（kalliovoice://testfile?…&review=1、答えは kalliovoice://review?ok=1|0）。
    var testReview = false
    /// デバッグモードで残した直前の録音のファイル名（debug.log 用）。
    var lastRecordingName: String?

    /// デバッグモードなら、音声入力の音声を recordings/ に残す。
    func applyDebugMode() {
        if settings.debugMode {
            try? FileManager.default.createDirectory(at: LogFiles.recordingsDirectory, withIntermediateDirectories: true)
            recordDir = LogFiles.recordingsDirectory
        } else {
            recordDir = nil
        }
    }
    /// 録音中に確定した区間を、整形済みで順に貯める。
    var processed: [String] = []
    var processedText: String { processed.joined() }
    /// 録音中に Delete で消した文字（認識の文が書き換わっても同じところを消したままにする）。
    var deletes = DeleteTracker()
    /// HUD に出している文のうち、確定した部分の文字数（その後ろが途中経過）。
    var previewSplit = 0
    /// Delete を押し続けたときの繰り返し。
    var deleteRepeat: Timer?
    typealias RefineTask = Task<(String?, LLMRefiner.Outcome), Never>
    /// 言い直しを含む文の清書。録音中から始めておき、停止時に同じ文があれば結果を使う。
    var refining: [String: RefineTask] = [:]
    typealias ScreenTask = Task<(ScreenTerms.Result, PhoneticMatcher), Never>
    /// 録音開始時に拾った画面の語と、それで作った照合器（録音1回分だけ使う）。
    var screenTask: ScreenTask?
    var matcher: PhoneticMatcher?
    var screenResult: ScreenTerms.Result?
    typealias OCRTask = Task<(ScreenOCR.Result, PhoneticMatcher), Never>
    /// 画面の OCR（アクセシビリティで取れない文字を補う）。終わったら照合器を、両方の語で作り直す。
    var ocrTask: OCRTask?
    var ocrResult: ScreenOCR.Result?
    var phoneticReplaced = 0
    /// 画面の日本語の言葉（漢字・カタカナの固有名詞など）に表記をそろえる照合器。英字語とは別に、できしだい使う。
    var readingMatcher: ReadingMatcher?
    var readingTask: Task<Void, Never>?
    var readingReplaced = 0
    var readingTerms = 0

    var state: State = .idle
    var startTask: Task<Bool, Never>?
    var updatesWhileRecording = 0
    /// 録音中に、改行を入れて表示した回数（調べ用）。
    var previewNewlineUpdates = 0
    /// 録音中の表示で、途中経過が確定済みの文と重なった回数（調べ用）。
    var previewOverlaps = 0
    var testFile: URL?
    var statusItem: NSStatusItem!
    let menu = NSMenu()
    /// 録音中に開いている HUD のメニューと、その間 Esc を見張るタイマー（AppDelegate+Menu）。
    var menuEscTimer: Timer?
    weak var trackingMenu: NSMenu?
    /// 開始・終了の音（macOS の音声入力と同じ音）。
    static let soundDir = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/"
    lazy var startSound = NSSound(contentsOfFile: Self.soundDir + "begin_record.caf", byReference: true) ?? NSSound(named: "Tink")
    lazy var stopSound = NSSound(contentsOfFile: Self.soundDir + "end_record.caf", byReference: true) ?? NSSound(named: "Pop")

    // MARK: - 起動

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.menu = menu
        menu.delegate = self  // 開くたびに作り直し、つないだばかりのマイクも出す
        updateIcon()
        rebuildMenu()

        hotkeys.onEvent = { [weak self] action, phase in self?.handleHotKey(action, phase) }
        learner.onCorrections = { [weak self] found in self?.collect(found) }
        prompt.onAnswer = { [weak self] c, answer in self?.answer(c, answer) }
        registerMainHotKeys()
        hud.model.onSelectMic = { [weak self] name in self?.switchMic(to: name) }
        hud.model.onOpenSettings = { [weak self] in self?.openSettingsWindow() }
        watchEscapeInMenus()
        configureLLM()
        applyLaunchAtLogin()
        applyDebugMode()
        AppLog.write("起動 activation=\(settings.activation.rawValue) normal=\(settings.normalHotKey) email=\(settings.emailHotKey) chat=\(settings.chatHotKey) pasteLast=\(settings.pasteLastHotKey.map(\.description) ?? "なし")")

        Task {
            if permissions.microphone == .notDetermined { _ = await permissions.requestMicrophone() }
            if permissions.accessibility != .granted { permissions.promptAccessibility() }
            rebuildMenu()
            // コールドスタートをなくすため、認識エンジンを先に準備しておく。
            let t0 = ContinuousClock.now
            engine.setHints(processor.hints)
            engine.setRecognizer(settings.recognizer)
            // 辞書（Dictionary Services）の初回の問い合わせは遅い（約130ms）ので、先に済ませておく。
            Task.detached { _ = PhoneticMatcher.systemDictionaryContains("サーバー") }
            do {
                try await engine.prepare()
                AppLog.write("認識エンジン準備完了 \(ContinuousClock.now - t0)")
            } catch {
                AppLog.write("認識エンジンの準備に失敗: \(error)")
            }
        }
    }

    /// .gguf のモデルを読み込んだまま終わると、llama.cpp（Metal）の後始末の確認で abort して落ちる
    /// （2026-12-05、終了時の静的デストラクタ ggml_metal_rsets_free）。その場合は後始末を飛ばして終える。
    func applicationWillTerminate(_ notification: Notification) {
        if ggufState != .none || !settings.llmModel.isEmpty || !settings.replyModel.isEmpty {
            AppLog.write("終了（gguf を読み込んでいるため後始末を省く）")
            _exit(0)
        }
    }

    // MARK: - ホットキー

    func handleHotKey(_ action: HotKeyManager.Action, _ phase: HotKeyManager.Phase) {
        // テスト音声を流している間は、ホットキーで止めたり始めたりしない。
        if testFile != nil { return }
        switch action {
        case .escape:
            if phase == .down {
                // 下書きを見せている間の Esc は貼らずに閉じる。返信文を作っている間の Esc は、作るのをやめる（何も貼らない）。
                if reviewContinuation != nil { finishReview(false) }
                else if composing { composeCancelled = true; composeTask?.cancel() } else { cancel() }
            }
        case .enter, .keypadEnter:
            guard phase == .down else { break }
            if reviewContinuation != nil { finishReview(true) } else { stop() }
        case .delete:
            handleDeleteKey(phase)
        case .pasteLast:
            // 直前の入力を貼り直す（トグル・ホールドどちらでも、押したら1回）。
            if phase == .tap { pasteFromHistory(0, paste: true) }
        case .normal, .email, .chat:
            let mode: Mode = action == .email ? .email : action == .chat ? .chat : .normal
            switch (settings.activation, phase) {
            case (.toggle, .tap):
                if state == .idle { start(mode) } else { stop() }
            case (.hold, .down): start(mode)
            case (.hold, .up): stop()
            case (.hold, .interrupted): cancel()  // 右Command+C などのショートカットだった
            default: break
            }
        }
    }

    // MARK: - 録音

    func start(_ mode: Mode, testFile: URL? = nil, testScreen: URL? = nil, testReply: String? = nil) {
        guard state == .idle else { return }
        guard testFile != nil || permissions.microphone == .granted else {
            AppLog.write("マイクが未許可のため開始しない")
            permissions.openMicrophoneSettings()
            return
        }
        learner.finish()  // 前回の貼り付けの見張りは、ここまでの直しで締める
        AppLog.write("録音開始 mode=\(mode.rawValue)\(testFile != nil ? " test" : "")")
        // メール返信：選んでいる文（返信元のメール）を読み、返信文を作るモデル（.gguf）を読み込み始める。
        // 返信元は使う人が選んだ文だけ（画面全体を読んで推し量らない）。読めたかどうかは録音中の HUD に出す。
        // チャットは返信元を読まず、通常と同じく整えてから呼びかけ・挨拶・結びを外す。
        emailSourceTask = nil
        if mode == .email {
            requestGguf(settings.replyModel)
            if let testReply {
                emailSourceTask = Task { SelectionReader.Result(text: testReply, method: "テスト") }
            } else if testFile == nil {
                emailSourceTask = Task { await SelectionReader.selectedText() }
            }
        }
        state = .recording(mode)
        self.testFile = testFile
        updatesWhileRecording = 0
        previewNewlineUpdates = 0
        previewOverlaps = 0
        processed = []
        deletes.reset()
        previewSplit = 0
        cancelRefining()
        latency.begin()
        startScreenTerms(testScreen: testScreen)
        hud.show(label: mode.label,
                 mic: testFile != nil ? "" : (AudioDevices.resolve(settings.inputDevice)?.name ?? "なし"),
                 devices: AudioDevices.inputDevices().map(\.name))
        if mode == .email { showEmailSource() }
        if testFile == nil { playSound(start: true) }
        // テスト音声のときは Enter・Esc を奪わない（ほかのアプリで押した Enter でテストが止まっていた）。
        if testFile == nil { hotkeys.setRecordingKeys(true, delete: true) }
        updateIcon()

        startTask = Task {
            do {
                let sink = try await engine.start { [self] update in
                    if !update.finalized.isEmpty || !update.volatile.isEmpty { latency.mark(.firstResult) }
                    if case .recording = state { updatesWhileRecording += 1 }
                    // 確定した区間は、その場で辞書置換とフィラー削除をする。
                    if let seg = update.newSegment { processed.append(fixReadings(processor.process(seg))) }
                    if mode.refines, case .recording = state {
                        prefetchRefine(processedText + processor.process(update.volatile))
                    }
                    let volatile = PostProcessor.normalizeSpaces(update.volatile)
                    // 「改行」と話した位置は、録音中の表示でも改行して見せる（貼るときの改行は停止時に決め直す）。
                    var shown = engine.previewNewlines([processedText, volatile]).map { $0.map(PostProcessor.normalizeSpaces) }
                    if let s = shown, s[0].hasSuffix("\n") { shown?[1] = String(s[1].drop { $0 == " " || $0 == "　" || $0 == "\u{00A0}" }) }
                    if shown != nil { previewNewlineUpdates += 1 }
                    // 調べ用：途中経過の頭（句読点・空白・改行を除いた6文字）が、確定済みの文の中にあれば「重なり」と数える。
                    let head = String(volatile.filter { !"、。！？ 　\n".contains($0) }.prefix(6))
                    if head.count >= 6, processedText.filter({ !"、。！？ 　\n".contains($0) }).contains(head) { previewOverlaps += 1 }
                    // Delete で消した文字を除いて出す。
                    showPreview(finalized: Array(shown?[0] ?? processedText), volatile: Array(shown?[1] ?? volatile))
                }
                latency.mark(.audioStarted)
                if let testFile {
                    Task {
                        do { try await AudioFileFeeder.feed(url: testFile, into: sink) }
                        catch { AppLog.write("テストファイルの読み込みに失敗: \(error)") }
                        stop()
                    }
                } else {
                    var recordTo: URL?
                    if let dir = recordDir {
                        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
                        recordTo = dir.appendingPathComponent("rec-\(f.string(from: Date())).caf")
                    }
                    lastRecordingName = recordTo?.lastPathComponent
                    try audio.start(into: sink, device: settings.inputDevice, recordTo: recordTo)
                    currentSink = sink
                }
                return true
            } catch {
                AppLog.write("録音開始に失敗: \(error)")
                return false
            }
        }
    }

    func cancel() {
        guard case .recording = state else { return }
        state = .finishing
        hotkeys.setRecordingKeys(false)
        stopDeleteRepeat()
        Task {
            _ = await startTask?.value
            audio.stop()
            currentSink = nil
            testFile = nil
            cancelRefining()
            clearScreenTerms()
            await engine.cancel()
            hud.hide()
            AppLog.write("キャンセル")
            state = .idle
            updateIcon()
        }
    }

    // MARK: - LLM

    /// 録音中のテキストから、もう書き換わりにくい文（後ろに続きがある文）を選び、言い直しを含むなら清書を始めておく。
    func prefetchRefine(_ text: String) {
        guard refiner != nil else { return }
        // 言い直しの語が聞こえたら .gguf を読み込み始める（停止までに間に合えば使う）。
        if !settings.llmModel.isEmpty, detector.needsRefine(text) { requestGguf(settings.llmModel) }
        guard settings.refinePrefetch else { return }
        // 決まりごとで直せる言い直しは LLM に回さない。
        let fixed = RuleCorrector.correct(text)?.0 ?? text
        for unit in detector.units(fixed).dropLast() where unit.needsRefine || settings.refineAlways {
            _ = refineTask(unit.text, natural: !unit.needsRefine)
        }
    }

    /// 同じ文の清書がすでにあればそれを、無ければ新しく始めて返す。
    func refineTask(_ text: String, natural: Bool = false) -> RefineTask? {
        if let t = refining[text] { return t }
        guard let refiner else { return nil }
        let timeout = Duration.milliseconds(settings.llmTimeoutMs)
        let system = natural ? LLMRefiner.naturalPrompt : LLMRefiner.normalPrompt
        let t = RefineTask { await refiner.refine(text, system: system, timeout: timeout) }
        refining[text] = t
        return t
    }

    func cancelRefining() {
        refining.values.forEach { $0.cancel() }
        refining = [:]
    }

    /// 設定から作り直す。Apple のモデルは起動時に温めておき、.gguf は言い直しの語が聞こえたときに読み込む
    /// （使わない時は外してメモリを返す。llmIdleUnloadMinutes が 0 なら起動時に読み込んで外さない）。
    func configureLLM() {
        detector = CorrectionDetector(words: settings.correctionWords)
        refiner = nil
        llmGeneration += 1
        ggufState = .none
        ggufFile = nil
        guard settings.refineCorrections else {
            AppLog.write("言い直しの清書はオフ")
            return
        }
        let reason = LLMRefiner.unavailableReason()
        if let reason { AppLog.write("Apple のモデルが使えない: \(reason)") }
        let protected = processor.dictionary.words.map(\.word) + Array(processor.dictionary.replace.values)
        let r = LLMRefiner(correctionWords: settings.correctionWords, protectedWords: protected, appleAvailable: reason == nil)
        let refineModel = settings.llmModel, replyModel = settings.replyModel
        Task { await r.setModels(refine: refineModel, reply: replyModel) }
        refiner = r
        if reason == nil { Task.detached { await r.warmUp() } }
        // 外さない設定なら、起動時に読み込んでおく（清書の .gguf を優先。無ければ返信の .gguf）。
        if settings.llmIdleUnloadMinutes == 0 { requestGguf(refineModel.isEmpty ? replyModel : refineModel) }
        startGgufIdleTimer()
    }

    enum GgufState { case none, loading, loaded }

    /// .gguf を読み込む（読み込み中・読み込み済みなら、使った時刻だけ更新する）。読み込みは数秒かかるので、メインスレッドの外で。
    /// 清書と返信で別の .gguf を選んでいれば、読み込んでいるものと違うときに入れ替える（同時には1つだけ）。空なら何もしない（Apple）。
    func requestGguf(_ file: String) {
        guard !file.isEmpty else { return }
        if ggufState == .loaded, ggufFile != file, let r = refiner {
            ggufState = .none
            Task { await r.setLlama(nil) }
            AppLog.write("gguf を入れ替える \(ggufFile ?? "") → \(file)")
        }
        let idle = ContinuousClock.now - lastLLMUse
        lastLLMUse = ContinuousClock.now
        // 読み込み済みでも、しばらく（1分以上）使っていなければ、裏で温め直す（停止までに間に合わせる）。
        if ggufState == .loaded, idle > .seconds(60), !ggufWarming, let r = refiner {
            ggufWarming = true
            Task.detached { [weak self] in
                await r.rewarm()
                await MainActor.run { self?.ggufWarming = false }
            }
            return
        }
        guard let r = refiner, ggufState == .none else { return }
        ggufState = .loading
        ggufFile = file
        let generation = llmGeneration
        Task.detached { [weak self] in
            let t0 = ContinuousClock.now
            do {
                let m = try LlamaModel(file: file)
                await r.setLlama(m)
                AppLog.write("gguf を読み込んだ \(file) \(ContinuousClock.now - t0)")
                await r.warmLlama()
                await MainActor.run { [weak self] in
                    guard let self, self.llmGeneration == generation else { return }
                    self.ggufState = .loaded
                    self.lastLLMUse = ContinuousClock.now
                }
            } catch {
                AppLog.write("gguf を使えないため Apple のモデルを使う: \(error)")
                await MainActor.run { [weak self] in
                    guard let self, self.llmGeneration == generation else { return }
                    self.ggufState = .none
                }
            }
        }
    }

    /// 1分ごとに見て、llmIdleUnloadMinutes 分使わなければ .gguf を外す（録音中・清書中は外さない）。
    func startGgufIdleTimer() {
        ggufIdleTimer?.invalidate()
        ggufIdleTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            onMain {
                guard let self, self.ggufState == .loaded, self.state == .idle, self.settings.llmIdleUnloadMinutes > 0,
                      let r = self.refiner else { return }
                let idle = ContinuousClock.now - self.lastLLMUse
                guard idle > .seconds(self.settings.llmIdleUnloadMinutes * 60) else { return }
                self.ggufState = .none
                self.ggufFile = nil
                Task { await r.setLlama(nil) }
                AppLog.write("gguf を外した（\(self.settings.llmIdleUnloadMinutes)分使わなかった）")
            }
        }
    }
}

/// 最初の途中経過が届いた時刻（メール返信モードの「最初の文字まで」の計測用）。
@MainActor final class FirstTime {
    private(set) var value: Duration?
    func mark(_ d: Duration) { if value == nil { value = d } }
}
