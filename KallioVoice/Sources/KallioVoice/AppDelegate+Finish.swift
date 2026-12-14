import AppKit

/// 録音を止めてから貼り付けるまで。
/// 認識を確定 → 画面の語をまだ当てていない区間に当てる → Delete で消した文字を消し、言い直しを決まりごとで直す
/// →（メール返信なら）返信元（選んだ文）と話した要点から返信文を作る
/// →（通常・チャットなら）言い直しの残る文を LLM で清書 → つなぐ
/// →（チャットなら）呼びかけ・挨拶・結びを外す →（メール返信なら）下書きを見せて Enter を待つ → 貼る → ログ。
extension AppDelegate {
    func stop() {
        guard case .recording(let mode) = state else { return }
        latency.mark(.stop)
        if testFile == nil { playSound(start: false) }
        state = .finishing
        hotkeys.setRecordingKeys(false)
        stopDeleteRepeat()
        hud.showFinishing()
        updateIcon()
        Task { await finish(mode) }
    }

    private func finish(_ mode: Mode) async {
        let raw = await finishRecognition()
        await applyLateScreenTerms()
        // 試験・デバッグのログ用（清書の途中で設定が読み直されても、使った清書器の答えを書く）。
        let usedRefiner = refiner
        let (edited, ruleFixes) = applyDeletesAndRules()
        var baseText = edited

        // メール返信：返信元（選んだ文）と話した要点から返信文を作る（Esc でやめたら何も貼らない）。
        // 通常・チャットは言い直しの残る文を清書する。
        var reply: ComposedReply?
        var source: SelectionReader.Result?
        let refine = mode != .email
        if mode == .email {
            source = await emailSourceTask?.value
            emailSourceTask = nil
            if let r = refiner, !baseText.isEmpty {
                guard let composed = await composeReply(points: baseText, source: source, refiner: r) else {
                    hud.hide()
                    AppLog.write("\(mode.label)をやめた")
                    endFinishing()
                    return
                }
                reply = composed
                baseText = composed.text
            }
        }

        let refined = await refineUnits(baseText, refine: refine)
        var outcomes = refined.outcomes
        if ruleFixes > 0 { outcomes.insert("rule", at: 0) }
        if let reply { outcomes.append(reply.outcome) }
        cancelRefining()
        if !outcomes.isEmpty { latency.mark(.llm) }

        var text = Self.assemble(refined.parts, signature: reply?.signature)
        // チャット：用件だけにする（先頭の呼びかけ・宛先・挨拶と、末尾の結びを外す）。
        if mode == .chat {
            let cleaned = ChatReplyCleaner.clean(text)
            if cleaned != text { text = cleaned; outcomes.append("chat-trim") }
        }
        let llm = outcomes.isEmpty ? "skipped" : outcomes.joined(separator: ",")
        // メール返信：下書きを HUD に出し、Enter で貼る・Esc でやめる（テスト音声では待たずに進む）。
        // latency の paste は、メール返信では下書きを出した時刻（人が読む時間を含めない）。
        if mode == .email, testFile == nil || testReview, !text.isEmpty {
            latency.mark(.paste)
            guard await review(text, reply: reply, source: source) else {
                hud.hide()
                latency.commit(mode: mode.rawValue, chars: 0, llm: llm)
                AppLog.write("メール返信の下書きを貼らずに閉じた")
                endFinishing()
                return
            }
            // 返信元の文をまだ選んだままなら、選択を解除して先頭にカーソルを置き、返信文の後ろに空行を入れて残す
            // （選んだまま貼ると返信元の文が置き換わって消える）。アクセシビリティで読めないアプリでは前と同じく解除する。
            if let source, source.isSelection {
                let still = SelectionReader.axSelectedText()
                if still == nil || still == source.text {
                    PasteHelper.collapseSelectionToStart()
                    try? await Task.sleep(for: .milliseconds(50))
                    text += "\n\n"
                }
            }
        }
        var blockedSecure = false
        if !text.isEmpty {
            // メール返信は、貼れなかったとき（返信欄の外にカーソルがあった）に ⌘V で貼り直せるよう、クリップボードに残す。
            blockedSecure = deliver(text, keepInClipboard: mode == .email)
            latency.mark(.paste)
            // 入力欄にカーソルが無くて貼り付けが空振りしても、メニューの「最近の入力」から貼り直せるように（Issue #3）。
            history.add(text)
        }
        latency.commit(mode: mode.rawValue, chars: text.count, llm: llm)
        AppLog.write("確定 \(latency.lastSummary) chars=\(text.count) llm=\(llm) updatesWhileRecording=\(updatesWhileRecording) 表示の重なり \(previewOverlaps)")
        await writeContentLog(mode: mode, raw: raw, llm: llm, text: text, units: refined.units, refiner: usedRefiner)

        // 何も聞き取れなかったとき（話さずにもう一度押したなど）は、キャンセルと同じく何も出さずに閉じる。
        if text.isEmpty { hud.hide() }
        else if blockedSecure { hud.showDone("パスワード欄なので貼りませんでした（クリップボードに入っています）\n" + text, hideAfter: 3) }
        else if mode == .email, testFile == nil {
            hud.showDone(text, hideAfter: 2)
            hud.setNote("貼りました。貼れていなければ ⌘V（クリップボードに入っています）")
        }
        else { hud.showDone(text, hideAfter: 1.2) }
        endFinishing()
    }

    /// 待機中に戻す。
    private func endFinishing() {
        testFile = nil
        testReview = false
        clearScreenTerms()
        state = .idle
        updateIcon()
        rebuildMenu()
    }

    // MARK: - 認識の確定

    /// 音声を止めて認識を確定し、「改行」と話した位置に改行を入れた区間で processed を作り直す。認識そのままの文を返す。
    private func finishRecognition() async -> String {
        let started = await startTask?.value ?? false
        audio.stop()
        currentSink = nil
        AppLog.write("audio \(audio.stats.summary)")
        var raw = ""
        if started {
            do { raw = try await engine.finish() } catch { AppLog.write("確定に失敗: \(error)") }
        } else {
            await engine.cancel()
        }
        latency.mark(.final)
        // SpeechTranscriber は「改行」を捨てるため、別の認識で位置を見つけてある。
        if let segs = engine.segmentsWithNewlines() {
            processed = segs.map { fixReadings(processor.process($0)) }
        }
        if let e = engine as? SpeechAnalyzerEngine, !e.lastNewlineStats.isEmpty, !e.lastNewlineStats.hasPrefix("見つけた 0") {
            AppLog.write("改行 \(e.lastNewlineStats)、録音中に改行して表示 \(previewNewlineUpdates)回")
        }
        return raw
    }

    /// 画面の語がまだ照合に使われていない区間（語を拾い終わる前に確定した区間）にも当てる。
    /// 読み取りが終わっていなければ最大150msだけ待ち、間に合わなければ照合しない（短い録音で遅れないため）。
    private func applyLateScreenTerms() async {
        guard let screenTask = self.screenTask else { return }
        let waitUntil = ContinuousClock.now + .milliseconds(150)
        while screenResult == nil || (ocrTask != nil && ocrResult == nil),
              self.screenTask == screenTask, ContinuousClock.now < waitUntil {
            try? await Task.sleep(for: .milliseconds(5))
        }
        guard let result = screenResult else {
            AppLog.write("画面の読み取りが間に合わないため照合しない")
            return
        }
        processed = processed.map(fixReadings)
        let ocr = ocrResult?.summary ?? (ocrTask != nil ? "OCR 間に合わず" : "OCR オフ")
        let ja = readingMatcher.map { _ in "日本語の語 \(readingTerms)件 表記置換 \(readingReplaced)件" } ?? "日本語の語 間に合わず"
        AppLog.write("\(result.summary) \(ocr) 読み置換 \(phoneticReplaced)件 \(ja)")
    }

    /// 録音中に Delete で消した文字を確定した文からも消し（正確な認識・画面の語で書き換わった文に印を移して）、
    /// 言い直しを決まりごとで直す（直せた文は LLM に回さない）。直した文と、決まりごとで直した数を返す。
    private func applyDeletesAndRules() -> (String, Int) {
        deletes.update(processedText)
        let edited = deletes.hasDeletions ? deletes.apply() : processedText
        if deletes.presses > 0 { AppLog.write("Delete で消した \(deletes.presses)文字（貼る文で消えた \(processedText.count - edited.count)文字）") }
        guard settings.refineCorrections, let (fixed, fixes) = RuleCorrector.correct(edited) else { return (edited, 0) }
        AppLog.write("言い直しを決まりごとで直した \(fixes.count)か所（前の文 \(fixes.filter(\.farBack).count)）")
        return (fixed, fixes.count)
    }

    // MARK: - メール返信

    struct ComposedReply {
        /// 貼る文（作れなかったときは話した要点のまま）。
        var text: String
        /// メールの最後に付ける署名。
        var signature: String?
        /// latency の llm に書く結果（email-used・email-timeout など）。
        var outcome: String
        /// 作れなかった理由（HUD に出す）。作れたら nil。
        var failure: String?
    }

    /// 録音中の HUD に、返信元（選んだ文）を読めたかを出す。読めなければ、選んでから押せば返信になることを伝える。
    func showEmailSource() {
        let none = "返信元なし：返信するメールの文を選んでから押すと、それに返信します（このまま話すと要点だけで作ります）"
        guard let task = emailSourceTask else { hud.setNote(none, warning: true); return }
        hud.setNote("返信元を読んでいます…")
        Task {
            let source = await task.value
            guard case .recording(.email) = state, emailSourceTask == task else { return }
            if let source {
                hud.setNote("返信元：選んだ文 \(source.text.count)文字「\(source.snippet())」")
            } else {
                hud.setNote(none, warning: true)
            }
        }
    }

    /// 返信文を作る（途中の文を HUD に流す）。Esc でやめたら nil。
    /// 宛名・挨拶・名乗り・本文・結びに署名を付ける。時間切れ・失敗のときは、話した要点をそのまま貼る文として返す。
    private func composeReply(points: String, source: SelectionReader.Result?, refiner r: LLMRefiner) async -> ComposedReply? {
        hud.showComposing()
        composing = true
        defer { composing = false }
        if testFile == nil { hotkeys.setRecordingKeys(true) }
        // 速さより質が大事なので、.gguf を読み込み中なら（最大15秒）待つ（Apple のモデルは返信の立場を取り違えることがあった）。
        // 待っている間は、何を待っているかを HUD に出す。
        let waitUntil = ContinuousClock.now + .seconds(15)
        if ggufState == .loading { hud.setNote("返信のモデルを読み込んでいます…（初回は10秒ほど）") }
        while ggufState == .loading, ContinuousClock.now < waitUntil, !composeCancelled {
            try? await Task.sleep(for: .milliseconds(100))
        }
        hud.setNote(source.map { "返信元：選んだ文 \($0.text.count)文字「\($0.snippet())」" } ?? "返信元なし（要点だけで作ります）")
        let t0 = ContinuousClock.now
        let firstText = FirstTime()
        let intro = settings.emailIntro
        let task = Task { () -> (String?, LLMRefiner.Outcome) in
            await r.composeReply(source: source?.text, points: points, intro: intro, timeout: .seconds(10)) { partial in
                Task { @MainActor in
                    firstText.mark(ContinuousClock.now - t0)
                    self.hud.updateComposed(partial)
                }
            }
        }
        composeTask = task
        let (reply, outcome) = await task.value
        composeTask = nil
        hotkeys.setRecordingKeys(false)
        if composeCancelled {
            composeCancelled = false
            return nil
        }
        let first = firstText.value.map { "\(Int($0 / .milliseconds(1)))ms" } ?? "-"
        AppLog.write("メール返信 元の文 \(source.map { "\($0.text.count)文字（\($0.method)）" } ?? "なし") 要点 \(points.count)文字 返信 \(reply?.count ?? 0)文字 モデル \(await r.lastModel) 最初の文字 \(first) 生成 \(Int((ContinuousClock.now - t0) / .milliseconds(1)))ms \(outcome.rawValue)")
        var result = ComposedReply(text: points, signature: nil, outcome: "email-\(outcome.rawValue)",
                                   failure: outcome == .timeout ? "時間切れ" : "モデルで作れなかった")
        if let reply {
            result.text = reply
            result.failure = nil
            // 署名は LLM に書かせず、設定した文をそのまま最後に付ける（空白の整理の後で。署名の空白を残すため）。
            let sig = settings.emailSignature.trimmingCharacters(in: .whitespacesAndNewlines)
            if !sig.isEmpty, !reply.contains(sig) { result.signature = sig }
        }
        return result
    }

    /// 下書きを HUD に出し、Enter（true）か Esc（false）を待つ。
    private func review(_ text: String, reply: ComposedReply?, source: SelectionReader.Result?) async -> Bool {
        hud.showReview(text)
        if let failure = reply?.failure {
            hud.setNote("返信文を作れませんでした（\(failure)）。話した要点をそのまま貼ります", warning: true)
        } else if let source, source.isSelection {
            hud.setNote("返信を書く欄をクリックしてから Enter（選んだ文が返信欄の中なら、そのまま Enter でその前に入れます）")
        } else {
            hud.setNote("カーソルの位置に貼ります")
        }
        // テスト音声では Enter・Esc を奪わない（答えは kalliovoice://review）。
        if testFile == nil { hotkeys.setRecordingKeys(true) }
        let ok = await withCheckedContinuation { reviewContinuation = $0 }
        if testFile == nil { hotkeys.setRecordingKeys(false) }
        return ok
    }

    /// 下書きへの答え（Enter：貼る、Esc：やめる）。
    func finishReview(_ paste: Bool) {
        let c = reviewContinuation
        reviewContinuation = nil
        c?.resume(returning: paste)
    }

    // MARK: - 清書

    /// 言い直しの残る文だけを LLM で清書する（refine：通常と、チャットで返信文を作らなかったとき）。録音中に始めた清書があればそれを使い、無い文はここで並列に始める。
    private func refineUnits(_ text: String, refine: Bool) async -> (parts: [String], outcomes: [String], units: [CorrectionDetector.Unit]) {
        let units = refine && refiner != nil ? detector.units(text) : []
        guard !units.isEmpty else { return ([text], [], []) }
        let always = settings.refineAlways
        let needed = units.filter { $0.needsRefine || always }
        let prefetched = needed.filter { refining[$0.text] != nil }.count
        let tasks = units.map { $0.needsRefine || always ? refineTask($0.text, natural: !$0.needsRefine) : nil }
        if !needed.isEmpty {
            AppLog.write("清書 \(needed.count)文（録音中に開始済み \(prefetched)、録音中の依頼 \(refining.count - needed.count + prefetched)件）")
        }
        var parts: [String] = []
        var outcomes: [String] = []
        for (unit, task) in zip(units, tasks) {
            guard let task else { parts.append(unit.text); continue }
            let (out, outcome) = await task.value
            parts.append(out ?? unit.text)
            outcomes.append(outcome.rawValue)
        }
        if !outcomes.isEmpty, let r = refiner { AppLog.write("清書のモデル \(await r.lastModel)") }
        return (parts, outcomes, units)
    }

    // MARK: - 貼り付け

    /// 文をつなぎ、区間をまたいだ「改行の後ろの空白」も消すため全体で空白を整える。
    /// メールは 返信文 →（空行）→ 署名 の順にする（選んでいた返信元の文を残すときの空行は、貼る直前に足す）。
    static func assemble(_ parts: [String], signature: String?) -> String {
        var text = PostProcessor.normalizeSpaces(parts.joined())
        if let signature {
            while text.hasSuffix("\n") { text.removeLast() }
            text += "\n\n" + signature
        }
        return text
    }

    /// 貼る。パスワード欄には貼らず（比べたアプリに倣う）、クリップボードに入れるだけにして true を返す。
    /// テスト中は Cmd+V を送らない（使用中のアプリに文字を入れないため）。
    private func deliver(_ text: String, keepInClipboard: Bool = false) -> Bool {
        if testFile == nil, PasteHelper.focusIsSecure() {
            paster.copyOnly(text)
            AppLog.write("パスワード欄なので貼らない（クリップボードに入れた）")
            return true
        }
        paster.paste(text, restoreClipboard: settings.restoreClipboard && !keepInClipboard, dryRun: testFile != nil)
        if testFile == nil { learner.watch(pasted: text) }
        return false
    }

    // MARK: - 本文を含むログ

    /// テスト音声は test.log（合成した音声なので確認のため本文も残す）、デバッグモードは debug.log に書く
    /// （端末内だけ。app.log には本文を書かない）。
    private func writeContentLog(mode: Mode, raw: String, llm: String, text: String,
                                 units: [CorrectionDetector.Unit], refiner usedRefiner: LLMRefiner?) async {
        guard testFile != nil || settings.debugMode else { return }
        let dict = (engine as? SpeechAnalyzerEngine)?.lastDictation ?? ""
        // LLM が返した文を、安全策で捨てたものも含めてつないだもの（LLM を通さなかった文はそのまま）。
        var llmRaw = ""
        for u in units { llmRaw += await usedRefiner?.rawOutput(for: u.text) ?? u.text }
        if let f = testFile {
            AppLog.append("\(f.lastPathComponent)\traw=\(raw)\tpre=\(processedText)\tllm=\(llm)\tout=\(text)\tllmraw=\(llmRaw.debugDescription)\tdict=\(dict.debugDescription)\n", to: "test.log")
        } else {
            let f = ISO8601DateFormatter()
            f.timeZone = .current
            AppLog.append("\(f.string(from: Date()))\tmode=\(mode.rawValue)\trec=\(lastRecordingName ?? "")\t\(latency.lastSummary)\traw=\(raw.debugDescription)\tpre=\(processedText.debugDescription)\tllm=\(llm)\tout=\(text.debugDescription)\tllmraw=\(llmRaw.debugDescription)\tdict=\(dict.debugDescription)\n", to: "debug.log")
        }
    }
}
