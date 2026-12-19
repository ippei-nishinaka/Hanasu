import AppKit

/// 貼った文の履歴（Issue #3）。入力欄にカーソルが無いまま話して貼り付けが空振りしたとき、
/// 入力欄をクリックしてから、メニューの「最近の入力」か「直前の入力を貼り直す」ショートカットで貼り直す。
/// 履歴はメモリの中だけ（InputHistory）。app.log には文字数と何番目かだけを書く。
extension AppDelegate {
    func registerMainHotKeys() {
        hotkeys.registerMain(normal: settings.normalHotKey, email: settings.emailHotKey, chat: settings.chatHotKey,
                             pasteLast: settings.pasteLastHotKey)
    }

    /// メニューバーの「最近の入力」。選ぶとカーソルの位置に貼る（クリップボードにも残す）。
    func historyMenuItem() -> NSMenuItem {
        let root = NSMenuItem(title: "最近の入力", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        if history.entries.isEmpty {
            sub.addItem(withTitle: "（まだありません）", action: nil, keyEquivalent: "")
        } else {
            sub.addItem(withTitle: "選ぶとカーソルの位置に貼ります（クリップボードにも入ります）", action: nil, keyEquivalent: "")
            let f = DateFormatter()
            f.dateFormat = "HH:mm"
            let idle = state == .idle
            for (i, e) in history.entries.enumerated() {
                let it = NSMenuItem(title: "\(f.string(from: e.date))　\(InputHistory.title(e.text))",
                                    action: idle ? #selector(selectHistory(_:)) : nil, keyEquivalent: "")
                it.target = self
                it.tag = i
                it.toolTip = e.text
                sub.addItem(it)
            }
            sub.addItem(.separator())
            sub.addItem(item("履歴を消す", #selector(clearHistory)))
        }
        root.submenu = sub
        return root
    }

    @objc func selectHistory(_ sender: NSMenuItem) {
        // メニューが閉じて、前面のアプリの入力欄にキーが届くようになってから貼る。
        let index = sender.tag
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            pasteFromHistory(index, paste: true)
        }
    }

    @objc func clearHistory() {
        history.clear()
        AppLog.write("履歴を消した")
        rebuildMenu()
    }

    /// 履歴の index 番目（0 が最新）を貼る。paste が false ならクリップボードに入れるだけ。
    /// 録音中・確定中は何もしない。パスワード欄には貼らず、クリップボードに入れるだけにする（通常の貼り付けと同じ）。
    /// 貼り直すのは貼り付けが空振りしたときなので、クリップボードは元に戻さない（⌘V でもう一度貼れるように）。
    func pasteFromHistory(_ index: Int, paste: Bool) {
        guard state == .idle else { return }
        guard history.entries.indices.contains(index) else {
            AppLog.write("履歴に \(index + 1)番目が無い（\(history.entries.count)件）")
            return
        }
        let text = history.entries[index].text
        if !paste {
            paster.copyOnly(text)
            AppLog.write("履歴の \(index + 1)番目をクリップボードに入れた（\(text.count)文字）")
        } else if PasteHelper.focusIsSecure() {
            paster.copyOnly(text)
            AppLog.write("パスワード欄なので履歴を貼らない（クリップボードに入れた）")
            hud.showDone("パスワード欄なので貼りませんでした（クリップボードに入っています）", hideAfter: 2)
        } else {
            paster.paste(text, restoreClipboard: false)
            learner.watch(pasted: text)
            AppLog.write("履歴の \(index + 1)番目を貼った（\(text.count)文字、\(history.entries.count)件中）")
        }
    }
}
