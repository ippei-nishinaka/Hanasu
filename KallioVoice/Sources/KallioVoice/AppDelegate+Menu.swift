import ServiceManagement
import AppKit
import Carbon.HIToolbox

extension AppDelegate {
    // MARK: - メニュー

    /// メニューバーのアイコン。macOS のマイクの表示と見分けがつくよう、声の波形を使う。
    /// 待機中は波形、聞き取り中は赤い丸に白い波形、確定中は丸で囲んだ波形。
    /// 聞き取り中は色をそのまま描く（contentTintColor で赤くすると、暗いメニューバーの上で黒くつぶれた）。
    /// それ以外はテンプレート画像にして、メニューバーの明るさに合わせて色を変えてもらう。
    func updateIcon() {
        let image: NSImage?
        switch state {
        case .idle:
            image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "KallioVoice")
            image?.isTemplate = true
        case .recording:
            let config = NSImage.SymbolConfiguration(paletteColors: [.white, .systemRed])
            image = NSImage(systemSymbolName: "waveform.circle.fill", accessibilityDescription: "KallioVoice 聞き取り中")?
                .withSymbolConfiguration(config)
            image?.isTemplate = false
        case .finishing:
            image = NSImage(systemSymbolName: "waveform.circle", accessibilityDescription: "KallioVoice 確定中")
            image?.isTemplate = true
        }
        statusItem.button?.image = image
    }

    func rebuildMenu() {
        menu.removeAllItems()
        let mic = permissions.microphone, ax = permissions.accessibility
        let pasteLast = settings.pasteLastHotKey.map { "　貼り直し: \($0)" } ?? ""
        menu.addItem(withTitle: "通常: \(settings.normalHotKey)　メール: \(settings.emailHotKey)　チャット: \(settings.chatHotKey)\(pasteLast)（\(settings.activation == .toggle ? "トグル" : "ホールド")）",
                     action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "直近: \(latency.lastSummary)", action: nil, keyEquivalent: "")
        menu.addItem(historyMenuItem())
        if recordDir != nil {
            menu.addItem(withTitle: "● デバッグモード：音声と詳細なログを残しています", action: nil, keyEquivalent: "")
        }
        menu.addItem(inputDeviceMenuItem())
        if mic != .granted { menu.addItem(item("マイクを許可する…", #selector(openMic))) }
        if ax != .granted { menu.addItem(item("アクセシビリティを許可する…", #selector(openAX))) }
        if hotkeys.physical.needed && !hotkeys.physical.available {
            menu.addItem(item("入力監視を許可する（Caps Lock と右Command を見分ける）…", #selector(openListenEvent)))
        }
        if settings.screenTerms, settings.screenOCR, !ScreenOCR.permitted {
            menu.addItem(item("画面収録を許可する（画面の OCR）…", #selector(openScreenCapture)))
        }
        menu.addItem(.separator())
        menu.addItem(item("設定…", #selector(openSettingsWindow)))
        menu.addItem(item("設定ファイルを開く", #selector(openSettings)))
        menu.addItem(candidatesMenuItem())
        menu.addItem(item("辞書を開く", #selector(openDictionary)))
        menu.addItem(item("フィラーを開く", #selector(openFillers)))
        menu.addItem(item("設定を再読み込み", #selector(reloadSettings)))
        menu.addItem(item("設定フォルダを開く", #selector(openFolder)))
        menu.addItem(.separator())
        menu.addItem(item("終了", #selector(quit)))
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === self.menu { rebuildMenu() }
    }

    /// 「入力: 〇〇」と、デバイスを選ぶサブメニュー。
    func inputDeviceMenuItem() -> NSMenuItem {
        let setting = settings.inputDevice
        let current = AudioDevices.resolve(setting)
        let missing = !setting.isEmpty && AudioDevices.find(setting) == nil
        var title = "入力: \(current?.name ?? "なし")"
        if missing { title += "（「\(setting)」が見つからないため既定）" }
        let root = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let def = item("システムの既定（\(AudioDevices.defaultInput()?.name ?? "なし")）", #selector(selectInputDevice(_:)))
        def.representedObject = ""
        def.state = setting.isEmpty ? .on : .off
        sub.addItem(def)
        sub.addItem(.separator())
        for d in AudioDevices.inputDevices() {
            let i = item(d.name, #selector(selectInputDevice(_:)))
            i.representedObject = d.name
            i.state = !setting.isEmpty && !missing && d.id == current?.id ? .on : .off
            sub.addItem(i)
        }
        root.submenu = sub
        return root
    }

    @objc func selectInputDevice(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        switchMic(to: name)
    }

    /// マイクを切り替えて settings.json に書く。録音中なら、その場で新しいマイクにつなぎ直す。
    func switchMic(to name: String) {
        settings.inputDevice = name
        if let sink = currentSink, case .recording = state {
            audio.stop()
            do { try audio.start(into: sink, device: name) } catch { AppLog.write("マイクの切り替えに失敗: \(error)") }
            hud.setMic(AudioDevices.resolve(name)?.name ?? "なし")
        }
        settings.save()
        AppLog.write("入力デバイスを変更: \(name.isEmpty ? "システムの既定" : name)")
        rebuildMenu()
    }

    /// HUD のマイクのメニューが開いている間は Carbon のホットキー（Esc）が届かず、閉じた後に遅れて届く。
    /// そこで、録音中にメニューが開いている間だけ Esc キーの状態を 30ms ごとに見て、押されたらメニューを閉じてキャンセルする。
    func watchEscapeInMenus() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] note in
            nonisolated(unsafe) let menu = note.object as? NSMenu
            onMain {
                guard let self, let menu, menu !== self.menu, case .recording = self.state else { return }
                self.trackingMenu = menu
                self.menuEscTimer?.invalidate()
                let t = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in
                    onMain {
                        guard CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_Escape)) else { return }
                        self?.menuEscTimer?.invalidate()
                        self?.menuEscTimer = nil
                        self?.trackingMenu?.cancelTracking()
                        self?.cancel()
                    }
                }
                RunLoop.main.add(t, forMode: .common)  // メニューの操作中（eventTracking）も動かす
                self.menuEscTimer = t
            }
        }
        nc.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            onMain {
                self?.menuEscTimer?.invalidate()
                self?.menuEscTimer = nil
            }
        }
    }

    /// 開始・終了の音。macOS の音声入力と同じ音（CoreAudio に入っている begin_record / end_record）を使う。
    /// 見つからなければシステムの効果音にする。常に鳴らす（テスト音声のときは呼ばない）。
    func playSound(start: Bool) {
        let s = start ? startSound : stopSound
        s?.stop()
        s?.play()
    }

    @objc func openSettingsWindow() {
        settingsWindow.onSave = { [weak self] in self?.reloadSettings() }
        settingsWindow.onRecordingShortcut = { [weak self] on in
            guard let self else { return }
            if on { self.hotkeys.unregisterMain() }
            else { self.registerMainHotKeys() }
        }
        settingsWindow.show()
    }

    func item(_ title: String, _ sel: Selector) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        i.target = self
        return i
    }

    @objc func openMic() { permissions.openMicrophoneSettings() }
    @objc func openListenEvent() { hotkeys.physical.openSettings() }
    @objc func openAX() { permissions.promptAccessibility(); permissions.openAccessibilitySettings() }
    @objc func openScreenCapture() {
        Task { AppLog.write(await ScreenOCR.requestPermission()) }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
    @objc func openSettings() { NSWorkspace.shared.open(Settings.fileURL) }
    @objc func openDictionary() { NSWorkspace.shared.open(Settings.directory.appendingPathComponent("dictionary.json")) }
    @objc func openFillers() { NSWorkspace.shared.open(Settings.directory.appendingPathComponent("fillers.json")) }
    @objc func openFolder() { NSWorkspace.shared.open(Settings.directory) }
    @objc func reloadSettings() {
        settings = Settings.load()
        engine.setRecognizer(settings.recognizer)
        registerMainHotKeys()
        processor = PostProcessor.load()
        engine.setHints(processor.hints)
        configureLLM()
        applyLaunchAtLogin()
        applyDebugMode()
        AppLog.write("設定を再読み込み activation=\(settings.activation.rawValue)")
        rebuildMenu()
    }
    @objc func quit() { NSApp.terminate(nil) }

    /// 設定に合わせて、ログイン項目に登録する・外す。
    func applyLaunchAtLogin() {
        let app = SMAppService.mainApp
        do {
            if settings.launchAtLogin, app.status != .enabled {
                try app.register()
                AppLog.write("ログイン項目に登録した status=\(app.status.rawValue)")
            } else if !settings.launchAtLogin, app.status == .enabled {
                try app.unregister()
                AppLog.write("ログイン項目から外した")
            }
        } catch {
            AppLog.write("ログイン項目の設定に失敗: \(error)")
        }
    }
}
