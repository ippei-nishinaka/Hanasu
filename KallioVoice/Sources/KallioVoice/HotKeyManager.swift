import AppKit
import Carbon.HIToolbox
import Foundation

/// グローバルホットキー。
/// - 通常のキー（例: option+space）は Carbon の RegisterEventHotKey で登録する。
/// - 修飾キー単体（例: 右Command）は flagsChanged を監視する（アクセシビリティ権限が必要）。
///   他のキーと一緒に押されたとき（右Command+C など）は反応しない。
@MainActor
final class HotKeyManager {
    enum Action: UInt32 { case normal = 1, email = 2, escape = 3, enter = 4, keypadEnter = 5, delete = 6, chat = 7, pasteLast = 8 }

    enum Phase {
        case down         // 押した
        case up           // 離した
        case tap          // トグル方式の合図（Carbon は押した瞬間、修飾キー単体は他のキーを挟まずに離した瞬間）
        case interrupted  // 修飾キー単体の押下中に他のキーが押された（ショートカットとして使われた）
    }

    var onEvent: ((Action, Phase) -> Void)?

    private var refs: [Action: EventHotKeyRef] = [:]
    private var handler: EventHandlerRef?
    private static let signature: OSType = 0x4B4C_564F  // "KLVO"

    /// 修飾キー単体のホットキー。
    private struct ModifierHotKey {
        let keyCode: UInt16
        let deviceMask: UInt   // 左右を区別するフラグ（NX_DEVICE*KEYMASK）
        let required: NSEvent.ModifierFlags
    }
    private var modifierKeys: [Action: ModifierHotKey] = [:]
    private var monitors: [Any] = []
    private var held: (action: Action, clean: Bool)?
    /// 修飾キーの割り当て（Caps Lock → 右Command など）で来たイベントを見分ける。
    let physical = PhysicalKeys()

    init() {
        var types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let err = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                        EventParamType(typeEventHotKeyID), nil,
                                        MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard err == noErr, id.signature == HotKeyManager.signature,
                  let action = Action(rawValue: id.id) else { return OSStatus(eventNotHandledErr) }
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            let mgr = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
            // Carbon のイベントはメインスレッドで届く。
            onMain {
                if pressed { mgr.onEvent?(action, .down); mgr.onEvent?(action, .tap) }
                else { mgr.onEvent?(action, .up) }
            }
            return noErr
        }, types.count, &types, me, &handler)
    }

    /// 通常・メール返信・チャット・直前の入力の貼り直し（nil なら無し）のホットキーを登録し直す。
    func registerMain(normal: HotKeySpec, email: HotKeySpec, chat: HotKeySpec, pasteLast: HotKeySpec?) {
        unregisterMainKeys()
        var specs = [(normal, Action.normal), (email, Action.email), (chat, Action.chat)]
        if let pasteLast { specs.append((pasteLast, .pasteLast)) }
        for (spec, action) in specs {
            if let m = Self.modifierOnly(spec) { modifierKeys[action] = m }
            else { register(spec, as: action) }
        }
        physical.configure(hotKeyCodes: modifierKeys.values.map(\.keyCode))
        updateMonitors()
    }

    /// 通常・メール返信・チャット・貼り直しのホットキーを外す（設定画面でショートカットを記録している間）。
    func unregisterMain() {
        unregisterMainKeys()
        updateMonitors()
    }

    private func unregisterMainKeys() {
        unregister(.normal); unregister(.email); unregister(.chat); unregister(.pasteLast)
        modifierKeys = [:]
        held = nil
    }

    /// 録音中（と返信文を作っている間）だけ Esc（キャンセル）と Enter（録音終了）を奪う。
    /// delete: Delete（認識した文を1文字消す）も奪う（録音中だけ）。
    func setRecordingKeys(_ on: Bool, delete: Bool = false) {
        if on {
            register(HotKeySpec(key: "escape", modifiers: []), as: .escape)
            register(HotKeySpec(key: "return", modifiers: []), as: .enter)
            register(HotKeySpec(key: "enter", modifiers: []), as: .keypadEnter)
            if delete { register(HotKeySpec(key: "delete", modifiers: []), as: .delete) } else { unregister(.delete) }
        } else {
            unregister(.escape); unregister(.enter); unregister(.keypadEnter); unregister(.delete)
        }
    }

    // MARK: - 修飾キー単体

    static let modifierKeyTable: [String: (UInt16, UInt)] = [
        "rightcommand": (UInt16(kVK_RightCommand), 0x10), "rightcmd": (UInt16(kVK_RightCommand), 0x10),
        "leftcommand": (UInt16(kVK_Command), 0x08), "leftcmd": (UInt16(kVK_Command), 0x08),
        "rightoption": (UInt16(kVK_RightOption), 0x40), "leftoption": (UInt16(kVK_Option), 0x20),
        "rightshift": (UInt16(kVK_RightShift), 0x04), "leftshift": (UInt16(kVK_Shift), 0x02),
        "rightcontrol": (UInt16(kVK_RightControl), 0x2000), "leftcontrol": (UInt16(kVK_Control), 0x01),
    ]

    private static func modifierOnly(_ spec: HotKeySpec) -> ModifierHotKey? {
        guard let (code, mask) = modifierKeyTable[spec.key.lowercased()] else { return nil }
        return ModifierHotKey(keyCode: code, deviceMask: mask, required: flags(spec.modifiers))
    }

    private static func flags(_ names: [String]) -> NSEvent.ModifierFlags {
        var f: NSEvent.ModifierFlags = []
        for m in names {
            switch m.lowercased() {
            case "option", "opt", "alt": f.insert(.option)
            case "shift": f.insert(.shift)
            case "command", "cmd": f.insert(.command)
            case "control", "ctrl": f.insert(.control)
            default: AppLog.write("ホットキーの修飾キー名が不明: \(m)")
            }
        }
        return f
    }

    private func updateMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        guard !modifierKeys.isEmpty else { return }
        let handle: (NSEvent) -> Void = { [weak self] e in
            onMain { self?.handle(e) }
        }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown], handler: handle) {
            monitors.append(g)
        }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown], handler: { e in
            handle(e); return e
        }) {
            monitors.append(l)
        }
    }

    private func handle(_ e: NSEvent) {
        if e.type == .keyDown {
            interruptHeld()
            return
        }
        // flagsChanged
        let raw = e.modifierFlags.rawValue
        if let key = modifierKeys.values.first(where: { $0.keyCode == e.keyCode }) {
            let isDown = raw & key.deviceMask != 0
            if isDown {
                if held != nil { interruptHeld(); return }
                // Caps Lock などを右Command に割り当てている場合、その物理キーから来たものには反応しない。
                if physical.cameFromRemappedKey(e.keyCode) { AppLog.write("割り当てられた別のキー（Caps Lock など）なので反応しない"); return }
                // 押した瞬間の他の修飾キーで、通常かメールかを決める（そのキー自身のフラグは除く）。
                let own = Self.ownFlag(e.keyCode)
                let others = e.modifierFlags.intersection([.shift, .option, .control, .command]).subtracting(own)
                guard let match = modifierKeys.first(where: { $0.value.keyCode == e.keyCode && $0.value.required == others })
                else { return }
                held = (match.key, true)
                onEvent?(match.key, .down)
            } else if let h = held {
                held = nil
                onEvent?(h.action, .up)
                if h.clean, physical.cameFromRemappedKey(e.keyCode) {
                    AppLog.write("割り当てられた別のキー（Caps Lock など）なので反応しない")
                } else if h.clean { onEvent?(h.action, .tap) }
            }
        } else {
            // 押下中に別の修飾キーが変化した → ショートカットとして使われている
            interruptHeld()
        }
    }

    private static func ownFlag(_ keyCode: UInt16) -> NSEvent.ModifierFlags {
        switch Int(keyCode) {
        case kVK_Command, kVK_RightCommand: .command
        case kVK_Option, kVK_RightOption: .option
        case kVK_Shift, kVK_RightShift: .shift
        case kVK_Control, kVK_RightControl: .control
        default: []
        }
    }

    private func interruptHeld() {
        guard let h = held, h.clean else { return }
        held = (h.action, false)
        onEvent?(h.action, .interrupted)
    }

    // MARK: - Carbon

    private func register(_ spec: HotKeySpec, as action: Action) {
        guard refs[action] == nil else { return }
        guard let code = Self.keyCodes[spec.key.lowercased()] else {
            AppLog.write("ホットキーのキー名が不明: \(spec.key)")
            return
        }
        var mods: UInt32 = 0
        for m in spec.modifiers {
            switch m.lowercased() {
            case "option", "opt", "alt": mods |= UInt32(optionKey)
            case "shift": mods |= UInt32(shiftKey)
            case "command", "cmd": mods |= UInt32(cmdKey)
            case "control", "ctrl": mods |= UInt32(controlKey)
            default: AppLog.write("ホットキーの修飾キー名が不明: \(m)")
            }
        }
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(code, mods, EventHotKeyID(signature: Self.signature, id: action.rawValue),
                                         GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref { refs[action] = ref }
        else { AppLog.write("ホットキー登録に失敗 \(spec) status=\(status)") }
    }

    private func unregister(_ action: Action) {
        if let ref = refs.removeValue(forKey: action) { UnregisterEventHotKey(ref) }
    }

    static let keyCodes: [String: UInt32] = {
        var m: [String: UInt32] = [
            "space": UInt32(kVK_Space), "escape": UInt32(kVK_Escape), "esc": UInt32(kVK_Escape),
            "return": UInt32(kVK_Return), "enter": UInt32(kVK_ANSI_KeypadEnter), "tab": UInt32(kVK_Tab),
            "delete": UInt32(kVK_Delete), "backspace": UInt32(kVK_Delete),
        ]
        let letters: [(String, Int)] = [
            ("a", kVK_ANSI_A), ("b", kVK_ANSI_B), ("c", kVK_ANSI_C), ("d", kVK_ANSI_D), ("e", kVK_ANSI_E),
            ("f", kVK_ANSI_F), ("g", kVK_ANSI_G), ("h", kVK_ANSI_H), ("i", kVK_ANSI_I), ("j", kVK_ANSI_J),
            ("k", kVK_ANSI_K), ("l", kVK_ANSI_L), ("m", kVK_ANSI_M), ("n", kVK_ANSI_N), ("o", kVK_ANSI_O),
            ("p", kVK_ANSI_P), ("q", kVK_ANSI_Q), ("r", kVK_ANSI_R), ("s", kVK_ANSI_S), ("t", kVK_ANSI_T),
            ("u", kVK_ANSI_U), ("v", kVK_ANSI_V), ("w", kVK_ANSI_W), ("x", kVK_ANSI_X), ("y", kVK_ANSI_Y),
            ("z", kVK_ANSI_Z), ("0", kVK_ANSI_0), ("1", kVK_ANSI_1), ("2", kVK_ANSI_2), ("3", kVK_ANSI_3),
            ("4", kVK_ANSI_4), ("5", kVK_ANSI_5), ("6", kVK_ANSI_6), ("7", kVK_ANSI_7), ("8", kVK_ANSI_8),
            ("9", kVK_ANSI_9),
            ("f1", kVK_F1), ("f2", kVK_F2), ("f3", kVK_F3), ("f4", kVK_F4), ("f5", kVK_F5), ("f6", kVK_F6),
            ("f7", kVK_F7), ("f8", kVK_F8), ("f9", kVK_F9), ("f10", kVK_F10), ("f11", kVK_F11), ("f12", kVK_F12),
        ]
        for (k, v) in letters { m[k] = UInt32(v) }
        return m
    }()
}
