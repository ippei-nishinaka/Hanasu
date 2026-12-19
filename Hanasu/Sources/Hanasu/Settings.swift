import Foundation

/// ~/Library/Application Support/Hanasu/settings.json の中身。
/// 項目が欠けていても既定値で補う。
struct Settings: Codable, Sendable {
    enum Activation: String, Codable, Sendable {
        case toggle  // 押すたびに開始・停止
        case hold    // 押している間だけ録音
    }

    var activation: Activation = .toggle
    /// key には通常のキー（"space" など）か、修飾キー単体（"rightcommand" など）を書ける。既定は誤起動を防ぐため右Command の2回連続（Issue #5）。
    var normalHotKey = HotKeySpec(key: "rightcommand", modifiers: [], count: 2)
    var emailHotKey = HotKeySpec(key: "rightcommand", modifiers: ["shift"])
    /// チャット（Teams・Slack など。話した用件だけを貼る。呼びかけ・挨拶・結びは外す）。
    var chatHotKey = HotKeySpec(key: "rightcommand", modifiers: ["option"])
    /// 直前の入力（履歴の先頭）をカーソルの位置に貼り直す。nil なら無し（既定）。Issue #3。
    var pasteLastHotKey: HotKeySpec?
    /// 入力デバイス名の一部（例: "MacBook Air"）。空ならシステムの既定。
    var inputDevice = ""
    /// 貼り付け後にクリップボードを元に戻す。
    var restoreClipboard = true
    /// 言い直し（「いや」「じゃなくて」など）を、端末内の LLM で清書する。
    var refineCorrections = true
    /// 通常モードで LLM を待つ上限（超えたら整形前のテキストを貼る）。
    var llmTimeoutMs = 800
    /// この語が含まれるときだけ LLM を通す。
    var correctionWords = CorrectionDetector.defaultWords
    /// 録音開始時に画面の英字語を拾い、読みの近いカタカナを置き換える（ScreenTerms + PhoneticMatcher）。
    var screenTerms = true
    /// 語を拾う範囲。all：すべてのディスプレイの見えている窓、front：前面アプリのフォーカス中の窓だけ。
    var screenTermsScope = ScreenTerms.Scope.all
    /// アクセシビリティで取れない文字を、画面の OCR（Vision、端末内）で補う。画面収録の許可が無ければ使わない。
    var screenOCR = true
    /// 認識の方式（hybrid〔既定〕/ speech / speechFast / dictation）。設定画面には出さない（開発用）。
    var recognizer = Recognizer.hybrid
    /// Mac にログインしたときに自動で起動する（SMAppService でログイン項目に登録する）。
    var launchAtLogin = true
    /// 清書に使うモデル。空なら Apple のモデル（Foundation Models）、ファイル名なら Models フォルダの .gguf（llama.cpp）。
    var llmModel = ""
    /// メール返信・チャットの返信文を作るモデル（空なら Apple）。既定は Models フォルダの Gemma 4（無ければ最初の .gguf、
    /// それも無ければ Apple）。画面から読んだメールに対して、Apple のモデルは差出人の立場で書いてしまったため。
    var replyModel = Settings.defaultReplyModel()

    static func defaultReplyModel() -> String {
        let models = LlamaModel.available().filter { !LlamaModel.isExcluded($0) }
        return models.first { $0.lowercased().contains("gemma-4") } ?? models.first ?? ""
    }
    /// 試験中：言い直しの無い文も LLM で整える（明らかな聞き間違いと句読点だけ）。設定画面には出さない。
    var refineAlways = false
    /// .gguf のモデルを、この分数だけ使わなければ外してメモリを返す（0 なら外さない）。外している間は Apple のモデルで清書する。
    var llmIdleUnloadMinutes = 10
    /// デバッグモード：音声入力の音声を recordings/ に、認識した本文・整えた文・LLM の答えを debug.log に残す（端末内だけ）。
    /// 不具合を調べるため。オフにすると残さない（app.log には今までどおり件数と時間だけ）。
    var debugMode = true
    /// メール返信の名乗り（例：「株式会社〇〇の山田です。」）。返信文の冒頭の挨拶の直後に入れる。空なら入れない。
    var emailIntro = ""
    /// メール返信の署名。LLM に書かせず、返信文の最後にそのまま付ける。空なら付けない。チャットには付けない。
    var emailSignature = ""
    /// 試験中：録音中に、続きがある文の清書を先に始める（既定はオン）。
    var refinePrefetch = true

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings()
        activation = try c.decodeIfPresent(Activation.self, forKey: .activation) ?? d.activation
        emailHotKey = try c.decodeIfPresent(HotKeySpec.self, forKey: .emailHotKey) ?? d.emailHotKey
        chatHotKey = try c.decodeIfPresent(HotKeySpec.self, forKey: .chatHotKey) ?? d.chatHotKey
        pasteLastHotKey = try c.decodeIfPresent(HotKeySpec.self, forKey: .pasteLastHotKey) ?? d.pasteLastHotKey
        if let decoded = try c.decodeIfPresent(HotKeySpec.self, forKey: .normalHotKey) {
            let hasCount = (try? c.nestedContainer(keyedBy: HotKeySpec.CodingKeys.self, forKey: .normalHotKey).contains(.count)) ?? false
            let (migrated, didMigrate) = HotKeySpec.migrateLegacyNormal(decoded, hasCountKey: hasCount)
            let others = [emailHotKey, chatHotKey] + [pasteLastHotKey].compactMap { $0 }
            if didMigrate, !others.contains(where: { $0.normalizedIdentity == migrated.normalizedIdentity }) {
                normalHotKey = migrated
            } else {
                normalHotKey = decoded
            }
        } else {
            normalHotKey = d.normalHotKey
        }
        inputDevice = try c.decodeIfPresent(String.self, forKey: .inputDevice) ?? d.inputDevice
        restoreClipboard = try c.decodeIfPresent(Bool.self, forKey: .restoreClipboard) ?? d.restoreClipboard
        refineCorrections = try c.decodeIfPresent(Bool.self, forKey: .refineCorrections) ?? d.refineCorrections
        llmTimeoutMs = try c.decodeIfPresent(Int.self, forKey: .llmTimeoutMs) ?? d.llmTimeoutMs
        correctionWords = try c.decodeIfPresent([String].self, forKey: .correctionWords) ?? d.correctionWords
        screenTerms = try c.decodeIfPresent(Bool.self, forKey: .screenTerms) ?? d.screenTerms
        screenTermsScope = try c.decodeIfPresent(ScreenTerms.Scope.self, forKey: .screenTermsScope) ?? d.screenTermsScope
        screenOCR = try c.decodeIfPresent(Bool.self, forKey: .screenOCR) ?? d.screenOCR
        recognizer = try c.decodeIfPresent(Recognizer.self, forKey: .recognizer) ?? d.recognizer
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? d.launchAtLogin
        llmModel = try c.decodeIfPresent(String.self, forKey: .llmModel) ?? d.llmModel
        replyModel = try c.decodeIfPresent(String.self, forKey: .replyModel) ?? d.replyModel
        refineAlways = try c.decodeIfPresent(Bool.self, forKey: .refineAlways) ?? d.refineAlways
        llmIdleUnloadMinutes = try c.decodeIfPresent(Int.self, forKey: .llmIdleUnloadMinutes) ?? d.llmIdleUnloadMinutes
        debugMode = try c.decodeIfPresent(Bool.self, forKey: .debugMode) ?? d.debugMode
        emailIntro = try c.decodeIfPresent(String.self, forKey: .emailIntro) ?? d.emailIntro
        emailSignature = try c.decodeIfPresent(String.self, forKey: .emailSignature) ?? d.emailSignature
        refinePrefetch = try c.decodeIfPresent(Bool.self, forKey: .refinePrefetch) ?? d.refinePrefetch
    }

    /// ~/Library/Application Support/Hanasu/。初めて使うときに、旧名（Kikitori、その前の KallioVoice）のフォルダがあって
    /// 新しい方が無ければ、フォルダごと名前を変えて引き継ぐ（Issue #7。設定・辞書・候補・録音・Models/ の .gguf がそのまま使える）。
    /// 旧名のフォルダは新しい順に探し、最初に見つかったものを移す。
    static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Hanasu", isDirectory: true)
        for legacy in legacyNames {
            migrateLegacyDirectory(from: base.appendingPathComponent(legacy, isDirectory: true), to: dir)
        }
        return dir
    }()

    /// 旧名（新しい順）。
    static let legacyNames = ["Kikitori", "KallioVoice"]

    /// 旧名のフォルダを新しい名前に移す。同じボリュームの中の名前の変更なので、Models/ が大きくてもすぐ終わる。
    /// 新しいフォルダがすでにあるときは何もしない（両方あるときに混ぜない）。
    /// ここでは AppLog を使えない（AppLog が directory を読むため）ので、結果は新しいフォルダの app.log に直接書く。
    static func migrateLegacyDirectory(from old: URL, to new: URL) {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: old.path, isDirectory: &isDir), isDir.boolValue,
              !fm.fileExists(atPath: new.path) else { return }
        let line: String
        do {
            try fm.moveItem(at: old, to: new)
            line = "旧名のフォルダ（\(old.lastPathComponent)）を Hanasu に移した"
        } catch {
            line = "旧名のフォルダ（\(old.lastPathComponent)）を移せなかった: \(error)"
        }
        try? fm.createDirectory(at: new, withIntermediateDirectories: true)
        let log = new.appendingPathComponent("app.log")
        let text = "\(ISO8601DateFormatter().string(from: Date())) \(line)\n"
        if let h = try? FileHandle(forWritingTo: log) {
            h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close()
        } else {
            try? text.write(to: log, atomically: true, encoding: .utf8)
        }
    }

    static var fileURL: URL { directory.appendingPathComponent("settings.json") }

    /// 書き出す（メニューから設定を変えたとき）。
    func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do { try enc.encode(self).write(to: Self.fileURL) }
        catch { AppLog.write("settings.json の書き込みに失敗: \(error)") }
    }

    /// 読み込む。ファイルが無ければ既定値で作る。旧既定（右Command 1回）から右Command 2回に移行したときは書き戻す。
    static func load() -> Settings {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: fileURL) {
            do {
                let s = try JSONDecoder().decode(Settings.self, from: data)
                if Self.lacksNormalHotKeyCount(in: data), s.normalHotKey.count == 2 {
                    s.save()
                    AppLog.write("通常ショートカットを旧既定（右Command 1回）から右Command 2回に移行した")
                }
                return s
            }
            catch { AppLog.write("settings.json の読み込みに失敗: \(error)") }
            return Settings()
        }
        let s = Settings()
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(s).write(to: fileURL)
        return s
    }

    private static func lacksNormalHotKeyCount(in data: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let normal = root["normalHotKey"] as? [String: Any] else { return false }
        return normal["count"] == nil
    }
}

/// ~/Library/Application Support/Hanasu/app.log に追記する（認識したテキストは書かない）。
enum AppLog {
    static func write(_ line: String) {
        append("\(ISO8601DateFormatter().string(from: Date())) \(line)\n", to: "app.log")
    }

    static func append(_ text: String, to name: String) {
        let url = Settings.directory.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: Settings.directory, withIntermediateDirectories: true)
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close()
        } else {
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

/// ログと、デバッグモードで残した録音の片付け（設定画面の「ログと録音を消す」）。
enum LogFiles {
    static let names = ["app.log", "debug.log", "latency.jsonl", "test.log"]
    static var recordingsDirectory: URL { Settings.directory.appendingPathComponent("recordings", isDirectory: true) }

    /// ログ4つと、recordings/ の録音を消す。正解の文（.truth.tsv）が付いた録音（テスト用の本人の録音）は残す。
    /// 消したファイルの数を返す。
    static func clear() -> Int {
        let fm = FileManager.default
        var n = 0
        for name in names {
            let url = Settings.directory.appendingPathComponent(name)
            if fm.fileExists(atPath: url.path), (try? fm.removeItem(at: url)) != nil { n += 1 }
        }
        let dir = recordingsDirectory
        let files = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        for f in files where f.hasPrefix("rec-") && f.hasSuffix(".caf") {
            let truth = (f as NSString).deletingPathExtension + ".truth.tsv"
            if files.contains(truth) { continue }
            if (try? fm.removeItem(at: dir.appendingPathComponent(f))) != nil { n += 1 }
        }
        return n
    }
}
