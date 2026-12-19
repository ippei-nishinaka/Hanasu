import Foundation

/// メインスレッドで呼ばれるコールバック（Timer、NSEvent のモニター、Carbon のホットキー、通知）から、
/// MainActor の処理をそのまま呼ぶ。
/// `MainActor.assumeIsolated` は実行時に今の executor を確かめるが、メニューの操作中（入れ子のランループ）に
/// その確認の中で落ちたことがある（2026-12-05、HUD のマウスの見張りの Timer で EXC_BAD_ACCESS）。
/// ここでは「メインスレッドか」だけを確かめて呼ぶ。
func onMain(_ body: @MainActor () -> Void) {
    if Thread.isMainThread {
        withoutActuallyEscaping(body) { b in unsafeBitCast(b, to: (() -> Void).self)() }
    } else {
        DispatchQueue.main.sync { body() }
    }
}
