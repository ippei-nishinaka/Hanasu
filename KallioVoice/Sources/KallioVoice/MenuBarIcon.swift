import AppKit

/// メニューバーのアイコン（Issue #6）。卓上のマイク（丸い頭にグリル、つば、胴、短い脚、丸い台）を描く。
/// SF Symbols の `mic`（U字の支え）だと macOS のマイクの表示と見分けがつかなかったので（2026-12-03）、
/// 卓上の USB マイクの形を自前で描いて、マイクらしさと見分けやすさを両立させる。
/// 座標は 18×18 の升目で書き、ベクターのまま描くので Retina でもにじまない。
enum MenuBarIcon {
    static let side: CGFloat = 18

    /// 待機中：マイク。テンプレート画像にして、メニューバーの明るさに合わせて色を変えてもらう。
    static func idle() -> NSImage {
        let image = mic(size: side, color: .black)
        image.isTemplate = true
        image.accessibilityDescription = "KallioVoice"
        return image
    }

    /// 聞き取り中：赤い丸に白いマイク。色をそのまま描く
    /// （contentTintColor で赤くすると、暗いメニューバーの上で黒くつぶれた）。
    static func recording() -> NSImage {
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
            mic(size: 13, color: .white).draw(in: rect.insetBy(dx: 2.5, dy: 2.5))
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "KallioVoice 聞き取り中"
        return image
    }

    /// 確定中：丸で囲んだマイク。テンプレート画像。
    static func finishing() -> NSImage {
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setStroke()
            let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
            ring.lineWidth = 1.2
            ring.stroke()
            mic(size: 12, color: .black).draw(in: rect.insetBy(dx: 3, dy: 3))
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "KallioVoice 確定中"
        return image
    }

    /// マイクの形。グリルの横の切れ目は、塗ったあとに透明で抜く（下に何があっても抜けた所が透ける）。
    static func mic(size: CGFloat, color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
            let s = size / side
            func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
                NSRect(x: x * s, y: y * s, width: w * s, height: h * s)
            }
            func rounded(_ rect: NSRect, _ radius: CGFloat) -> NSBezierPath {
                NSBezierPath(roundedRect: rect, xRadius: radius * s, yRadius: radius * s)
            }
            // 最初は頭・胴の幅を 6.5 にしたが、メニューバーでは細くて見にくかったので 9 に広げ、
            // 脚・台も太くし、グリルの切れ目は3本から2本に減らした（2026-12-17）。
            let body = NSBezierPath()
            body.append(rounded(r(3.5, 0.5, 11, 2), 1))              // 台
            body.append(NSBezierPath(rect: r(7.7, 2, 2.6, 3)))       // 脚
            body.append(rounded(r(4.5, 4.5, 9, 7), 3.5))             // 胴（下が丸い）
            body.append(NSBezierPath(rect: r(4.5, 8, 9, 3)))
            body.append(rounded(r(3.5, 10, 11, 2), 0.8))             // つば
            body.append(rounded(r(4.5, 8.5, 9, 9), 4.5))             // 頭（上が丸い。下はつばと胴に隠れる）
            color.setFill()
            body.fill()

            guard let context = NSGraphicsContext.current else { return true }
            context.compositingOperation = .destinationOut
            for y: CGFloat in [13.0, 14.9] {                         // グリル
                rounded(r(6.5, y, 5, 1), 0.5).fill()
            }
            context.compositingOperation = .sourceOver
            return true
        }
    }
}
