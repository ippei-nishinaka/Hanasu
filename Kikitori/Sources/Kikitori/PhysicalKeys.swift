import AppKit
import IOKit.hid

/// macOS の「修飾キー」の割り当て（システム設定 › キーボード › キーボードショートカット › 修飾キー）で、
/// 別のキーがホットキーの修飾キーに割り当てられているとき（例：Caps Lock → Command）、
/// アプリに届くイベントでは見分けがつかない（macOS は Caps Lock を「右Command」として送る）。
/// そこで、割り当て前のキーボードの生のキー（IOHIDManager）を見て、どの物理キーが押されたかを確かめる。
/// キーボードの生の入力を読むには「入力監視」の許可が要る。割り当てが無ければ何もしない（許可も求めない）。
@MainActor
final class PhysicalKeys {
    /// 修飾キーのキーコード → HID の usage（キーボードのページ 0x07）。
    static let usageForKeyCode: [UInt16: UInt32] = [
        54: 0xE7, 55: 0xE3,   // 右Command・左Command
        61: 0xE6, 58: 0xE2,   // 右Option・左Option
        60: 0xE5, 56: 0xE1,   // 右Shift・左Shift
        62: 0xE4, 59: 0xE0,   // 右Control・左Control
    ]
    static let capsLockUsage: UInt32 = 0x39

    private var manager: IOHIDManager?
    /// 見張る物理キー（割り当て元）→ 割り当て先の usage。
    private(set) var sources: [UInt32: UInt32] = [:]
    /// usage ごとの最後に押された時刻。
    private var lastDown: [UInt32: TimeInterval] = [:]
    /// 生の入力を読めているか（入力監視の許可がある）。
    private(set) var available = false
    var needed: Bool { !sources.isEmpty }

    /// システム設定の修飾キーの割り当て（currentHost の com.apple.keyboard.modifiermapping.*）を読み、
    /// 割り当て先が targets（ホットキーの修飾キーの usage）のものを返す（割り当て元 → 割り当て先）。
    static func remappedSources(to targets: Set<UInt32>) -> [UInt32: UInt32] {
        let app = kCFPreferencesAnyApplication, user = kCFPreferencesCurrentUser, host = kCFPreferencesCurrentHost
        guard let keys = CFPreferencesCopyKeyList(app, user, host) as? [String] else { return [:] }
        var out: [UInt32: UInt32] = [:]
        for key in keys where key.hasPrefix("com.apple.keyboard.modifiermapping.") {
            guard let list = CFPreferencesCopyValue(key as CFString, app, user, host) as? [[String: Any]] else { continue }
            for m in list {
                guard let src = (m["HIDKeyboardModifierMappingSrc"] as? NSNumber)?.uint64Value,
                      let dst = (m["HIDKeyboardModifierMappingDst"] as? NSNumber)?.uint64Value else { continue }
                let s = UInt32(src & 0xFFFF), d = UInt32(dst & 0xFFFF)
                if s != d, targets.contains(d) { out[s] = d }
            }
        }
        return out
    }

    /// ホットキーの修飾キー（キーコード）に合わせて見張りを始める。割り当てが無ければ止める。
    func configure(hotKeyCodes: [UInt16]) {
        let targets = Set(hotKeyCodes.compactMap { Self.usageForKeyCode[$0] })
        let found = Self.remappedSources(to: targets)
        guard found != sources || (manager == nil && !found.isEmpty) else { return }
        stop()
        sources = found
        guard !found.isEmpty else { return }
        let names = found.keys.map { $0 == Self.capsLockUsage ? "Caps Lock" : String(format: "0x%02X", $0) }
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(m, [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
                                          kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard] as CFDictionary)
        let me = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterInputValueCallback(m, { context, _, _, value in
            guard let context else { return }
            let element = IOHIDValueGetElement(value)
            guard IOHIDElementGetUsagePage(element) == UInt32(kHIDPage_KeyboardOrKeypad),
                  IOHIDValueGetIntegerValue(value) != 0 else { return }
            let usage = IOHIDElementGetUsage(element)
            let tracker = Unmanaged<PhysicalKeys>.fromOpaque(context).takeUnretainedValue()
            onMain { tracker.record(usage) }
        }, me)
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        let rc = IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone))
        manager = m
        let access = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
        available = rc == kIOReturnSuccess && access == kIOHIDAccessTypeGranted
        if available {
            AppLog.write("修飾キーの割り当てを見分ける（\(names.joined(separator: "・")) → ホットキーの修飾キー）")
        } else {
            AppLog.write("修飾キーの割り当て（\(names.joined(separator: "・"))）を見分けるには入力監視の許可が要る rc=\(rc) access=\(access.rawValue)")
            _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
            watchForAccess()
        }
    }

    /// 入力監視の許可が無い間、3秒ごとに確かめ、オンになったらその場で生の入力を読み始める
    /// （起動したときに1回確かめるだけだと、あとで許可しても起動し直すまで効かなかった）。
    private var accessTimer: Timer?
    private func watchForAccess() {
        accessTimer?.invalidate()
        accessTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            onMain {
                guard let self, let m = self.manager, !self.available else { self?.accessTimer?.invalidate(); return }
                guard IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted else { return }
                IOHIDManagerClose(m, IOOptionBits(kIOHIDOptionsTypeNone))
                let rc = IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone))
                self.available = rc == kIOReturnSuccess
                AppLog.write(self.available ? "入力監視の許可を確認した。修飾キーの割り当てを見分ける" : "入力監視の許可はあるが開けない rc=\(rc)")
                if self.available { self.accessTimer?.invalidate(); self.accessTimer = nil }
            }
        }
    }

    func stop() {
        accessTimer?.invalidate()
        accessTimer = nil
        if let manager { IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone)) }
        manager = nil
        available = false
        sources = [:]
        lastDown = [:]
    }

    private func record(_ usage: UInt32) {
        guard sources[usage] != nil || sources.values.contains(usage) else { return }
        lastDown[usage] = ProcessInfo.processInfo.systemUptime
    }

    /// このキーコードのイベントが、割り当てられた別の物理キー（Caps Lock など）から来たものか。
    /// 割り当て元が、本来のキーより後に（0.5秒以内に）押されていれば、そちらから来たとみなす。
    func cameFromRemappedKey(_ keyCode: UInt16) -> Bool {
        guard available, let target = Self.usageForKeyCode[keyCode] else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        let own = lastDown[target] ?? 0
        return sources.contains { src, dst in
            dst == target && (lastDown[src] ?? 0) > own && now - (lastDown[src] ?? 0) < 0.5
        }
    }

    func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }
}
