import AppKit

extension AppDelegate {
    // MARK: - 画面の語（ScreenTerms + PhoneticMatcher）

    /// 前面アプリの画面から英字語を拾い始める。AX の呼び出しは遅いことがあるので、メインスレッドの外で行う。
    func startScreenTerms(testScreen: URL?) {
        clearScreenTerms()
        // 辞書の語は、画面の語が無くても読みの照合に使う（崩れたカタカナも、読みが近ければ直す）。
        let dictTerms = processor.dictionaryTerms
        if !dictTerms.isEmpty { matcher = PhoneticMatcher(terms: dictTerms) }
        // 辞書の漢字・カタカナの言葉（「西中地所」など）も、表記をそろえる対象にする（登録したよみがなと、推した読みの両方）。
        let dictJa: [ReadingMatcher.Term] = processor.dictionary.words
            .filter { w in w.word.unicodeScalars.contains { !$0.isASCII } }
            .flatMap { w in ([w.reading] + ReadingMatcher.readings(of: w.word)).map { ReadingMatcher.Term(text: w.word, reading: Kana.hiragana($0)) } }
        if !dictJa.isEmpty { readingMatcher = ReadingMatcher(terms: dictJa) }
        guard settings.screenTerms else { return }
        let scope = settings.screenTermsScope
        let task = ScreenTask.detached {
            let result: ScreenTerms.Result
            if let testScreen {
                let text = (try? String(contentsOf: testScreen, encoding: .utf8)) ?? ""
                result = ScreenTerms.Result(terms: TermExtractor.extract(text), app: "test:\(testScreen.lastPathComponent)",
                                            elements: 0, characters: text.count, elapsedMs: 0, text: text)
            } else {
                result = ScreenTerms.capture(scope: scope)
            }
            return (result, PhoneticMatcher(terms: dictTerms + result.terms))
        }
        screenTask = task
        // 拾い終わったら、それ以降に確定する区間から照合に使う（HUD にも置換後の文字が出る）。
        Task { [weak self] in
            let (r, m) = await task.value
            guard let self, self.screenTask == task else { return }
            if self.ocrResult == nil { self.matcher = m }  // OCR が先に終わっていれば、そちらの照合器（両方の語）を使う
            self.screenResult = r
            // 画面の日本語の言葉は別に抜き出す（初回は辞書の問い合わせで遅いことがあるので、英字語の照合を待たせない）。
            let text = r.text
            self.readingTask = Task { [weak self] in
                let rm = await Task.detached { () -> (ReadingMatcher, Int) in
                    let ja = ReadingMatcher.extractTerms(text)
                    return (ReadingMatcher(terms: dictJa + ja), Set(ja.map(\.text)).count)
                }.value
                guard let self, self.screenTask == task else { return }
                self.readingMatcher = rm.0
                self.readingTerms = rm.1
            }
        }
        // 画面の OCR。画面収録の許可があるときだけ。アクセシビリティの語とまとめて照合器を作り直す。
        guard testScreen == nil, settings.screenOCR, ScreenOCR.permitted else { return }
        let ocr = OCRTask.detached {
            let o = await ScreenOCR.capture()
            let (ax, _) = await task.value
            var seen = Set(ax.terms.map(\.text))
            let merged = dictTerms + ax.terms + o.terms.filter { seen.insert($0.text).inserted }
            return (o, PhoneticMatcher(terms: merged))
        }
        ocrTask = ocr
        Task { [weak self] in
            let (o, m) = await ocr.value
            guard let self, self.ocrTask == ocr else { return }
            self.matcher = m
            self.ocrResult = o
        }
    }

    /// 読みの近いカタカナを、画面の語に置き換える（辞書置換・フィラー削除の後）。
    func fixReadings(_ s: String) -> String {
        guard let matcher, !matcher.isEmpty else { return fixJapanese(s) }
        let (out, reps) = matcher.apply(s)
        phoneticReplaced += reps.count
        return fixJapanese(out)
    }

    /// 画面（と辞書）の日本語の言葉に、読みが同じで表記が違う部分をそろえる。
    func fixJapanese(_ s: String) -> String {
        guard let readingMatcher, !readingMatcher.isEmpty else { return s }
        let (out, n) = readingMatcher.apply(s)
        readingReplaced += n
        return out
    }

    func clearScreenTerms() {
        screenTask = nil
        screenResult = nil
        ocrTask = nil
        ocrResult = nil
        matcher = nil
        phoneticReplaced = 0
        readingTask?.cancel()
        readingTask = nil
        readingMatcher = nil
        readingReplaced = 0
        readingTerms = 0
    }
}
