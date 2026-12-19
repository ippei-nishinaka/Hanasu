import AppKit
import SwiftUI

@MainActor @Observable
final class HUDModel {
    enum Phase { case recording, finishing, composing, review, done }
    var phase: Phase = .recording
    /// モード（通常モードは空。メール返信モードだけ「メール返信」と出す）。
    var label = ""
    /// 使っているマイクの名前と、選べるマイクの一覧。
    var mic = ""
    var devices: [String] = []
    var finalized = ""
    var volatile = ""
    /// 状態の下に出す1行（メール返信の返信元、モデルの読み込み中、作れなかった理由など）。warning なら目立たせる。
    var note = ""
    var noteIsWarning = false
    /// カードの位置（パネルの中の座標、左上が原点）。カードの上だけクリックを受けるため。
    var cardRect = CGRect.zero
    var onSelectMic: ((String) -> Void)?
    var onOpenSettings: (() -> Void)?
}

/// 画面下部中央に出す半透明のフローティング表示。フォーカスは奪わない。
/// カードの上ではクリックを受け（マイクの切り替え、設定のアイコン）、透明な部分はクリックを素通りさせる。
@MainActor
final class OverlayHUD {
    let model = HUDModel()
    private let panel: NSPanel
    private var hideWork: DispatchWorkItem?
    private var mouseTimer: Timer?
    /// 横幅は当初（640）の1.5倍、文字は最大20行まで出す。
    static let size = NSSize(width: 1000, height: 540)

    /// クリックを最初の1回から受ける（非アクティブなパネルでもボタンが効くように）。
    private final class ClickThroughHostingView<V: View>: NSHostingView<V> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    init() {
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = ClickThroughHostingView(rootView: HUDView(model: model))
    }

    func show(label: String, mic: String, devices: [String]) {
        hideWork?.cancel()
        model.phase = .recording
        model.label = label
        model.mic = mic
        model.devices = devices
        model.finalized = ""
        model.volatile = ""
        model.note = ""
        model.noteIsWarning = false
        position()
        panel.orderFrontRegardless()
        startMouseTracking()
    }

    func setMic(_ name: String) { model.mic = name }

    func update(_ u: TranscriptUpdate) {
        model.finalized = u.finalized
        model.volatile = u.volatile
    }

    func showFinishing() { model.phase = .finishing }

    func setNote(_ text: String, warning: Bool = false) {
        model.note = text
        model.noteIsWarning = warning
    }

    /// メール返信：できた下書きを見せる。Enter で貼る・Esc でやめるまで閉じない。
    func showReview(_ text: String) {
        hideWork?.cancel()
        model.phase = .review
        model.finalized = text
        model.volatile = ""
    }

    /// メール返信モード：返信文を作っている間。途中の文を流す。
    func showComposing() {
        model.phase = .composing
        model.finalized = ""
        model.volatile = ""
    }
    func updateComposed(_ text: String) { model.volatile = text }

    func showDone(_ text: String, hideAfter seconds: Double) {
        model.phase = .done
        model.note = ""
        model.finalized = text
        model.volatile = ""
        hide(after: seconds)
    }

    func hide(after seconds: Double = 0) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.panel.orderOut(nil)
            self?.stopMouseTracking()
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func position() {
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let vf = screen?.visibleFrame else { return }
        panel.setFrameOrigin(NSPoint(x: vf.midX - Self.size.width / 2, y: vf.minY + 24))
    }

    /// マウスがカードの上にあるときだけクリックを受ける。
    private func startMouseTracking() {
        mouseTimer?.invalidate()
        mouseTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
            onMain { self?.updateMouse() }
        }
    }

    private func stopMouseTracking() {
        mouseTimer?.invalidate()
        mouseTimer = nil
        panel.ignoresMouseEvents = true
    }

    private func updateMouse() {
        let r = model.cardRect, f = panel.frame
        let card = NSRect(x: f.minX + r.minX, y: f.maxY - r.maxY, width: r.width, height: r.height)
        let inside = card.contains(NSEvent.mouseLocation)
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
    }
}

private struct HUDView: View {
    @Bindable var model: HUDModel

    var body: some View {
        VStack {
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Circle().fill(dotColor).frame(width: 8, height: 8)
                    Text(statusText).font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    if model.phase == .recording && !model.mic.isEmpty {
                        // メニューが開いている間の Esc は AppDelegate が見張る（Carbon のホットキーが届かないため）。
                        Menu {
                            ForEach(model.devices, id: \.self) { d in
                                Button { model.onSelectMic?(d) } label: {
                                    if d == model.mic { Label(d, systemImage: "checkmark") } else { Text(d) }
                                }
                            }
                        } label: {
                            Label(model.mic, systemImage: "mic").font(.caption)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("マイクを切り替える")
                    }
                    Button { model.onOpenSettings?() } label: {
                        Image(systemName: "gearshape").font(.system(size: 13))
                    }
                    .buttonStyle(.borderless)
                    .help("設定を開く")
                }
                if !model.note.isEmpty {
                    Text(model.note)
                        .font(.callout)
                        .foregroundStyle(model.noteIsWarning ? Color.orange : Color.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text(attributed)
                    .font(.system(size: 17))
                    .lineLimit(20)
                    // 下書きは頭から見せる（録音中・作成中は最新の行が見えるよう末尾を見せる）。
                    .truncationMode(model.phase == .review ? .tail : .head)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: 960)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.cardRect = $0 }
        }
        .frame(width: OverlayHUD.size.width, height: OverlayHUD.size.height)
    }

    private var attributed: AttributedString {
        if model.finalized.isEmpty && model.volatile.isEmpty {
            var a = AttributedString(model.phase == .recording ? "話してください…" : "")
            a.foregroundColor = .secondary
            return a
        }
        var done = AttributedString(model.finalized)
        done.foregroundColor = .primary
        var tentative = AttributedString(model.volatile)
        tentative.foregroundColor = .secondary
        return done + tentative
    }

    private var statusText: String {
        let mode = model.label.isEmpty ? "" : "\(model.label)・"
        switch model.phase {
        case .recording: return "\(mode)聞き取り中（Enterで確定・Escでキャンセル）"
        case .finishing: return "\(mode)確定中…"
        case .composing: return "\(mode)返信文を作成中…（Escでやめる）"
        case .review: return "\(mode)下書き（Enterで貼る・Escでやめる）"
        case .done: return model.label.isEmpty ? "完了" : model.label
        }
    }

    private var dotColor: Color {
        switch model.phase {
        case .recording: .red
        case .finishing, .composing: .orange
        case .review: .blue
        case .done: .green
        }
    }
}
