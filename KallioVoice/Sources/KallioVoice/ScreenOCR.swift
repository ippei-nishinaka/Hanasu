import AppKit
import ScreenCaptureKit
import Vision

/// アクセシビリティで取れない文字（PowerPoint・Excel・OneNote の本文、画像の中の文字など）を補うため、
/// すべてのディスプレイを撮って Vision で英字を読む。端末内だけで処理し、画像も文字も保存しない（件数だけ app.log に書く）。
///
/// - 画面収録の許可が要る（無ければ何もしない）。
/// - パスワード管理アプリなど ScreenTerms.excludedBundleIDs のアプリと KallioVoice 自身は、撮る段階で除く。
/// - 等倍（scale 1）のディスプレイを2倍で撮っても、画面の画素を引き伸ばすだけで読める語は増えなかった（CLAUDE.md の開発メモ）。
/// - 拾うのは英字語だけなので、Vision は英語・精度重視（accurate）で読む。日本語も読ませると約3倍遅い（1画面 約800ms）。
///   速さ重視（fast）は小さい文字を読めなかった。
/// - 読み違いが混ざるので、ファイル名・識別子・3文字以上の略語だけを使い、ただの英単語は使わない。
enum ScreenOCR {
    struct Result: Sendable {
        var terms: [PhoneticMatcher.Term]
        var displays: Int
        var lines: Int
        var characters: Int
        var elapsedMs: Int
        var error: String?
        var items: [Line] = []
        var summary: String {
            if let error { return "OCR なし（\(error)）" }
            return "OCR \(terms.count)語（画面 \(displays)、\(lines)行、\(characters)文字、\(elapsedMs)ms）"
        }
    }

    static var permitted: Bool { CGPreflightScreenCaptureAccess() }

    /// 画面収録の許可を求める。CGRequestScreenCaptureAccess はダイアログを1回しか出さないことがあるので、
    /// ScreenCaptureKit にも実際に問い合わせて、システム設定の一覧に KallioVoice が載るようにする。
    static func requestPermission() async -> String {
        let before = CGPreflightScreenCaptureAccess()
        let asked = CGRequestScreenCaptureAccess()
        var sc = "ok"
        do { _ = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) }
        catch { sc = "\(error)" }
        return "画面収録の許可 前=\(before) 要求=\(asked) SCShareableContent=\(sc) 後=\(CGPreflightScreenCaptureAccess())"
    }

    /// 読んだ1行と、その中心の位置（CG の全体座標）。調査用にどの窓の上の文字かを数えるため。メモリの中だけで使う。
    struct Line: Sendable {
        var text: String
        var center: CGPoint
    }

    /// japanese：日本語も一緒に読む（約3倍遅い。比較の調査用）。
    static func capture(minConfidence: Float = 0.5, japanese: Bool = false) async -> Result {
        let start = ContinuousClock.now
        func ms() -> Int { Int((ContinuousClock.now - start) / .milliseconds(1)) }
        guard permitted else {
            return Result(terms: [], displays: 0, lines: 0, characters: 0, elapsedMs: 0, error: "画面収録が未許可")
        }
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            return Result(terms: [], displays: 0, lines: 0, characters: 0, elapsedMs: ms(), error: "\(error)")
        }
        let me = ProcessInfo.processInfo.processIdentifier
        let excluded = content.applications.filter {
            ScreenTerms.excludedBundleIDs.contains($0.bundleIdentifier) || $0.processID == me
        }

        // ディスプレイごとに並列で撮って読む。
        let pages = await withTaskGroup(of: [Line]?.self) { group in
            for display in content.displays {
                let box = FilterBox(SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: []))
                let frame = display.frame
                group.addTask {
                    let filter = box.filter
                    let config = SCStreamConfiguration()
                    let scale = CGFloat(filter.pointPixelScale)
                    config.width = Int(filter.contentRect.width * scale)
                    config.height = Int(filter.contentRect.height * scale)
                    config.showsCursor = false
                    guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    else { return nil }
                    return await recognize(image, frame: frame, minConfidence: minConfidence, japanese: japanese)
                }
            }
            var all: [[Line]] = []
            for await p in group { if let p { all.append(p) } }
            return all
        }
        let lines = pages.flatMap { $0 }
        let text = lines.map(\.text).joined(separator: "\n")
        let terms = TermExtractor.extract(text).filter { t in
            switch t.kind {
            case .file, .identifier: true
            case .acronym: t.text.count >= 3
            case .word: false
            }
        }
        return Result(terms: terms, displays: pages.count, lines: lines.count, characters: text.count,
                      elapsedMs: ms(), error: pages.isEmpty ? "撮影に失敗" : nil, items: lines)
    }

    /// SCContentFilter は Sendable でないので、ディスプレイごとのタスクに渡すために包む（作った後は読むだけ）。
    private final class FilterBox: @unchecked Sendable {
        let filter: SCContentFilter
        init(_ f: SCContentFilter) { filter = f }
    }

    private static func recognize(_ image: CGImage, frame: CGRect, minConfidence: Float, japanese: Bool) async -> [Line] {
        var req = RecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.recognitionLanguages = (japanese ? ["ja-JP", "en-US"] : ["en-US"]).map { Locale.Language(identifier: $0) }
        // 識別子やファイル名を英単語に「直されない」ように、言語による補正は切る。
        req.usesLanguageCorrection = false
        guard let obs = try? await req.perform(on: image) else { return [] }
        return obs.compactMap { o in
            guard let c = o.topCandidates(1).first, c.confidence >= minConfidence else { return nil }
            // 正規化座標（左下が原点）を、ディスプレイの全体座標（左上が原点）に直す。
            let b = o.boundingBox.cgRect
            let center = CGPoint(x: frame.minX + b.midX * frame.width, y: frame.minY + (1 - b.midY) * frame.height)
            return Line(text: c.string, center: center)
        }
    }
}
