import AppKit
import SwiftUI

/// 「辞書登録しますか？」の小さなパネル。フォーカスは奪わず、ボタンだけ押せる。
/// 答えなければ一定時間で消え、候補はメニューバーに残る。
@MainActor
final class CorrectionPrompt {
    enum Answer { case register, notNow, never }

    private let panel: NSPanel
    private var queue: [Correction] = []
    private var showing: Correction?
    private var hideTask: Task<Void, Never>?
    private let timeout: Duration = .seconds(15)
    private static let size = NSSize(width: 440, height: 96)

    var onAnswer: ((Correction, Answer) -> Void)?

    init() {
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    func ask(_ corrections: [Correction]) {
        queue.append(contentsOf: corrections.filter { $0 != showing && !queue.contains($0) })
        if showing == nil { showNext() }
    }

    private func showNext() {
        hideTask?.cancel()
        guard !queue.isEmpty else { showing = nil; panel.orderOut(nil); return }
        let c = queue.removeFirst()
        showing = c
        panel.contentView = NSHostingView(rootView: PromptView(correction: c) { [weak self] answer in
            self?.answer(answer)
        })
        position()
        panel.orderFrontRegardless()
        hideTask = Task { [weak self, timeout] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            self?.showNext()  // 答えなかったものは候補として残る
        }
    }

    private func answer(_ a: Answer) {
        guard let c = showing else { return }
        onAnswer?(c, a)
        showNext()
    }

    private func position() {
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let vf = screen?.visibleFrame else { return }
        panel.setFrameOrigin(NSPoint(x: vf.midX - Self.size.width / 2, y: vf.minY + 24))
    }
}

private struct PromptView: View {
    let correction: Correction
    let onAnswer: (CorrectionPrompt.Answer) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "character.book.closed")
                Text("辞書に登録しますか？").font(.headline)
            }
            HStack(spacing: 6) {
                Text(correction.from).foregroundStyle(.secondary)
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                Text(correction.to).bold()
                Spacer()
                Button("今後聞かない") { onAnswer(.never) }
                Button("あとで") { onAnswer(.notNow) }
                Button("登録") { onAnswer(.register) }.keyboardShortcut(.defaultAction)
            }
            .lineLimit(1)
        }
        .padding(14)
        .frame(width: 440, height: 96)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
}
