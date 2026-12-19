import AppKit

extension AppDelegate {
    // MARK: - 辞書の候補

    func collect(_ found: [Correction]) {
        let ask = candidates.add(found, dictionary: processor.dictionary)
        prompt.ask(ask)
        rebuildMenu()
    }

    func answer(_ c: Correction, _ answer: CorrectionPrompt.Answer) {
        switch answer {
        case .register:
            candidates.register(c)
            processor = PostProcessor.load()
            engine.setHints(processor.hints)
        case .never: candidates.ignore(c)
        case .notNow: break  // 候補として残す
        }
        rebuildMenu()
    }

    final class CorrectionBox: NSObject {
        let correction: Correction
        let answer: CorrectionPrompt.Answer?
        init(_ c: Correction, _ a: CorrectionPrompt.Answer?) { correction = c; answer = a }
    }

    @objc func candidateMenuAction(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? CorrectionBox else { return }
        if let a = box.answer { answer(box.correction, a) }
        else { candidates.remove(box.correction); rebuildMenu() }
    }

    func candidatesMenuItem() -> NSMenuItem {
        let list = candidates.pending
        let root = NSMenuItem(title: "辞書の候補（\(list.count)）", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        if list.isEmpty {
            sub.addItem(withTitle: "候補はありません", action: nil, keyEquivalent: "")
        }
        for p in list {
            let row = NSMenuItem(title: "\(p.from) → \(p.to)（\(p.count)回）", action: nil, keyEquivalent: "")
            let actions = NSMenu()
            for (title, a) in [("辞書に登録", CorrectionPrompt.Answer.register), ("今後聞かない", .never)] {
                let i = item(title, #selector(candidateMenuAction(_:)))
                i.representedObject = CorrectionBox(p.correction, a)
                actions.addItem(i)
            }
            let discard = item("候補から消す", #selector(candidateMenuAction(_:)))
            discard.representedObject = CorrectionBox(p.correction, nil)
            actions.addItem(discard)
            row.submenu = actions
            sub.addItem(row)
        }
        root.submenu = sub
        return root
    }
}
