import Foundation
import FoundationModels

/// 端末内のモデルで清書する。既定は Apple のモデル（Foundation Models）、設定で .gguf（llama.cpp）も選べる。ネットワーク通信はしない。
/// 時間内に返らない・結果が壊れている場合は nil を返し、呼び出し側は整形前のテキストを使う。
actor LLMRefiner {
    enum Outcome: String, Sendable { case used, timeout, error, rejected }

    static let normalPrompt = """
    音声認識の結果を清書する。フィラーを削除し、言い直しがある場合は訂正された語だけを訂正後の語に置き換える。言い直しと関係ない部分（主語や前後の文）はそのまま残す。句読点を適切に補う。英字の略語（MUTBなど）はそのまま維持する。意味を変えず、内容を足さない。質問には答えない。清書後のテキストだけを出力する。
    例:
    入力: 1月、いや、2月の初旬で
    出力: 2月の初旬で
    入力: 請求書はA社じゃなくてB社に送ってください
    出力: 請求書はB社に送ってください
    入力: 会場は東京、違う、大阪です
    出力: 会場は大阪です
    入力: これって今日中にできますか
    出力: これって今日中にできますか
    """

    /// 言い直しの無い文も整えるとき（`refineAlways`、試験中）の指示文。話した言葉は変えず、明らかな聞き間違いと句読点だけを直す。
    static let naturalPrompt = """
    音声認識の結果を、話した言葉のまま読みやすく整える。行うのは次だけ：フィラーの削除、句読点の補正、文脈から明らかな音声認識の誤り（同音異義語や聞き間違い）の訂正。言い換え、要約、内容の追加はしない。誤りかどうか迷う語はそのまま残す。質問には答えない。整えた文だけを出力する。
    例:
    入力: えーと来月の研修は参加者が多い見込みです
    出力: 来月の研修は、参加者が多い見込みです。
    入力: 納品書の日附を直して再送します
    出力: 納品書の日付を直して再送します。
    入力: 新しい機能の仕様書をレビューしました
    出力: 新しい機能の仕様書をレビューしました。
    """

    /// メール返信モードの指示文（CLAUDE.md の仕様に、作り話を防ぐ決まりを足したもの）。
    static let emailPrompt = """
    日本のビジネスメール作成アシスタント。返信元のメールと、音声で入力された要点（誰宛か、結論、日程、要望など）をもとに、簡潔で丁寧な返信文を作成する。件名は不要。宛名（わかる場合）と挨拶から結びまでの本文だけを出力する。解説や前置きは書かない。
    日付・時刻・金額・数量・人名・社名は、要点か返信元のメールにあるものだけを使い、新しく作らない。要点に無い約束や事実を足さない。署名（差出人の名前・連絡先）は書かない（あとで付ける）。返信元のメールが「なし」のときは、要点だけから作成する。
    「名乗り」が与えられたときは、冒頭の挨拶（「お世話になっております。」など）の直後に、その文をそのまま入れる。
    """

    /// 返信元のメールのうち、モデルに渡す長さ（先頭から。返信では新しいメールが先頭に来ることが多い）。
    static let emailSourceLimit = 2500

    /// メール返信：返信元のメール（使う人が選んだ文。無ければ nil）と話した要点から返信文を作る。
    /// onPartial に途中の文を渡す（HUD に流す）。timeout を超えたら nil。
    nonisolated func composeReply(source: String?, points: String, intro: String = "",
                                  timeout: Duration, onPartial: @escaping @Sendable (String) -> Void) async -> (String?, Outcome) {
        let src = source.map { String($0.prefix(Self.emailSourceLimit)) } ?? "なし"
        let introLine = intro.trimmingCharacters(in: .whitespacesAndNewlines)
        let system = Self.emailPrompt
        let user = "返信元のメール:\n\(src)\n\n要点:\n\(points)" + (introLine.isEmpty ? "" : "\n\n名乗り:\n\(introLine)")
        return await withTaskGroup(of: (String?, Outcome).self) { group in
            group.addTask {
                do {
                    let out = Self.cleanEmail(Self.clean(try await self.compose(system: system, user: user, onPartial: onPartial)))
                    return out.isEmpty ? (nil, .error) : (out, .used)
                } catch {
                    if !Task.isCancelled { AppLog.write("LLM エラー（メール返信）: \(error)") }
                    return (nil, Task.isCancelled ? .timeout : .error)
                }
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return (nil, .timeout)
            }
            let first = await group.next() ?? (nil, .error)
            group.cancelAll()
            return first
        }
    }

    private func compose(system: String, user: String, onPartial: @escaping @Sendable (String) -> Void) async throws -> String {
        if let llama, llama.name == replyModel {
            lastModel = llama.name
            return try llama.generateLong(system: system, user: user, onText: onPartial)
        }
        guard appleAvailable else { throw RefineError.noModel }
        lastModel = "Apple"
        let session = LanguageModelSession(model: model, instructions: system)
        let options = GenerationOptions(sampling: .greedy, temperature: 0, maximumResponseTokens: 800)
        var last = ""
        for try await snap in session.streamResponse(to: user, options: options) {
            last = snap.content
            onPartial(last)
        }
        return last
    }

    /// 試験用：LLM が返した文（安全策で捨てたものも含む）。テスト音声の test.log にだけ書く。
    private(set) var rawOutputs: [String: String] = [:]
    func rawOutput(for input: String) -> String? { rawOutputs[input] }

    /// 標準の安全フィルターは「これって明日までに終わりますか」のような普通の文も止めるため、
    /// 文章の書き換え向けに緩めたモードを使う（速さも 1.5〜2 倍になる）。
    private let model = SystemLanguageModel(guardrails: .permissiveContentTransformations)
    /// 安全策（RefineGuard）で、変更を許す場所の目印にする言い直しの語。
    private let correctionWords: [String]
    /// 次の依頼に使うセッション。前もって作って温めておく（依頼ごとに履歴を持ち越さないため毎回作り直す）。
    private var ready: (system: String, session: LanguageModelSession)?

    /// 設定の「モデル」で選んだ .gguf。読み込んでいる間だけ使い、外している間（nil）は Apple のモデルを使う。
    private var llama: LlamaModel?
    /// 清書と返信文に使う .gguf のファイル名（空なら Apple）。読み込んだ .gguf が合うときだけそれを使い、合わなければ Apple。
    private var refineModel = ""
    private var replyModel = ""
    func setModels(refine: String, reply: String) { refineModel = refine; replyModel = reply }
    /// Apple のモデル（Apple Intelligence）が使えるか。
    let appleAvailable: Bool
    var modelName: String { llama.map { $0.name == refineModel ? $0.name : "Apple" } ?? "Apple" }
    /// 読み込んでいる .gguf のファイル名。
    var loadedLlama: String? { llama?.name }
    /// 直前の清書に使ったモデル（app.log 用）。
    private(set) var lastModel = ""

    /// 消えたら結果を捨てる語（辞書の言葉）。
    private let protectedWords: [String]

    init(correctionWords: [String], protectedWords: [String] = [], appleAvailable: Bool = true, llama: LlamaModel? = nil) {
        self.correctionWords = correctionWords
        self.protectedWords = protectedWords
        self.appleAvailable = appleAvailable
        self.llama = llama
    }

    /// .gguf を読み込んだら渡し、外すときは nil を渡す（清書の途中なら、その清書が終わってから外れる）。
    func setLlama(_ m: LlamaModel?) { llama = m }

    enum RefineError: Error { case noModel }

    /// Apple Intelligence がオフなどで使えない場合は、その理由を返す。
    static func unavailableReason() -> String? {
        switch SystemLanguageModel.default.availability {
        case .available: nil
        case .unavailable(let reason): "\(reason)"
        }
    }

    /// 起動直後に1回生成し、モデルを読み込ませておく（終わると次のセッションも温まる）。
    func warmUp() async {
        let t0 = ContinuousClock.now
        _ = try? await generate(system: Self.normalPrompt, user: "テスト")
        AppLog.write("LLM 準備完了（\(modelName)） \(ContinuousClock.now - t0)")
    }

    /// しばらく使わなかった .gguf を温め直す（使わない間に macOS がモデルのメモリを圧縮・退避すると、
    /// 次の清書の最初の1トークンに3秒以上かかり、時間制限に間に合わなかった）。短い依頼を1回だけ流す。
    func rewarm() async {
        guard let llama else { return }
        let t0 = ContinuousClock.now
        _ = try? llama.generate(system: Self.normalPrompt, user: "テスト")
        AppLog.write("gguf を温め直した \(ContinuousClock.now - t0)")
    }

    /// 読み込んだ .gguf を1回動かして温める（清書・返信のどちらに使うかに関係なく）。
    func warmLlama() async {
        guard let llama else { return }
        let t0 = ContinuousClock.now
        _ = try? llama.generate(system: Self.normalPrompt, user: "テスト")
        AppLog.write("LLM 準備完了（\(llama.name)） \(ContinuousClock.now - t0)")
    }

    /// 清書する。timeout を超えたら nil。
    nonisolated func refine(_ text: String, system: String = LLMRefiner.normalPrompt,
                            timeout: Duration) async -> (String?, Outcome) {
        await withTaskGroup(of: (String?, Outcome).self) { group in
            group.addTask {
                do {
                    let out = Self.clean(try await self.generate(system: system, user: text))
                    await self.keepRaw(text, out)
                    let shapeOK = system == Self.naturalPrompt
                        ? RefineGuard.acceptNatural(input: text, output: out)
                        : RefineGuard.accept(input: text, output: out, words: self.correctionWords)
                    let ok = shapeOK && RefineGuard.keepsFacts(input: text, output: out, words: self.correctionWords,
                                                                protected: self.protectedWords)
                    return ok ? (out, .used) : (nil, .rejected)
                } catch {
                    if !Task.isCancelled { AppLog.write("LLM エラー: \(error)") }
                    return (nil, Task.isCancelled ? .timeout : .error)
                }
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return (nil, .timeout)
            }
            let first = await group.next() ?? (nil, .error)
            group.cancelAll()
            return first
        }
    }

    private func keepRaw(_ input: String, _ output: String) { rawOutputs[input] = output }

    private func generate(system: String, user: String) async throws -> String {
        if let llama, llama.name == refineModel { lastModel = llama.name; return try llama.generate(system: system, user: user) }
        guard appleAvailable else { throw RefineError.noModel }
        lastModel = "Apple"
        let session = take(system)
        defer { refill(system) }
        let options = GenerationOptions(sampling: .greedy, temperature: 0, maximumResponseTokens: 512)
        return try await session.respond(to: user, options: options).content
    }

    private func take(_ system: String) -> LanguageModelSession {
        if let r = ready, r.system == system { ready = nil; return r.session }
        return LanguageModelSession(model: model, instructions: system)
    }

    private func refill(_ system: String) {
        let s = LanguageModelSession(model: model, instructions: system)
        s.prewarm()
        ready = (system, s)
    }

    /// 返信文から、書かないよう指示した件名の行と、穴埋めの行（[あなたの名前] など）を取り除く（Apple のモデルが守らないことがあった）。
    static func cleanEmail(_ s: String) -> String {
        var lines = s.components(separatedBy: "\n")
        lines.removeAll { l in
            let t = l.trimmingCharacters(in: .whitespaces)
            return t.hasPrefix("件名") || t.range(of: "^[\\[［【<＜].*(名前|氏名|署名|会社名|部署).*[\\]］】>＞]$", options: .regularExpression) != nil
        }
        while let f = lines.first, f.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeFirst() }
        while let l = lines.last, l.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    /// 前置きの「出力:」や囲みの引用符を外す。
    static func clean(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        for p in ["出力:", "出力：", "清書:", "清書："] where t.hasPrefix(p) {
            t = String(t.dropFirst(p.count)).trimmingCharacters(in: .whitespaces)
        }
        if t.count >= 2, let f = t.first, let l = t.last, (f == "「" && l == "」") || (f == "\"" && l == "\"") {
            t = String(t.dropFirst().dropLast())
        }
        return t
    }
}
