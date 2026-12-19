import AppKit
import ApplicationServices

/// 録音開始時に、画面にある英字語（ファイル名・識別子・英単語）をアクセシビリティ API で拾う。
/// 録音1回分だけの語彙として PhoneticMatcher に渡す。画面の文字はどこにも書き出さない（件数だけ app.log に書く）。
///
/// 既定では、すべてのディスプレイの見えている窓を読む：
/// 1. CGWindowList で画面上の窓を前から順に並べ、手前の窓に隠れていない割合を見積もる（画面収録の許可は要らない）。
/// 2. 見えている窓を、アプリの AX の窓と位置・大きさで突き合わせ、アプリごとに並列で木をたどる。
/// 3. 前面アプリのフォーカス中の要素（編集中の文書）は、見えている範囲を必ず読む。
/// パスワード管理アプリは読まない。パスワード欄（AXSecureTextField）も読まない。
///
/// アクセシビリティでテキストを出さないアプリでは 0 件になる。OCR（Vision、画面収録の許可が必要）は未実装。
enum ScreenTerms {
    enum Scope: String, Codable, Sendable {
        case all    // すべてのディスプレイの見えている窓
        case front  // 前面アプリのフォーカス中の窓だけ
    }

    /// アプリごとの読み取り結果（件数だけ。文字は持たない）。
    struct AppStat: Sendable {
        var app: String
        var windows: Int       // 読んだ窓の数
        var unmatched: Int     // 画面に見えているが AX の窓と突き合わせられなかった数
        var elements: Int
        var characters: Int
        var terms: Int
        var elapsedMs: Int
        var hitLimit: Bool     // 要素数か時間の上限で打ち切った
        /// 要素の種類ごとの数と文字数（調査用。文字そのものは持たない）。
        var roles: [String: (count: Int, chars: Int)] = [:]
        var roleLine: String {
            roles.sorted { $0.value.count > $1.value.count }.prefix(12)
                .map { "\($0.key.replacingOccurrences(of: "AX", with: ""))=\($0.value.count)/\($0.value.chars)" }.joined(separator: " ")
        }
        var line: String {
            "\(app) 窓\(windows)\(unmatched > 0 ? "（未対応\(unmatched)）" : "") 要素\(elements) \(characters)文字 語\(terms) \(elapsedMs)ms\(hitLimit ? " 上限" : "")"
        }
    }

    struct Result: Sendable {
        var terms: [PhoneticMatcher.Term]
        var app: String
        var elements: Int
        var characters: Int
        var elapsedMs: Int
        var apps: [AppStat] = []
        /// 画面のテキスト（日本語の言葉を抜き出すため。録音1回だけ使い、保存もログへの書き出しもしない）。
        var text = ""
        var summary: String {
            "画面の語 \(terms.count)件（\(app)、アプリ \(apps.count)、要素 \(elements)、\(characters)文字、\(elapsedMs)ms）"
        }
    }

    struct Limits: Sendable {
        var maxElementsPerWindow = 2500
        var maxCharactersPerApp = 150_000
        var maxCharactersPerElement = 20_000
        var maxTerms = 1500
        var timeBudget = Duration.milliseconds(300)
        /// 1回の AX 呼び出しで待つ上限（反応しないアプリで止まらないため）。
        var messagingTimeout: Float = 0.05
        /// 窓のうち、手前の窓に隠れずに見えている割合がこれ未満なら読まない。
        var minVisibleFraction = 0.08
        /// 1つの要素から読む子の数の上限。
        var maxChildrenPerElement = 150
        /// たどる木の深さの上限。
        var maxDepth = 40
    }

    /// 読まないアプリ（パスワードや秘密の情報を表示するもの）。
    static let excludedBundleIDs: Set<String> = [
        "com.apple.Passwords", "com.apple.keychainaccess", "com.apple.systempreferences",
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
        "com.lastpass.LastPass", "com.dashlane.dashlanephonefinal", "org.keepassxc.keepassxc",
    ]

    /// AX の呼び出しは同期で遅いことがあるので、メインスレッド以外から呼ぶこと。
    /// everyApp：見えているかに関係なく、起動中のすべてのアプリの窓を読む（どのアプリが読めるかの調査用）。
    static func capture(scope: Scope = .all, limits: Limits = Limits(), everyApp: Bool = false) -> Result {
        let start = ContinuousClock.now
        let deadline = start + limits.timeBudget
        let front = NSWorkspace.shared.frontmostApplication
        let frontName = front.map(name) ?? "?"

        var targets: [Target] = []
        if scope == .all {
            targets = visibleWindowsByApp(limits: limits)
        }
        if everyApp {
            targets = NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
                    && !excludedBundleIDs.contains($0.bundleIdentifier ?? "") }
                .map { Target(pid: $0.processIdentifier, name: name($0), frames: [], isFront: false, everyWindow: true) }
        }
        // 前面アプリは必ず入れる（窓の一覧に出ない場合や、front のとき）。
        if let front, !excludedBundleIDs.contains(front.bundleIdentifier ?? ""),
           !targets.contains(where: { $0.pid == front.processIdentifier }) {
            targets.insert(Target(pid: front.processIdentifier, name: frontName, frames: [], isFront: true), at: 0)
        }
        for i in targets.indices where targets[i].pid == front?.processIdentifier { targets[i].isFront = true }

        let box = Collected(count: targets.count)
        let fixedTargets = targets
        DispatchQueue.concurrentPerform(iterations: fixedTargets.count) { i in
            let (text, stat) = read(fixedTargets[i], limits: limits, deadline: deadline)
            box.set(i, text, stat)
        }
        let (texts, stats) = box.values
        var apps: [AppStat] = []
        for (text, var stat) in zip(texts, stats) {
            stat.terms = TermExtractor.extract(text, maxTerms: limits.maxTerms).count
            apps.append(stat)
        }
        let joined = texts.joined(separator: "\n")
        let terms = TermExtractor.extract(joined, maxTerms: limits.maxTerms)
        let ms = Int((ContinuousClock.now - start) / .milliseconds(1))
        return Result(terms: terms, app: scope == .all ? "全ディスプレイ、前面 \(frontName)" : frontName,
                      elements: apps.map(\.elements).reduce(0, +), characters: apps.map(\.characters).reduce(0, +),
                      elapsedMs: ms, apps: apps, text: joined)
    }

    // MARK: - 見えている窓

    private struct Target: Sendable {
        var pid: pid_t
        var name: String
        /// 読む窓の位置と大きさ（CG の座標。左上が原点）。空なら前面アプリのフォーカス中の窓を読む。
        var frames: [CGRect]
        var isFront: Bool
        var everyWindow = false
    }

    private static func name(_ app: NSRunningApplication) -> String {
        app.bundleIdentifier ?? app.localizedName ?? "pid\(app.processIdentifier)"
    }

    /// 画面上の窓を前から順に見て、手前の窓に隠れていない割合が十分あるものを、アプリごとにまとめる。
    private static func visibleWindowsByApp(limits: Limits) -> [Target] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        let me = ProcessInfo.processInfo.processIdentifier
        var covering: [CGRect] = []  // ここまでに見た（手前の）窓
        var byPid: [pid_t: Target] = [:]
        var order: [pid_t] = []
        for w in list {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: b),
                  rect.width >= 120, rect.height >= 60 else { continue }
            let alpha = w[kCGWindowAlpha as String] as? Double ?? 1
            defer { if alpha > 0.5 { covering.append(rect) } }
            guard pid != me, alpha > 0.5, visibleFraction(rect, under: covering) >= limits.minVisibleFraction,
                  let app = NSRunningApplication(processIdentifier: pid),
                  !excludedBundleIDs.contains(app.bundleIdentifier ?? "") else { continue }
            if byPid[pid] == nil {
                byPid[pid] = Target(pid: pid, name: name(app), frames: [], isFront: false)
                order.append(pid)
            }
            byPid[pid]!.frames.append(rect)
        }
        return order.compactMap { byPid[$0] }
    }

    /// 窓のうち、手前の窓のどれにも覆われていない割合（格子状に点を置いて数える）。
    private static func visibleFraction(_ r: CGRect, under covering: [CGRect]) -> Double {
        let overlapping = covering.filter { $0.intersects(r) }
        // ディスプレイの外にはみ出した部分は見えていないものとして数える。
        let screens = displayBounds()
        let n = 16
        var visible = 0
        for i in 0..<n {
            for j in 0..<n {
                let p = CGPoint(x: r.minX + (Double(i) + 0.5) * r.width / Double(n),
                                y: r.minY + (Double(j) + 0.5) * r.height / Double(n))
                if screens.contains(where: { $0.contains(p) }), !overlapping.contains(where: { $0.contains(p) }) { visible += 1 }
            }
        }
        return Double(visible) / Double(n * n)
    }

    /// 接続中のディスプレイの範囲（CG の全体座標）。
    private static func displayBounds() -> [CGRect] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var n: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &n) == .success else { return [] }
        return ids.prefix(Int(n)).map(CGDisplayBounds)
    }

    // MARK: - 読み取り

    private static func read(_ t: Target, limits: Limits, deadline: ContinuousClock.Instant) -> (String, AppStat) {
        let start = ContinuousClock.now
        let axApp = AXUIElementCreateApplication(t.pid)
        AXUIElementSetMessagingTimeout(axApp, limits.messagingTimeout)
        var texts: [String] = []
        var chars = 0
        var visited = 0
        var hitLimit = false
        var roles: [String: (count: Int, chars: Int)] = [:]
        func add(_ s: String) {
            guard !s.isEmpty, chars < limits.maxCharactersPerApp else { return }
            let piece = String(s.prefix(min(limits.maxCharactersPerElement, limits.maxCharactersPerApp - chars)))
            texts.append(piece)
            chars += piece.count
        }

        // 前面アプリのフォーカス中の要素（編集中の文書）。見えている範囲だけを取れるなら取る。
        if t.isFront, let focused: AXUIElement = attr(axApp, kAXFocusedUIElementAttribute),
           (attr(focused, kAXRoleAttribute) ?? "") != "AXSecureTextField" {
            add(visibleText(focused) ?? "")
            if let sel: String = attr(focused, kAXSelectedTextAttribute) { add(sel) }
        }

        // 読む窓：見えている窓と位置・大きさが合う AX の窓。前面アプリで一覧が空なら、フォーカス中の窓。
        var windows: [AXUIElement] = []
        var unmatched = 0
        let axWindows: [AXUIElement] = attr(axApp, kAXWindowsAttribute) ?? []
        let axFrames = axWindows.map(frame)
        for f in t.frames {
            if let i = axFrames.firstIndex(where: { $0.map { close($0, f) } ?? false }) {
                if !windows.contains(where: { CFEqual($0, axWindows[i]) }) { windows.append(axWindows[i]) }
            } else {
                unmatched += 1
            }
        }
        if t.everyWindow { windows = axWindows }
        if windows.isEmpty, t.frames.isEmpty || unmatched > 0,
           let w: AXUIElement = attr(axApp, kAXFocusedWindowAttribute) ?? attr(axApp, kAXMainWindowAttribute) {
            windows.append(w)
        }

        for window in windows {
            var stack: [(AXUIElement, Int)] = [(window, 0)]
            var n = 0
            while let (el, depth) = stack.popLast() {
                if n >= limits.maxElementsPerWindow || chars >= limits.maxCharactersPerApp || ContinuousClock.now > deadline {
                    hitLimit = true; break
                }
                n += 1
                let role: String = attr(el, kAXRoleAttribute) ?? ""
                if role == "AXSecureTextField" { continue }
                let before = chars
                defer { roles[role, default: (0, 0)].count += 1; roles[role, default: (0, 0)].chars += chars - before }
                if role == kAXTextAreaRole as String {
                    add(visibleText(el) ?? "")
                } else {
                    for key in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] {
                        if let s: String = attr(el, key) { add(s) }
                    }
                }
                // 見えている子だけをたどる（長い一覧や表の、画面外の行を読まないため）。
                let children: [AXUIElement] = attr(el, kAXVisibleChildrenAttribute) ?? attr(el, kAXChildrenAttribute) ?? []
                // 1つの親の子は上限まで（Outlook の予定表のように、小さな欄が数千並ぶ所で使い切らないため）。
                // 深さにも上限をつける（Outlook は欄の中に欄が延々と入れ子になっている）。
                if depth < limits.maxDepth {
                    stack.append(contentsOf: children.prefix(limits.maxChildrenPerElement).reversed().map { ($0, depth + 1) })
                }
            }
            visited += n
        }
        let ms = Int((ContinuousClock.now - start) / .milliseconds(1))
        let stat = AppStat(app: t.name, windows: windows.count, unmatched: windows.isEmpty ? unmatched : 0,
                           elements: visited, characters: chars, terms: 0, elapsedMs: ms, hitLimit: hitLimit, roles: roles)
        return (texts.joined(separator: "\n"), stat)
    }

    private static func frame(_ w: AXUIElement) -> CGRect? {
        guard let p: AXValue = attr(w, kAXPositionAttribute), let s: AXValue = attr(w, kAXSizeAttribute) else { return nil }
        var pt = CGPoint.zero, sz = CGSize.zero
        guard AXValueGetValue(p, .cgPoint, &pt), AXValueGetValue(s, .cgSize, &sz) else { return nil }
        return CGRect(origin: pt, size: sz)
    }

    private static func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 4 && abs(a.minY - b.minY) <= 4 && abs(a.width - b.width) <= 4 && abs(a.height - b.height) <= 4
    }

    /// テキスト欄の、画面に見えている範囲の文字列。取れなければ値の全体（上限つき）。
    private static func visibleText(_ el: AXUIElement) -> String? {
        if let rangeValue: AXValue = attr(el, kAXVisibleCharacterRangeAttribute) {
            var out: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(el, kAXStringForRangeParameterizedAttribute as CFString,
                                                          rangeValue, &out) == .success, let s = out as? String {
                return s
            }
        }
        return attr(el, kAXValueAttribute)
    }

    private static func attr<T>(_ el: AXUIElement, _ name: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success, let v else { return nil }
        if T.self == AXUIElement.self {
            guard CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
            return (v as! T)
        }
        if T.self == AXValue.self {
            guard CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
            return (v as! T)
        }
        return v as? T
    }

    /// 並列に読んだ結果を、順番どおりに集める。
    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var texts: [String]
        private var stats: [AppStat?]
        init(count: Int) {
            texts = Array(repeating: "", count: count)
            stats = Array(repeating: nil, count: count)
        }
        func set(_ i: Int, _ text: String, _ stat: AppStat) { lock.withLock { texts[i] = text; stats[i] = stat } }
        var values: ([String], [AppStat]) { lock.withLock { (texts, stats.compactMap { $0 }) } }
    }
}

extension ScreenTerms {
    /// 画面上の窓（前から順）の位置と持ち主。調査用に、OCR で読んだ行がどの窓の上かを調べる。
    static func windowOwners() -> [(CGRect, String)] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        return list.compactMap { w in
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: b) else { return nil }
            let app = NSRunningApplication(processIdentifier: pid)
            return (rect, app?.bundleIdentifier ?? app?.localizedName ?? "pid\(pid)")
        }
    }
}
