// HotKeySpec と HotKeyTapTracker（連続押し・旧既定の移行・表示）の単体テスト。scripts/test-phonetic.sh で実行する。
import Foundation

var ng = 0
func check(_ name: String, _ ok: Bool) {
    print(ok ? "OK   \(name)" : "NG   \(name)")
    if !ok { ng += 1 }
}

// MARK: - HotKeySpec（JSON・移行・表示）

do {
    let legacyData = Data(#"{"key":"rightcommand","modifiers":[]}"#.utf8)
    let legacy = try JSONDecoder().decode(HotKeySpec.self, from: legacyData)
    check("count が無い JSON は 1回として読む", legacy.count == 1)
    let (migrated, didMigrate) = HotKeySpec.migrateLegacyNormal(legacy, hasCountKey: false)
    check("旧既定（右Command・count 無し）は2回連続に移行する", didMigrate && migrated.count == 2)

    let explicitSingle = HotKeySpec(key: "rightcommand", modifiers: [], count: 1)
    let (_, didMigrateExplicit) = HotKeySpec.migrateLegacyNormal(explicitSingle, hasCountKey: true)
    check("count: 1 が保存済みなら移行しない", !didMigrateExplicit)

    let customKey = HotKeySpec(key: "space", modifiers: ["option"], count: 1)
    let (_, didMigrateCustom) = HotKeySpec.migrateLegacyNormal(customKey, hasCountKey: false)
    check("右Command 以外のカスタム設定は移行しない", !didMigrateCustom)

    let withShift = HotKeySpec(key: "rightcommand", modifiers: ["shift"], count: 1)
    let (_, didMigrateShift) = HotKeySpec.migrateLegacyNormal(withShift, hasCountKey: false)
    check("修飾キー付きの右Command は移行しない", !didMigrateShift)

    let triple = HotKeySpec(key: "rightcommand", modifiers: [], count: 3)
    let encoded = try JSONEncoder().encode(triple)
    let roundTrip = try JSONDecoder().decode(HotKeySpec.self, from: encoded)
    check("count を JSON に書き出して読み戻せる", roundTrip == triple && roundTrip.count == 3)

    check("表示記号：1回", explicitSingle.symbols() == "右⌘")
    check("表示記号：2回", migrated.symbols() == "右⌘ ×2")
    check("表示記号：3回", triple.symbols() == "右⌘ ×3")
    check("表示記号：修飾キー＋2回", HotKeySpec(key: "space", modifiers: ["option"], count: 2).symbols() == "⌥ Space ×2")
    check("メニュー用の説明：2回", migrated.description == "rightcommand×2")
    check("表示名：2回", migrated.displayName() == "右Command ×2")
    check("同じキーでも回数が違えば別ショートカット", explicitSingle.normalizedIdentity != migrated.normalizedIdentity)
} catch {
    check("JSON の読み書きで例外が出ない: \(error)", false)
}

// MARK: - HotKeyTapTracker（修飾キー単体・連続押し）

enum Act: Equatable { case normal, email, chat, paste }
typealias Tracker = HotKeyTapTracker<Act>
let rcmd: UInt16 = 54
let lshift: UInt16 = 56
let lopt: UInt16 = 58
let cmdBit = Tracker.ModifierBit.command
let shiftBit = Tracker.ModifierBit.shift
let optBit = Tracker.ModifierBit.option

let gNormal = Tracker.GroupID(isModifierOnly: true, keyCode: UInt32(rcmd), modifierMask: 0)
let gEmail = Tracker.GroupID(isModifierOnly: true, keyCode: UInt32(rcmd), modifierMask: shiftBit)
let gChat = Tracker.GroupID(isModifierOnly: true, keyCode: UInt32(rcmd), modifierMask: optBit)

func defaultTracker() -> Tracker {
    var t = Tracker()
    t.configure([
        .init(action: .normal, group: gNormal, count: 2),
        .init(action: .email, group: gEmail, count: 1),
        .init(action: .chat, group: gChat, count: 1),
    ])
    return t
}

do {
    var t = defaultTracker()
    let e1 = t.modifierDown(keyCode: rcmd, ownMask: cmdBit, otherModifiersMask: 0, isRemapped: false, now: 1.00)
    let e2 = t.modifierUp(keyCode: rcmd, ownMask: cmdBit, isRemapped: false, now: 1.08)
    check("右Command 1回だけでは起動しない", e1.isEmpty && e2.isEmpty)

    let e3 = t.modifierDown(keyCode: rcmd, ownMask: cmdBit, otherModifiersMask: 0, isRemapped: false, now: 1.24)
    let e4 = t.modifierUp(keyCode: rcmd, ownMask: cmdBit, isRemapped: false, now: 1.32)
    check("右Command 2回連続で .down → .up + .tap が届く",
          e3 == [.init(action: .normal, phase: .down)]
          && e4 == [.init(action: .normal, phase: .up), .init(action: .normal, phase: .tap)])

    let e5 = t.modifierDown(keyCode: rcmd, ownMask: cmdBit, otherModifiersMask: 0, isRemapped: false, now: 1.48)
    let e6 = t.modifierUp(keyCode: rcmd, ownMask: cmdBit, isRemapped: false, now: 1.55)
    check("発火直後の3回目は新しく1回目になり再発火しない", e5.isEmpty && e6.isEmpty)
}

do {
    var t = defaultTracker()
    _ = t.modifierDown(keyCode: rcmd, ownMask: cmdBit, otherModifiersMask: 0, isRemapped: false, now: 1.00)
    _ = t.modifierUp(keyCode: rcmd, ownMask: cmdBit, isRemapped: false, now: 1.08)
    // 間隔 0.55秒（maxGap 0.40秒を超える）
    let e3 = t.modifierDown(keyCode: rcmd, ownMask: cmdBit, otherModifiersMask: 0, isRemapped: false, now: 1.63)
    let e4 = t.modifierUp(keyCode: rcmd, ownMask: cmdBit, isRemapped: false, now: 1.70)
    check("間隔が空いた2回押しでは起動しない", e3.isEmpty && e4.isEmpty)
}

do {
    var t = defaultTracker()
    // 1回目を 0.60秒長押しして離したあと、すぐにもう1回タップ
    _ = t.modifierDown(keyCode: rcmd, ownMask: cmdBit, otherModifiersMask: 0, isRemapped: false, now: 1.00)
    _ = t.modifierUp(keyCode: rcmd, ownMask: cmdBit, isRemapped: false, now: 1.60)
    let e3 = t.modifierDown(keyCode: rcmd, ownMask: cmdBit, otherModifiersMask: 0, isRemapped: false, now: 1.72)
    let e4 = t.modifierUp(keyCode: rcmd, ownMask: cmdBit, isRemapped: false, now: 1.80)
    check("1回目が長押しだったときは2回目で発火しない", e3.isEmpty && e4.isEmpty)
}

do {
    var t = defaultTracker()
    // 1回タップした直後に 右Command+V を使ったとき
    _ = t.modifierDown(keyCode: rcmd, ownMask: cmdBit, otherModifiersMask: 0, isRemapped: false, now: 1.00)
    _ = t.modifierUp(keyCode: rcmd, ownMask: cmdBit, isRemapped: false, now: 1.08)
    let eDown = t.modifierDown(keyCode: rcmd, ownMask: cmdBit, otherModifiersMask: 0, isRemapped: false, now: 1.22)
    let eKey = t.otherKeyDown(now: 1.26)
    let eUp = t.modifierUp(keyCode: rcmd, ownMask: cmdBit, isRemapped: false, now: 1.32)
    check("2回目の押下中に文字キーを押したら .interrupted になり .tap は出ない",
          eDown == [.init(action: .normal, phase: .down)]
          && eKey == [.init(action: .normal, phase: .interrupted)]
          && eUp == [.init(action: .normal, phase: .up)])
}

do {
    var t = defaultTracker()
    // 1回タップ → 文字キー → もう1回タップ
    _ = t.modifierDown(keyCode: rcmd, ownMask: cmdBit, otherModifiersMask: 0, isRemapped: false, now: 1.00)
    _ = t.modifierUp(keyCode: rcmd, ownMask: cmdBit, isRemapped: false, now: 1.08)
    _ = t.otherKeyDown(now: 1.15)
    let e3 = t.modifierDown(keyCode: rcmd, ownMask: cmdBit, otherModifiersMask: 0, isRemapped: false, now: 1.25)
    let e4 = t.modifierUp(keyCode: rcmd, ownMask: cmdBit, isRemapped: false, now: 1.32)
    check("間に別のキーを挟んだら連続押しにならない", e3.isEmpty && e4.isEmpty)
}

do {
    var t = defaultTracker()
    // Caps Lock などの割り当てキーから来たイベントでは反応しない
    _ = t.modifierDown(keyCode: rcmd, ownMask: cmdBit, otherModifiersMask: 0, isRemapped: true, now: 1.00)
    _ = t.modifierUp(keyCode: rcmd, ownMask: cmdBit, isRemapped: true, now: 1.08)
    let e3 = t.modifierDown(keyCode: rcmd, ownMask: cmdBit, otherModifiersMask: 0, isRemapped: false, now: 1.20)
    let e4 = t.modifierUp(keyCode: rcmd, ownMask: cmdBit, isRemapped: false, now: 1.28)
    check("割り当て元キー（Caps Lock）の押下は1回数えに含めない", e3.isEmpty && e4.isEmpty)
}

do {
    // Shift＋右Command の2回押し：Shift を離して押し直すやり方でも通る
    var t = Tracker()
    t.configure([.init(action: .email, group: gEmail, count: 2)])
    _ = t.modifierDown(keyCode: lshift, ownMask: shiftBit, otherModifiersMask: 0, isRemapped: false, now: 1.00)
    _ = t.modifierDown(keyCode: rcmd, ownMask: cmdBit, otherModifiersMask: shiftBit, isRemapped: false, now: 1.04)
    _ = t.modifierUp(keyCode: rcmd, ownMask: cmdBit, isRemapped: false, now: 1.10)
    _ = t.modifierUp(keyCode: lshift, ownMask: shiftBit, isRemapped: false, now: 1.12)
    _ = t.modifierDown(keyCode: lshift, ownMask: shiftBit, otherModifiersMask: 0, isRemapped: false, now: 1.24)
    _ = t.modifierDown(keyCode: rcmd, ownMask: cmdBit, otherModifiersMask: shiftBit, isRemapped: false, now: 1.28)
    let eUp = t.modifierUp(keyCode: rcmd, ownMask: cmdBit, isRemapped: false, now: 1.34)
    check("Shift＋右Command ×2：途中で Shift を押し直しても発火する",
          eUp.contains(.init(action: .email, phase: .tap)))
}

do {
    // 3回連続押しと、同じキーの2回・3回の見分け
    var t = Tracker()
    t.configure([
        .init(action: .normal, group: gNormal, count: 2),
        .init(action: .paste, group: gNormal, count: 3),
    ])
    // 2回で止めて待つ → normal が発火
    _ = t.modifierDown(keyCode: rcmd, ownMask: cmdBit, otherModifiersMask: 0, isRemapped: false, now: 1.00)
    _ = t.modifierUp(keyCode: rcmd, ownMask: cmdBit, isRemapped: false, now: 1.06)
    _ = t.modifierDown(keyCode: rcmd, ownMask: cmdBit, otherModifiersMask: 0, isRemapped: false, now: 1.20)
    let e2Up = t.modifierUp(keyCode: rcmd, ownMask: cmdBit, isRemapped: false, now: 1.26)
    check("3回押しも登録があるときは2回目の直後は保留する", !e2Up.contains(.init(action: .normal, phase: .tap)) && t.pendingTap != nil)
    let flushed = t.flushPending(now: 1.70)
    check("3回目が来なければ保留後に2回押しが発火する", flushed == [.init(action: .normal, phase: .tap)])

    // 続けて3回押す → 2回押しは取り消され、3回目に即 paste が発火
    _ = t.modifierDown(keyCode: rcmd, ownMask: cmdBit, otherModifiersMask: 0, isRemapped: false, now: 3.00)
    _ = t.modifierUp(keyCode: rcmd, ownMask: cmdBit, isRemapped: false, now: 3.06)
    _ = t.modifierDown(keyCode: rcmd, ownMask: cmdBit, otherModifiersMask: 0, isRemapped: false, now: 3.18)
    _ = t.modifierUp(keyCode: rcmd, ownMask: cmdBit, isRemapped: false, now: 3.24)
    _ = t.modifierDown(keyCode: rcmd, ownMask: cmdBit, otherModifiersMask: 0, isRemapped: false, now: 3.36)
    let e3Up = t.modifierUp(keyCode: rcmd, ownMask: cmdBit, isRemapped: false, now: 3.42)
    check("3回連続で押したら2回押しを飛ばして3回押しが発火する",
          e3Up.contains(.init(action: .paste, phase: .tap)) && t.pendingTap == nil)
}

do {
    // Carbon ホットキー（Option+Space ×2）
    let gOptSpace = Tracker.GroupID(isModifierOnly: false, keyCode: 49, modifierMask: optBit)
    var t = Tracker()
    t.configure([.init(action: .normal, group: gOptSpace, count: 2)])
    let c1 = t.carbonDown(group: gOptSpace, now: 1.00)
    let r1 = t.carbonRepeatCheck(group: gOptSpace, now: 1.05)
    let u1 = t.carbonUp(group: gOptSpace, now: 1.08)
    check("Carbon キー2回設定：1回目と押しっぱなしでは発火しない", c1.isEmpty && r1.isEmpty && u1.isEmpty)
    let c2 = t.carbonDown(group: gOptSpace, now: 1.25)
    let u2 = t.carbonUp(group: gOptSpace, now: 1.32)
    check("Carbon キー2回設定：2回目の押下で即 .down + .tap、離して .up",
          c2 == [.init(action: .normal, phase: .down), .init(action: .normal, phase: .tap)]
          && u2 == [.init(action: .normal, phase: .up)])
}

print(ng == 0 ? "すべて合格" : "不合格 \(ng)件")
exit(ng == 0 ? 0 : 1)

extension HotKeyTapTracker {
    /// 押しっぱなしで carbonDown が重ねて届いた場合の確認用ヘルパー。
    mutating func carbonRepeatCheck(group: GroupID, now: TimeInterval) -> [Event] {
        carbonDown(group: group, now: now)
    }
}
