import AppKit

/// 録音中の Delete：HUD に見えている最後の1文字を消す（押し続けると 0.45秒後から 0.06秒ごとに繰り返す）。
/// 消した文字は DeleteTracker が覚え、認識の文が書き換わっても同じところを消したままにする（停止時は AppDelegate+Finish）。
extension AppDelegate {
    /// Delete のホットキー。押した瞬間に1文字消し、押し続けたら繰り返す（キーの自動の繰り返しが届いても、繰り返し中は無視する）。
    func handleDeleteKey(_ phase: HotKeyManager.Phase) {
        if phase == .down, deleteRepeat == nil {
            deleteOne()
            deleteRepeat = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
                onMain {
                    guard let self, self.deleteRepeat != nil else { return }
                    self.deleteRepeat = Timer.scheduledTimer(withTimeInterval: 0.06, repeats: true) { [weak self] _ in
                        onMain { self?.deleteOne() }
                    }
                }
            }
        } else if phase == .up {
            stopDeleteRepeat()
        }
    }

    /// 見えている最後の1文字を消す。消すものが無ければ繰り返しを止める。
    func deleteOne() {
        guard case .recording = state else { stopDeleteRepeat(); return }
        if deletes.deleteLast() { showPreview() } else { stopDeleteRepeat() }
    }

    func stopDeleteRepeat() {
        deleteRepeat?.invalidate()
        deleteRepeat = nil
    }

    /// 認識の文（確定した部分＋途中経過）を、Delete で消した文字を除いて HUD に出す。
    func showPreview(finalized: [Character], volatile: [Character]) {
        deletes.update(finalized + volatile)
        previewSplit = finalized.count
        showPreview()
    }

    func showPreview() {
        hud.update(TranscriptUpdate(finalized: deletes.apply(0..<previewSplit),
                                    volatile: deletes.apply(previewSplit..<deletes.raw.count)))
    }
}
