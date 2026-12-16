import AppKit
import Carbon.HIToolbox
import Foundation

/// グローバルホットキー。
/// - 通常のキー（例: option+space）は Carbon の RegisterEventHotKey で登録する。
/// - 修飾キー単体（例: 右Command）は flagsChanged を監視する（アクセシビリティ権限が必要）。
///   他のキーと一緒に押されたとき（右Command+C など）は反応しない。
/// - どちらも連続押し（右Command×2 など）に対応する（HotKeyTapTracker）。
@MainActor
final class HotKeyManager {
    enum Action: UInt32 { case normal = 1, email = 2, escape = 3, enter = 4, keypadEnter = 5, delete = 6, chat = 7, pasteLast = 8 }
    typealias Phase = HotKeyTapTracker<Action>.Phase
    private typealias Tracker = HotKeyTapTracker<Action>

    var onEvent: ((Action, Phase) -> Void)?

    private var recordingRefs: [Action: EventHotKeyRef] = [:]
    private var mainCarbonGroups: [UInt32: (group: Tracker.GroupID, ref: EventHotKeyRef)] = [:]
    private var handler: EventHandlerRef?
    private static let signature: OSType = 0x4B4C_564F  // "KLVO"

    /// 修飾キー単体のホットキー。
    private struct ModifierHotKey {
        let keyCode: UInt16
        let deviceMask: UInt   // 左右を区別するフラグ（NX_DEVICE*KEYMASK）
        let required: NSEvent.ModifierFlags
    }
    private var tracker = Tracker()
    private var monitors: [Any] = []
    private var pendingTimer: Timer?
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
            guard err == noErr, id.signature == HotKeyManager.signature else { return OSStatus(eventNotHandledErr) }
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            let mgr = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
            // Carbon のイベントはメインスレッドで届く。
            onMain {
                mgr.handleCarbonEvent(id: id.id, pressed: pressed)
            }
            return noErr
        }, types.count, &types, me, &handler)
    }

    private func handleCarbonEvent(id: UInt32, pressed: Bool) {
        if let entry = mainCarbonGroups[id] {
            let now = ProcessInfo.processInfo.systemUptime
            let events = pressed ? tracker.carbonDown(group: entry.group, now: now)
                                 : tracker.carbonUp(group: entry.group, now: now)
            emit(events)
            return
        }
        guard let action = Action(rawValue: id) else { return }
        if pressed { onEvent?(action, .down); onEvent?(action, .tap) }
        else { onEvent?(action, .up) }
    }

    /// 通常・メール返信・チャット・直前の入力の貼り直し（nil なら無し）のホットキーを登録し直す。
    func registerMain(normal: HotKeySpec, email: HotKeySpec, chat: HotKeySpec, pasteLast: HotKeySpec?) {
        unregisterMainKeys()
        var specs = [(normal, Action.normal), (email, Action.email), (chat, Action.chat)]
        if let pasteLast { specs.append((pasteLast, .pasteLast)) }
        var bindings: [Tracker.Binding] = []
        var modifierCodes: [UInt16] = []
        var carbonGroupIDs: [Tracker.GroupID: UInt32] = [:]
        var nextCarbonID: UInt32 = 100
        for (spec, action) in specs {
            if let m = Self.modifierOnly(spec) {
                let group = Tracker.GroupID(isModifierOnly: true, keyCode: UInt32(m.keyCode),
                                            modifierMask: Self.modifierMask(m.required))
                bindings.append(Tracker.Binding(action: action, group: group, count: spec.count))
                modifierCodes.append(m.keyCode)
            } else if let (group, mods) = Self.carbonGroup(spec) {
                if carbonGroupIDs[group] == nil {
                    let id = nextCarbonID
                    nextCarbonID += 1
                    if let ref = registerCarbon(code: group.keyCode, mods: mods, id: id, label: "\(spec)") {
                        mainCarbonGroups[id] = (group, ref)
                        carbonGroupIDs[group] = id
                    }
                }
                if carbonGroupIDs[group] != nil {
                    bindings.append(Tracker.Binding(action: action, group: group, count: spec.count))
                }
            }
        }
        tracker.configure(bindings)
        physical.configure(hotKeyCodes: modifierCodes)
        updateMonitors()
    }

    /// 通常・メール返信・チャット・貼り直しのホットキーを外す（設定画面でショートカットを記録している間）。
    func unregisterMain() {
        unregisterMainKeys()
        updateMonitors()
    }

    private func unregisterMainKeys() {
        pendingTimer?.invalidate()
        pendingTimer = nil
        for (_, entry) in mainCarbonGroups { UnregisterEventHotKey(entry.ref) }
        mainCarbonGroups = [:]
        tracker.configure([])
    }

    /// 録音中（と返信文を作っている間）だけ Esc（キャンセル）と Enter（録音終了）を奪う。
    /// delete: Delete（認識した文を1文字消す）も奪う（録音中だけ）。
    func setRecordingKeys(_ on: Bool, delete: Bool = false) {
        if on {
            registerRecording(HotKeySpec(key: "escape", modifiers: []), as: .escape)
            registerRecording(HotKeySpec(key: "return", modifiers: []), as: .enter)
            registerRecording(HotKeySpec(key: "enter", modifiers: []), as: .keypadEnter)
            if delete { registerRecording(HotKeySpec(key: "delete", modifiers: []), as: .delete) } else { unregisterRecording(.delete) }
        } else {
            unregisterRecording(.escape); unregisterRecording(.enter); unregisterRecording(.keypadEnter); unregisterRecording(.delete)
        }
    }

    // MARK: - 修飾キー単体と連続押し

    static let modifierKeyTable: [String: (UInt16, UInt)] = [
        "rightcommand": (UInt16(kVK_RightCommand), 0x10), "rightcmd": (UInt16(kVK_RightCommand), 0x10),
        "leftcommand": (UInt16(kVK_Command), 0x08), "leftcmd": (UInt16(kVK_Command), 0x08),
        "rightoption": (UInt16(kVK_RightOption), 0x40), "leftoption": (UInt16(kVK_Option), 0x20),
        "rightshift": (UInt16(kVK_RightShift), 0x04), "leftshift": (UInt16(kVK_Shift), 0x02),
        "rightcontrol": (UInt16(kVK_RightControl), 0x2000), "leftcontrol": (UInt16(kVK_Control), 0x01),
    ]

    private static let deviceMaskByKeyCode: [UInt16: UInt] = {
        var m: [UInt16: UInt] = [:]
        for (code, mask) in modifierKeyTable.values { m[code] = mask }
        return m
    }()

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

    private static func modifierMask(_ f: NSEvent.ModifierFlags) -> UInt {
        var mask: UInt = 0
        if f.contains(.control) { mask |= Tracker.ModifierBit.control }
        if f.contains(.option)  { mask |= Tracker.ModifierBit.option }
        if f.contains(.shift)   { mask |= Tracker.ModifierBit.shift }
        if f.contains(.command) { mask |= Tracker.ModifierBit.command }
        return mask
    }

    private func updateMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        guard tracker.needsEventMonitor else { return }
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
        let now = ProcessInfo.processInfo.systemUptime
        if e.type == .keyDown {
            let active = e.modifierFlags.intersection([.shift, .option, .control, .command])
            if tracker.isCarbonGroup(keyCode: UInt32(e.keyCode), modifierMask: Self.modifierMask(active)) { return }
            emit(tracker.otherKeyDown(now: now))
            return
        }
        // flagsChanged
        if let deviceMask = Self.deviceMaskByKeyCode[e.keyCode] {
            let isDown = (e.modifierFlags.rawValue & deviceMask) != 0
            let own = Self.ownFlag(e.keyCode)
            let ownMask = Self.modifierMask(own)
            if isDown {
                let remapped = tracker.isModifierTrigger(e.keyCode) && physical.cameFromRemappedKey(e.keyCode)
                if remapped { AppLog.write("割り当てられた別のキー（Caps Lock など）なので反応しない") }
                let others = e.modifierFlags.intersection([.shift, .option, .control, .command]).subtracting(own)
                emit(tracker.modifierDown(keyCode: e.keyCode, ownMask: ownMask,
                                          otherModifiersMask: Self.modifierMask(others),
                                          isRemapped: remapped, now: now))
            } else {
                let remapped = tracker.isHeldModifier(e.keyCode) && physical.cameFromRemappedKey(e.keyCode)
                if remapped { AppLog.write("割り当てられた別のキー（Caps Lock など）なので反応しない") }
                emit(tracker.modifierUp(keyCode: e.keyCode, ownMask: ownMask,
                                        isRemapped: remapped, now: now))
            }
        } else {
            emit(tracker.otherModifierChanged(now: now))
        }
    }

    private func emit(_ events: [Tracker.Event]) {
        pendingTimer?.invalidate()
        pendingTimer = nil
        for ev in events {
            onEvent?(ev.action, ev.phase)
        }
        if let pending = tracker.pendingTap {
            let delay = max(0.001, pending.deadline - ProcessInfo.processInfo.systemUptime)
            pendingTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
                onMain { self?.flushPending() }
            }
        }
    }

    private func flushPending() {
        let events = tracker.flushPending(now: ProcessInfo.processInfo.systemUptime)
        emit(events)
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

    // MARK: - Carbon

    private static func carbonGroup(_ spec: HotKeySpec) -> (Tracker.GroupID, UInt32)? {
        guard let code = keyCodes[spec.key.lowercased()] else {
            AppLog.write("ホットキーのキー名が不明: \(spec.key)")
            return nil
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
        let group = Tracker.GroupID(isModifierOnly: false, keyCode: code, modifierMask: modifierMask(flags(spec.modifiers)))
        return (group, mods)
    }

    private func registerCarbon(code: UInt32, mods: UInt32, id: UInt32, label: String) -> EventHotKeyRef? {
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(code, mods, EventHotKeyID(signature: Self.signature, id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref { return ref }
        AppLog.write("ホットキー登録に失敗 \(label) status=\(status)")
        return nil
    }

    private func registerRecording(_ spec: HotKeySpec, as action: Action) {
        guard recordingRefs[action] == nil, let (group, mods) = Self.carbonGroup(spec) else { return }
        if let ref = registerCarbon(code: group.keyCode, mods: mods, id: action.rawValue, label: "\(spec)") {
            recordingRefs[action] = ref
        }
    }

    private func unregisterRecording(_ action: Action) {
        if let ref = recordingRefs.removeValue(forKey: action) { UnregisterEventHotKey(ref) }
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
