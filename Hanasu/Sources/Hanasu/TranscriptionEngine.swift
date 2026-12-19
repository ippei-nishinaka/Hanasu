import AVFoundation
import Foundation
import Speech

/// 途中経過。finalized は確定済み、volatile は仮の認識結果。
struct TranscriptUpdate: Sendable {
    var finalized: String
    var volatile: String
    /// 今回新たに確定した区間（無ければ nil）。
    var newSegment: String?
}

/// オーディオスレッドから呼ばれる、認識エンジンへの音声の入口。
final class AudioSink: @unchecked Sendable {
    let format: AVAudioFormat
    private let yieldBuffer: @Sendable (AVAudioPCMBuffer) -> Void
    init(format: AVAudioFormat, yield: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {
        self.format = format
        self.yieldBuffer = yield
    }
    func send(_ buffer: AVAudioPCMBuffer) { yieldBuffer(buffer) }
}

/// 認識の方式（すべて Apple の端末内のモデル）。
enum Recognizer: String, Codable, Sendable, CaseIterable {
    /// SpeechTranscriber（macOS 26 の新しい認識）。
    case speech
    /// SpeechTranscriber に fastResults を付けたもの（速さ優先、精度が下がるとされる）。
    case speechFast
    /// DictationTranscriber（システムの音声入力と同じ系統）。比較の調査用（精度がいちばん低かった）。
    case dictation
    /// 速い認識（fastResults あり）と正確な認識（なし）を同じ音声で並べて動かす。
    /// HUD の途中経過は速いほう、確定して貼り付ける文は正確なほうを使う（既定）。
    case hybrid
}

/// 認識エンジンの差し替え口（ほかの端末内の認識エンジンに替えられるようにする）。
@MainActor
protocol TranscriptionEngine: AnyObject {
    /// 起動時に呼ぶ。モデルを読み込み、次の録音をすぐ始められる状態にする。
    func prepare() async throws
    /// 語彙ヒント（固有名詞など）。次の録音から効く。
    func setHints(_ hints: [String])
    /// 認識の方式。次の録音から効く。
    func setRecognizer(_ r: Recognizer)
    /// 録音を始める。返した AudioSink に、その format の音声を流し込む。
    func start(onUpdate: @escaping @MainActor (TranscriptUpdate) -> Void) async throws -> AudioSink
    /// 入力を締めて、最後まで確定させたテキストを返す。
    func finish() async throws -> String
    /// 「改行」と話した位置に改行を入れた、確定区間の列（hybrid だけ。改行が無ければ nil）。finish() の後に呼ぶ。
    func segmentsWithNewlines() -> [String]?
    /// 録音中の表示用：今までに「改行」と話した位置に改行を入れる（hybrid だけ。無ければ nil）。
    func previewNewlines(_ segments: [String]) -> [String]?
    func cancel() async
}

/// SpeechAnalyzer + SpeechTranscriber または DictationTranscriber（ja_JP、volatile results あり）。
@MainActor
final class SpeechAnalyzerEngine: TranscriptionEngine {
    private let locale = Locale(identifier: "ja_JP")

    private final class Session {
        /// 解析器。最後のものが貼り付ける文を作る（ほかは途中経過の表示用で、停止時は待たずに止める）。
        let analyzers: [SpeechAnalyzer]
        let format: AVAudioFormat
        /// 認識結果を読み続けるタスクを作る（方式ごとに結果の型が違うため、閉包にしておく）。
        let readResults: (@escaping @MainActor (TranscriptUpdate) -> Void) -> Task<String, Error>
        var continuations: [AsyncStream<AnalyzerInput>.Continuation] = []
        var resultsTask: Task<String, Error>?
        /// 「改行」の位置を見つけるための DictationTranscriber（hybrid だけ）。
        /// SpeechTranscriber は「改行」と話すと何も出さずに捨てるが、DictationTranscriber は改行文字を出すため。
        var newlineAnalyzer: SpeechAnalyzer?
        var newlineModule: DictationTranscriber?
        var newlineTask: Task<Void, Never>?
        let tracker: NewlineTracker
        init(analyzers: [SpeechAnalyzer], format: AVAudioFormat,
             readResults: @escaping (@escaping @MainActor (TranscriptUpdate) -> Void) -> Task<String, Error>,
             tracker: NewlineTracker) {
            self.tracker = tracker
            self.analyzers = analyzers
            self.format = format
            self.readResults = readResults
        }
    }

    /// 正確なほうの確定区間（文字の位置と音声の時刻）と、「改行」と話した時刻を集め、改行を差し込む。
    @MainActor final class NewlineTracker {
        /// 正確なほうの確定区間。
        var segments: [String] = []
        /// DictationTranscriber の確定した文と、最新の途中経過。
        var dictFinals: [String] = []
        var dictVolatile = ""

        func add(_ text: AttributedString) { segments.append(String(text.characters)) }

        func addDictation(_ text: AttributedString, isFinal: Bool) {
            let t = String(text.characters)
            if isFinal { dictFinals.append(t); dictVolatile = "" } else { dictVolatile = t }
        }

        /// 本文を含まない調べ用の数（app.log に書く）。
        var stats = ""

        /// 改行を入れた区間の列（入れる場所が無ければ nil）。位置の決め方は NewlineAligner。
        func result() -> [String]? {
            let r = NewlineAligner.align(segments: segments, dictation: (dictFinals + [dictVolatile]).joined())
            stats = r.stats
            return r.segments
        }
    }

    /// 結果の列を読み、確定した区間をつなげて返す。
    private static func reader<S: AsyncSequence & Sendable>(_ results: S, text: @escaping @Sendable (S.Element) -> (String, Bool))
        -> (@escaping @MainActor (TranscriptUpdate) -> Void) -> Task<String, Error> {
        { onUpdate in
            Task { @MainActor in
                var finalized = ""
                for try await result in results {
                    let (t, isFinal) = text(result)
                    if isFinal {
                        finalized += t
                        onUpdate(TranscriptUpdate(finalized: finalized, volatile: "", newSegment: t))
                    } else {
                        onUpdate(TranscriptUpdate(finalized: finalized, volatile: t, newSegment: nil))
                    }
                }
                return finalized
            }
        }
    }

    /// 2つの認識を並べて読む。確定した文（finalized・newSegment）は正確なほうだけ。
    /// 途中経過（volatile）は、正確なほうがまだ確定していない時刻より後ろの、速いほうの結果（確定・途中とも）をつなぐ。
    private static func hybridReader(fast: SpeechTranscriber, accurate: SpeechTranscriber, tracker: NewlineTracker)
        -> (@escaping @MainActor (TranscriptUpdate) -> Void) -> Task<String, Error> {
        { onUpdate in
            Task { @MainActor in
                final class State {
                    var finalized = ""
                    var finalEnd = CMTime.zero
                    var fastFinals: [(CMTimeRange, AttributedString)] = []
                    var fastVolatile: (CMTimeRange, AttributedString)?
                    var accVolatile = ""
                }
                let st = State()
                /// 速いほうの結果のうち、正確なほうが確定した時刻より後ろの語だけ（区間ごとではなく語の時刻で切る。
                /// 区間ごとにすると、速いほうが長い区間を1つで返したとき、確定済みの部分まで重ねて表示していた）。
                @MainActor func after(_ text: AttributedString, _ range: CMTimeRange) -> String {
                    guard CMTimeCompare(range.end, st.finalEnd) > 0 else { return "" }
                    guard CMTimeCompare(range.start, st.finalEnd) < 0 else { return String(text.characters) }
                    var out = ""
                    var including = false
                    for run in text.runs {
                        if let r = run.audioTimeRange {
                            // 語の真ん中が確定した時刻より後ろなら、その語から後ろを出す。
                            let mid = CMTimeAdd(r.start, CMTimeMultiplyByRatio(r.duration, multiplier: 1, divisor: 2))
                            including = CMTimeCompare(mid, st.finalEnd) > 0
                        }
                        if including { out += String(text[run.range].characters) }
                    }
                    return out
                }
                /// 正確なほうが数字の頭の桁を落としたとき（「12万8000円」→「28,000円」）、同じ時刻の速いほうの数字
                /// （「128,000」）が、落とした桁を前に足しただけ（1〜2桁）の形なら、その桁を補う。
                @MainActor func repairNumbers(_ text: AttributedString) -> String {
                    var out = ""
                    var fixed = 0
                    let fastRuns: [(CMTimeRange, String)] = (st.fastFinals.map { ($0.0, $0.1) } + (st.fastVolatile.map { [($0.0, $0.1)] } ?? []))
                        .flatMap { _, t in t.runs.compactMap { run in run.audioTimeRange.map { ($0, String(t[run.range].characters)) } } }
                    for run in text.runs {
                        var piece = String(text[run.range].characters)
                        let digits = piece.filter(\.isNumber)
                        if !digits.isEmpty, let r = run.audioTimeRange {
                            // 正確なほうの語と時間が重なる、速いほうの語の数字。
                            let lo = CMTimeSubtract(r.start, CMTime(value: 3, timescale: 10))
                            let near = fastRuns.filter { CMTimeCompare($0.0.end, lo) > 0 && CMTimeCompare($0.0.start, r.end) < 0 }
                            // 速いほうの語に数字のまとまりが1つだけのときに限る（「5名間違えた6名」を「56」と読まない）。
                            let candidates = near.compactMap { (_, t) -> String? in
                                let groups = t.split(whereSeparator: { !$0.isNumber && $0 != "," }).map { $0.filter(\.isNumber) }.filter { !$0.isEmpty }
                                return groups.count == 1 ? groups[0] : nil
                            }
                            if let longer = candidates.first(where: { $0.count > digits.count && $0.count - digits.count <= 2 && $0.hasSuffix(digits) }),
                               let firstDigit = piece.firstIndex(where: \.isNumber) {
                                piece.insert(contentsOf: longer.dropLast(digits.count), at: firstDigit)
                                fixed += 1
                            }
                        }
                        out += piece
                    }
                    if fixed > 0 { AppLog.write("数字の頭の桁を速い認識で補った \(fixed)か所") }
                    return out
                }
                @MainActor func publish(_ newSegment: String?) {
                    var tail = st.fastFinals.map { after($0.1, $0.0) }.joined()
                    if let v = st.fastVolatile { tail += after(v.1, v.0) }
                    // 速いほうに先がなければ、正確なほうの途中経過を出す。
                    if tail.isEmpty { tail = st.accVolatile }
                    onUpdate(TranscriptUpdate(finalized: st.finalized, volatile: tail, newSegment: newSegment))
                }
                let fastTask = Task { @MainActor in
                    for try await r in fast.results {
                        if r.isFinal { st.fastFinals.append((r.range, r.text)); st.fastVolatile = nil }
                        else { st.fastVolatile = (r.range, r.text) }
                        publish(nil)
                    }
                }
                defer { fastTask.cancel() }
                for try await r in accurate.results {
                    let t = r.isFinal ? repairNumbers(r.text) : String(r.text.characters)
                    if r.isFinal {
                        tracker.add(r.text)
                        st.finalized += t
                        st.finalEnd = CMTimeMaximum(st.finalEnd, r.range.end)
                        st.accVolatile = ""
                        publish(t)
                    } else {
                        st.accVolatile = t
                        publish(nil)
                    }
                }
                return st.finalized
            }
        }
    }

    enum EngineError: Error { case noAudioFormat, notRunning }

    /// 準備済みで待機している次のセッション。録音開始時のセットアップ時間をなくすため。
    private var standby: Session?
    private var current: Session?
    private var hints: [String] = []
    private var recognizer: Recognizer = .hybrid

    func setRecognizer(_ r: Recognizer) {
        guard r != recognizer else { return }
        recognizer = r
        guard standby != nil else { return }
        standby = nil
        if current == nil { refillStandby() }
    }

    func setHints(_ hints: [String]) {
        guard hints != self.hints else { return }
        self.hints = hints
        // 待機中のセッションは古いヒントで作られているので作り直す。
        guard standby != nil else { return }  // まだ準備前なら、prepare() が新しいヒントで作る
        standby = nil
        if current == nil { refillStandby() }
    }

    func prepare() async throws {
        if standby == nil { standby = try await makeSession() }
    }

    private func makeSession() async throws -> Session {
        let modules: [any SpeechModule]
        /// 解析器ごとのモジュール。hybrid は速いほうと正確なほうを別の解析器にする
        /// （1つの解析器に2つ入れると、5回に1回ほど速いほうの結果が録音中に1つも出なかった）。
        var groups: [[any SpeechModule]]? = nil
        let read: (@escaping @MainActor (TranscriptUpdate) -> Void) -> Task<String, Error>
        let tracker = NewlineTracker()
        var newline: DictationTranscriber?
        switch recognizer {
        case .speech, .speechFast:
            let t = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                      reportingOptions: recognizer == .speechFast ? [.volatileResults, .fastResults] : [.volatileResults],
                                      attributeOptions: [])
            modules = [t]
            read = Self.reader(t.results) { (String($0.text.characters), $0.isFinal) }
        case .hybrid:
            let fast = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                         reportingOptions: [.volatileResults, .fastResults], attributeOptions: [.audioTimeRange])
            let accurate = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                             reportingOptions: [.volatileResults], attributeOptions: [.audioTimeRange])
            let dict = DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [.punctuation],
                                            reportingOptions: [.volatileResults], attributeOptions: [])
            newline = dict
            modules = [fast, accurate, dict]
            // 正確なほうを最後に置く（finish() は最後の解析器を最後まで確定させる）。
            groups = [[fast], [dict], [accurate]]
            read = Self.hybridReader(fast: fast, accurate: accurate, tracker: tracker)
        case .dictation:
            let t = DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [.punctuation],
                                         reportingOptions: [.volatileResults], attributeOptions: [])
            modules = [t]
            read = Self.reader(t.results) { (String($0.text.characters), $0.isFinal) }
        }
        // ja_JP のモデルが導入済みなら何もしない。
        let status = await AssetInventory.status(forModules: modules)
        if status != .installed,
           let request = try await AssetInventory.assetInstallationRequest(supporting: modules) {
            AppLog.write("音声認識モデルを導入します（\(recognizer.rawValue)） status=\(status)")
            try await request.downloadAndInstall()
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules) else {
            throw EngineError.noAudioFormat
        }
        var analyzers: [SpeechAnalyzer] = []
        var newlineAnalyzer: SpeechAnalyzer?
        for g in groups ?? [modules] {
            let analyzer = SpeechAnalyzer(modules: g)
            if let newline, g.count == 1, g[0] === newline { newlineAnalyzer = analyzer }
            try await analyzer.prepareToAnalyze(in: format)
            if !hints.isEmpty {
                let context = AnalysisContext()
                context.contextualStrings[.general] = hints
                try await analyzer.setContext(context)
            }
            analyzers.append(analyzer)
        }
        if !hints.isEmpty { AppLog.write("語彙ヒントを設定 \(hints.count)件") }
        let session = Session(analyzers: analyzers, format: format, readResults: read, tracker: tracker)
        session.newlineAnalyzer = newlineAnalyzer
        session.newlineModule = newline
        return session
    }

    func start(onUpdate: @escaping @MainActor (TranscriptUpdate) -> Void) async throws -> AudioSink {
        let session: Session
        if let s = standby { session = s; standby = nil } else { session = try await makeSession() }
        current = session

        session.resultsTask = session.readResults(onUpdate)
        if let dict = session.newlineModule {
            let tracker = session.tracker
            session.newlineTask = Task { @MainActor in
                do {
                    for try await r in dict.results { tracker.addDictation(r.text, isFinal: r.isFinal) }
                } catch {}
            }
        }
        var conts: [AsyncStream<AnalyzerInput>.Continuation] = []
        for a in session.analyzers {
            let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
            conts.append(continuation)
            try await a.start(inputSequence: stream)
        }
        session.continuations = conts
        let all = conts
        return AudioSink(format: session.format) { buffer in
            for c in all { c.yield(AnalyzerInput(buffer: buffer)) }
        }
    }

    func finish() async throws -> String {
        guard let session = current else { throw EngineError.notRunning }
        current = nil
        defer { refillStandby() }
        session.continuations.forEach { $0.finish() }
        let main = session.analyzers.last!
        for a in session.analyzers.dropLast() where a !== session.newlineAnalyzer { Task { await a.cancelAndFinishNow() } }
        // 「改行」を見つける認識は待たずに止め、それまでの結果（確定と途中経過）で位置を決める（停止→貼付を遅らせないため）。
        if let a = session.newlineAnalyzer { session.newlineTask?.cancel(); Task { await a.cancelAndFinishNow() } }
        try await main.finalizeAndFinishThroughEndOfInput()
        let text = try await session.resultsTask?.value ?? ""
        lastNewlineSegments = session.newlineAnalyzer == nil ? nil : session.tracker.result()
        lastNewlineStats = session.newlineAnalyzer == nil ? "" : session.tracker.stats
        lastDictation = (session.tracker.dictFinals + [session.tracker.dictVolatile]).joined()
        return text
    }

    private var lastNewlineSegments: [String]?
    private(set) var lastNewlineStats = ""
    /// 改行を見つける認識の結果（テスト音声の test.log にだけ書く。app.log には書かない）。
    private(set) var lastDictation = ""
    func segmentsWithNewlines() -> [String]? { lastNewlineSegments }

    func previewNewlines(_ segments: [String]) -> [String]? {
        guard let t = current?.tracker, current?.newlineAnalyzer != nil else { return nil }
        let dict = (t.dictFinals + [t.dictVolatile]).joined()
        guard dict.contains("\n") else { return nil }
        return NewlineAligner.align(segments: segments, dictation: dict, allowTrailing: true).segments
    }

    func cancel() async {
        guard let session = current else { return }
        current = nil
        session.continuations.forEach { $0.finish() }
        session.resultsTask?.cancel()
        session.newlineTask?.cancel()
        lastNewlineSegments = nil
        for a in session.analyzers { await a.cancelAndFinishNow() }
        refillStandby()
    }

    private func refillStandby() {
        Task { @MainActor in
            do { try await prepare() } catch { AppLog.write("次のセッションの準備に失敗: \(error)") }
        }
    }
}
