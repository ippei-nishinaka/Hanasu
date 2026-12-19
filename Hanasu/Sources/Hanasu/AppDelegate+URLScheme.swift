import AppKit

/// URL スキーム（hanasu://…）。BetterTouchTool などから呼ぶものと、開発用のもの。
/// 旧名の kikitori://…・kalliovoice://… も同じように受け付ける（Issue #7 で改名。登録済みの呼び出しをすぐ直さなくてよいように）。
extension AppDelegate {
    static let urlSchemes: Set<String> = ["hanasu", "kikitori", "kalliovoice"]

    /// hanasu://toggle | start | stop | cancel（?mode=email|chat）、history（?paste=1&n=1）。BetterTouchTool などから呼べる。
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where Self.urlSchemes.contains(url.scheme ?? "") {
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            // mode=email|chat（以前の kind=chat も、メールのつもりで来たものをチャットにする）。
            let modeName = comps?.queryItems?.first { $0.name == "mode" }?.value
            let kindChat = comps?.queryItems?.first { $0.name == "kind" }?.value == "chat"
            let mode: Mode = modeName == "chat" || (modeName == "email" && kindChat) ? .chat : modeName == "email" ? .email : .normal
            switch url.host {
            case "start": start(mode)
            case "stop": stop()
            case "cancel": cancel()
            case "history":
                // 履歴（貼った文）の n 番目（1 が最新、既定 1）を、paste=1 ならカーソルの位置に貼り、それ以外はクリップボードに入れるだけ。
                let n = Int(comps?.queryItems?.first(where: { $0.name == "n" })?.value ?? "") ?? 1
                pasteFromHistory(n - 1, paste: comps?.queryItems?.first(where: { $0.name == "paste" })?.value == "1")
            case "review":
                // 開発用：メール返信の下書きに答える（ok=1 で貼る、それ以外はやめる）。
                finishReview(comps?.queryItems?.first(where: { $0.name == "ok" })?.value == "1")
            case "requestscreen":
                // 画面収録の許可を求める（ダイアログが出ないときの確認用）。結果を app.log に書く。
                Task { AppLog.write(await ScreenOCR.requestPermission()) }
            case "recordtests":
                // 開発用：on=1 のあいだ、マイクの録音を recordings/ に音声ファイルとして残す（本人の声でテスト音声を作るため）。
                if comps?.queryItems?.first(where: { $0.name == "on" })?.value == "1" {
                    let dir = Settings.directory.appendingPathComponent("recordings", isDirectory: true)
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    recordDir = dir
                    AppLog.write("録音をファイルに残す: オン")
                } else {
                    recordDir = nil
                    AppLog.write("録音をファイルに残す: オフ")
                }
                rebuildMenu()
            case "settings":
                // pane=general|recognition|model|email|dictionary|advanced：最初に開く項目（開発用）
                settingsWindow.initialPane = comps?.queryItems?.first(where: { $0.name == "pane" })?.value
                openSettingsWindow()
            case "setasr":
                // 開発用：認識の方式を一時的に切り替える（settings.json には書かない）。
                if let v = comps?.queryItems?.first(where: { $0.name == "v" })?.value, let r = Recognizer(rawValue: v) {
                    engine.setRecognizer(r)
                    AppLog.write("認識の方式を \(r.rawValue) にした（一時的）")
                }
            case "screenprobe":
                // waitfor=bundle ID：そのアプリが前面に来るまで最大90秒待ってから測る。
                if let wait = comps?.queryItems?.first(where: { $0.name == "waitfor" })?.value {
                    var rest = comps!
                    rest.queryItems = comps?.queryItems?.filter { $0.name != "waitfor" }
                    Task {
                        let until = ContinuousClock.now + .seconds(90)
                        while NSWorkspace.shared.frontmostApplication?.bundleIdentifier != wait, ContinuousClock.now < until {
                            try? await Task.sleep(for: .milliseconds(300))
                        }
                        try? await Task.sleep(for: .seconds(1))
                        AppLog.write("前面 \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?") で測る")
                        if let u = rest.url { self.application(NSApp, open: [u]) }
                    }
                    return
                }
                // 開発用：今の画面をどのアプリからどれだけ読めるかを app.log に書く（件数だけ）。
                let scope = settings.screenTermsScope
                let every = comps?.queryItems?.first { $0.name == "every" }?.value == "1"
                Task.detached {
                    var limits = ScreenTerms.Limits()
                    if every { limits.timeBudget = .seconds(5) }
                    let r = ScreenTerms.capture(scope: scope, limits: limits, everyApp: every)
                    AppLog.write("画面の読み取り \(r.summary)")
                    for a in r.apps { AppLog.write("  \(a.line)"); AppLog.write("    \(a.roleLine)") }
                    let ax = Set(r.terms.map { $0.text })
                    let owners = ScreenTerms.windowOwners()
                    for ja in [false, true] {
                        let o = await ScreenOCR.capture(japanese: ja)
                        AppLog.write("  \(ja ? "[日本語＋英語] " : "")\(o.summary)、うちアクセシビリティに無い語 \(o.terms.filter { !ax.contains($0.text) }.count)")
                        // 窓ごと（行の中心の下にある、いちばん手前の窓）に、OCR の語を数える（件数だけ）。
                        var byApp: [String: [String]] = [:]
                        for line in o.items {
                            let owner = owners.first { $0.0.contains(line.center) }?.1 ?? "（窓の外）"
                            byApp[owner, default: []].append(line.text)
                        }
                        for (app, lines) in byApp.sorted(by: { $0.key < $1.key }) {
                            let terms = TermExtractor.extract(lines.joined(separator: "\n"))
                            let structured = terms.filter { $0.kind != .word }
                            AppLog.write("    OCR \(app) \(lines.count)行 語\(structured.count)（英単語\(terms.count - structured.count)） アクセシビリティに無い \(structured.filter { !ax.contains($0.text) }.count) アクセシビリティと一致 \(Set(structured.map(\.text)).intersection(ax).count)")
                        }
                    }
                }
            case "testfile":
                // 開発用：マイクの代わりに音声ファイルを流し、終わったら自動で停止する。
                guard let path = comps?.queryItems?.first(where: { $0.name == "path" })?.value else { return }
                // screen=テキストファイル：画面の代わりにこのファイルから語を拾う（照合を再現よく試すため）。
                let screen = comps?.queryItems?.first(where: { $0.name == "screen" })?.value
                // reply=テキストファイル：メール返信モードの返信元のメールとして使う（選択の代わり）。
                let reply = comps?.queryItems?.first(where: { $0.name == "reply" })?.value
                    .flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }
                start(mode, testFile: URL(fileURLWithPath: path), testScreen: screen.map { URL(fileURLWithPath: $0) },
                      testReply: reply)
                // review=1：テスト音声でも下書きを見せて、hanasu://review?ok=1|0 を待つ。
                testReview = comps?.queryItems?.first(where: { $0.name == "review" })?.value == "1"
                // del=秒:回数,…：録音を始めてからその秒数で、Delete をその回数押したことにする（例 del=3.5:4）。
                let dels = (comps?.queryItems?.first(where: { $0.name == "del" })?.value ?? "").split(separator: ",").compactMap { item -> (Double, Int)? in
                    let p = item.split(separator: ":")
                    guard p.count == 2, let t = Double(p[0]), let n = Int(p[1]) else { return nil }
                    return (t, n)
                }
                for (t, n) in dels {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(Int(t * 1000)))
                        for _ in 0..<n { deleteOne() }
                    }
                }
            default: state == .idle ? start(mode) : stop()
            }
        }
    }
}
