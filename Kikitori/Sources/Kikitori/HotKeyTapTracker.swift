import Foundation

struct HotKeySpec: Codable, Equatable, Sendable, CustomStringConvertible {
    var key: String
    var modifiers: [String]
    /// 連続で押す回数（1 なら1回、2 なら2回連続…）。Issue #5。
    var count: Int = 1

    enum CodingKeys: String, CodingKey { case key, modifiers, count }

    init(key: String, modifiers: [String], count: Int = 1) {
        self.key = key
        self.modifiers = modifiers
        self.count = max(1, count)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        modifiers = try c.decodeIfPresent([String].self, forKey: .modifiers) ?? []
        count = max(1, try c.decodeIfPresent(Int.self, forKey: .count) ?? 1)
    }

    var description: String {
        let base = (modifiers + [key]).joined(separator: "+")
        return count > 1 ? "\(base)×\(count)" : base
    }

    /// 同じキー・修飾キー・回数か（大文字小文字や修飾キーの順番は区別しない）。
    var normalizedIdentity: String {
        "\(key.lowercased())|\(modifiers.map { $0.lowercased() }.sorted().joined(separator: "+"))|\(count)"
    }

    /// 旧既定（count の項目が無い settings.json の右Command 1回）なら、新しい既定（右Command 2回）に移す。
    /// あとから設定画面で「右Command 1回」を選んで保存した settings.json には `"count": 1` が入るので上書きしない。
    static func migrateLegacyNormal(_ spec: HotKeySpec, hasCountKey: Bool) -> (spec: HotKeySpec, migrated: Bool) {
        guard !hasCountKey else { return (spec, false) }
        let k = spec.key.lowercased()
        guard (k == "rightcommand" || k == "rightcmd"), spec.modifiers.isEmpty else { return (spec, false) }
        return (HotKeySpec(key: spec.key, modifiers: [], count: 2), true)
    }

    /// 設定画面の枠に出す記号（「右⌘」「右⌘ ×2」「⇧ 右⌘」「⌥ Space ×2」）。
    func symbols() -> String {
        let mod = ["control": "⌃", "ctrl": "⌃", "option": "⌥", "opt": "⌥", "alt": "⌥", "shift": "⇧", "command": "⌘", "cmd": "⌘"]
        var k = key.lowercased()
        var side = ""
        if k.hasPrefix("right") { side = "右"; k.removeFirst(5) } else if k.hasPrefix("left") { side = "左"; k.removeFirst(4) }
        let keyName = mod[k].map { side + $0 } ?? (k.count == 1 ? k.uppercased() : k.capitalized)
        let base = (modifiers.map { mod[$0.lowercased()] ?? $0 } + [keyName]).joined(separator: " ")
        return count > 1 ? "\(base) ×\(count)" : base
    }

    /// 表示用の名前（「右Command」「右Command ×2」「Option＋Space」）。
    func displayName() -> String {
        let sides = ["right": "右", "left": "左"]
        let mods = ["command": "Command", "cmd": "Command", "option": "Option", "opt": "Option", "alt": "Option",
                    "shift": "Shift", "control": "Control", "ctrl": "Control"]
        var k = key.lowercased()
        var prefix = ""
        for (en, ja) in sides where k.hasPrefix(en) { prefix = ja; k.removeFirst(en.count) }
        let keyName = mods[k].map { prefix + $0 } ?? (k.count == 1 ? k.uppercased() : k.capitalized)
        let base = (modifiers.map { mods[$0.lowercased()] ?? $0 } + [keyName]).joined(separator: "＋")
        return count > 1 ? "\(base) ×\(count)" : base
    }
}

/// ホットキーの連続押し（2回・3回…）を判定する状態機械。
/// Foundation だけで動くように分け、単体テストで時刻を進めて確かめられるようにする。
struct HotKeyTapTracker<Action: Equatable> {
    enum Phase: Equatable {
        case down         // 押した（連続押しの設定回数目に押した瞬間）
        case up           // 離した
        case tap          // トグル方式の合図（Carbon は押した瞬間、修飾キー単体は他のキーを挟まずに離した瞬間）
        case interrupted  // 修飾キー単体の押下中に他のキーが押された（ショートカットとして使われた）
    }

    struct Event: Equatable {
        let action: Action
        let phase: Phase
    }

    /// 修飾キーの種類を表すビット（AppKit に依存しない形）。
    enum ModifierBit {
        static var control: UInt { 1 << 0 }
        static var option: UInt  { 1 << 1 }
        static var shift: UInt   { 1 << 2 }
        static var command: UInt { 1 << 3 }
    }

    /// 同じキー＋修飾キーの組。回数の違いは同じ GroupID に束ねる。
    struct GroupID: Hashable {
        let isModifierOnly: Bool
        let keyCode: UInt32
        let modifierMask: UInt
    }

    struct Binding {
        let action: Action
        let group: GroupID
        let count: Int
    }

    struct PendingTap: Equatable {
        let group: GroupID
        let action: Action
        let deadline: TimeInterval
    }

    /// 前のタップを離してから次のタップを押すまでの最大間隔（秒）。
    var maxGap: TimeInterval = 0.40
    /// 連続押しの途中（1回目など）で、タップとみなす最大の押下時間（秒）。長押し後の誤発火を防ぐ。
    var maxTapHold: TimeInterval = 0.45

    private(set) var bindings: [Binding] = []

    private struct HeldModifier {
        let group: GroupID
        let downTime: TimeInterval
        var clean: Bool
        var activeAction: Action?
    }

    private struct HeldCarbon {
        let downTime: TimeInterval
        let attempt: Int
        let activeAction: Action?
        let firedTapOnDown: Bool
    }

    private struct Streak {
        let group: GroupID
        var count: Int
        var lastUpTime: TimeInterval
    }

    private var heldModifier: HeldModifier?
    private var heldCarbon: [GroupID: HeldCarbon] = [:]
    private var streak: Streak?
    /// 同じキーに「2回」と「3回」の両方が登録されているとき、次の押下を待つ間だけ保留する `.tap`。
    private(set) var pendingTap: PendingTap?

    /// NSEvent の監視が要るか（修飾キー単体があるか、Carbon キーに2回以上の連続押しがあるとき）。
    var needsEventMonitor: Bool {
        bindings.contains { $0.group.isModifierOnly || $0.count > 1 }
    }

    mutating func configure(_ newBindings: [Binding]) {
        bindings = newBindings.map { Binding(action: $0.action, group: $0.group, count: max(1, $0.count)) }
        reset()
    }

    mutating func reset() {
        heldModifier = nil
        heldCarbon = [:]
        streak = nil
        pendingTap = nil
    }

    func isModifierTrigger(_ keyCode: UInt16) -> Bool {
        bindings.contains { $0.group.isModifierOnly && $0.group.keyCode == UInt32(keyCode) }
    }

    func isHeldModifier(_ keyCode: UInt16) -> Bool {
        heldModifier?.group.keyCode == UInt32(keyCode)
    }

    func isCarbonGroup(keyCode: UInt32, modifierMask: UInt) -> Bool {
        let g = GroupID(isModifierOnly: false, keyCode: keyCode, modifierMask: modifierMask)
        return bindings.contains { $0.group == g }
    }

    /// 保留していた `.tap` の待ち時間が過ぎていれば確定して返す。
    mutating func flushPending(now: TimeInterval) -> [Event] {
        guard let p = pendingTap, now >= p.deadline else { return [] }
        pendingTap = nil
        if streak?.group == p.group { streak = nil }
        return [Event(action: p.action, phase: .tap)]
    }

    // MARK: - 修飾キー単体

    mutating func modifierDown(keyCode: UInt16, ownMask: UInt, otherModifiersMask: UInt,
                               isRemapped: Bool, now: TimeInterval) -> [Event] {
        var out = flushPending(now: now)
        if heldModifier != nil {
            out += interruptHeldModifier()
            streak = nil
            pendingTap = nil
            return out
        }
        guard isModifierTrigger(keyCode) else {
            // 連続押しの合間に、そのショートカットの修飾キー（Shift＋右Command の Shift など）を押し直すのは許す。
            // 関係のない修飾キーが押されたら連続を切る。
            if let s = streak, (s.group.modifierMask & ownMask) == 0 {
                streak = nil
                pendingTap = nil
            } else if let p = pendingTap, (p.group.modifierMask & ownMask) == 0 {
                pendingTap = nil
            }
            return out
        }
        if isRemapped {
            streak = nil
            pendingTap = nil
            return out
        }
        let group = GroupID(isModifierOnly: true, keyCode: UInt32(keyCode), modifierMask: otherModifiersMask)
        guard maxCount(in: group) > 0 else {
            streak = nil
            pendingTap = nil
            return out
        }
        let attempt: Int
        if let s = streak, s.group == group, now - s.lastUpTime <= maxGap {
            attempt = s.count + 1
        } else {
            streak = nil
            attempt = 1
        }
        pendingTap = nil
        let matched = action(in: group, count: attempt)
        heldModifier = HeldModifier(group: group, downTime: now, clean: true, activeAction: matched)
        if let matched {
            out.append(Event(action: matched, phase: .down))
        }
        return out
    }

    mutating func modifierUp(keyCode: UInt16, ownMask: UInt, isRemapped: Bool, now: TimeInterval) -> [Event] {
        var out = flushPending(now: now)
        guard let h = heldModifier, h.group.keyCode == UInt32(keyCode) else {
            if heldModifier != nil {
                out += interruptHeldModifier()
                streak = nil
                pendingTap = nil
            } else if let s = streak, (s.group.modifierMask & ownMask) == 0 {
                streak = nil
                pendingTap = nil
            } else if let p = pendingTap, (p.group.modifierMask & ownMask) == 0 {
                pendingTap = nil
            }
            return out
        }
        heldModifier = nil
        if let active = h.activeAction {
            out.append(Event(action: active, phase: .up))
        }
        guard h.clean, !isRemapped else {
            streak = nil
            pendingTap = nil
            return out
        }
        let prevCount = (streak?.group == h.group) ? (streak?.count ?? 0) : 0
        let newCount = prevCount + 1
        let matched = action(in: h.group, count: newCount)
        let hasHigher = bindings.contains { $0.group == h.group && $0.count > newCount }
        let holdDuration = now - h.downTime

        if let matched {
            if hasHigher {
                streak = Streak(group: h.group, count: newCount, lastUpTime: now)
                pendingTap = PendingTap(group: h.group, action: matched, deadline: now + maxGap)
            } else {
                streak = nil
                pendingTap = nil
                out.append(Event(action: matched, phase: .tap))
            }
        } else if hasHigher, holdDuration <= maxTapHold {
            streak = Streak(group: h.group, count: newCount, lastUpTime: now)
        } else {
            streak = nil
        }
        return out
    }

    /// 通常のキーが押されたとき（右Command+C など、ショートカットとして使われた）。
    mutating func otherKeyDown(now: TimeInterval) -> [Event] {
        let out = interruptHeldModifier()
        streak = nil
        pendingTap = nil
        return out
    }

    /// 左右8種の修飾キー以外（Fn・Caps Lock など）で flagsChanged が届いたとき。
    mutating func otherModifierChanged(now: TimeInterval) -> [Event] {
        let out = interruptHeldModifier()
        streak = nil
        pendingTap = nil
        return out
    }

    // MARK: - Carbon ホットキー

    mutating func carbonDown(group: GroupID, now: TimeInterval) -> [Event] {
        var out = flushPending(now: now)
        // 押しっぱなしのキーリピートは2回目と数えない。
        guard heldCarbon[group] == nil else { return out }
        if heldModifier != nil {
            out += interruptHeldModifier()
        }
        let attempt: Int
        if let s = streak, s.group == group, now - s.lastUpTime <= maxGap {
            attempt = s.count + 1
        } else {
            streak = nil
            attempt = 1
        }
        pendingTap = nil
        let matched = action(in: group, count: attempt)
        let hasHigher = bindings.contains { $0.group == group && $0.count > attempt }
        let fired = matched != nil && !hasHigher
        heldCarbon[group] = HeldCarbon(downTime: now, attempt: attempt, activeAction: matched, firedTapOnDown: fired)
        if let matched {
            out.append(Event(action: matched, phase: .down))
            if fired {
                streak = nil
                out.append(Event(action: matched, phase: .tap))
            }
        }
        return out
    }

    mutating func carbonUp(group: GroupID, now: TimeInterval) -> [Event] {
        var out = flushPending(now: now)
        guard let h = heldCarbon.removeValue(forKey: group) else { return out }
        if let active = h.activeAction {
            out.append(Event(action: active, phase: .up))
        }
        if h.firedTapOnDown {
            streak = nil
            return out
        }
        let hasHigher = bindings.contains { $0.group == group && $0.count > h.attempt }
        let holdDuration = now - h.downTime
        if let active = h.activeAction, hasHigher {
            streak = Streak(group: group, count: h.attempt, lastUpTime: now)
            pendingTap = PendingTap(group: group, action: active, deadline: now + maxGap)
        } else if hasHigher, holdDuration <= maxTapHold {
            streak = Streak(group: group, count: h.attempt, lastUpTime: now)
        } else {
            streak = nil
        }
        return out
    }

    // MARK: - 内部

    private mutating func interruptHeldModifier() -> [Event] {
        guard var h = heldModifier, h.clean else { return [] }
        h.clean = false
        heldModifier = h
        if let active = h.activeAction {
            return [Event(action: active, phase: .interrupted)]
        }
        return []
    }

    private func action(in group: GroupID, count: Int) -> Action? {
        bindings.first { $0.group == group && $0.count == count }?.action
    }

    private func maxCount(in group: GroupID) -> Int {
        bindings.filter { $0.group == group }.map(\.count).max() ?? 0
    }
}
