import AppKit
// Kikitori のアイコン：角の丸い四角（藍色→青緑のグラデーション）の上に、白い声の波形。
let size: CGFloat = 1024
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext
// macOS のアイコンの形（余白 100px、角の半径 185px）
let inset: CGFloat = 100
let rect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let path = CGPath(roundedRect: rect, cornerWidth: 185, cornerHeight: 185, transform: nil)
// 影
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
ctx.addPath(path); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
ctx.restoreGState()
// 背景のグラデーション
ctx.saveGState()
ctx.addPath(path); ctx.clip()
let colors = [NSColor(calibratedRed: 0.20, green: 0.22, blue: 0.62, alpha: 1).cgColor,
              NSColor(calibratedRed: 0.10, green: 0.62, blue: 0.70, alpha: 1).cgColor] as CFArray
let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: rect.minX, y: rect.maxY), end: CGPoint(x: rect.maxX, y: rect.minY), options: [])
// 上の方を少し明るく
let shine = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                       colors: [NSColor.white.withAlphaComponent(0.18).cgColor, NSColor.white.withAlphaComponent(0).cgColor] as CFArray,
                       locations: [0, 1])!
ctx.drawLinearGradient(shine, start: CGPoint(x: 0, y: rect.maxY), end: CGPoint(x: 0, y: rect.midY), options: [])
// 声の波形（9本の棒、中央が高い）
let heights: [CGFloat] = [0.16, 0.30, 0.48, 0.66, 0.80, 0.62, 0.44, 0.28, 0.14]
let barW: CGFloat = 46, gap: CGFloat = 30
let total = CGFloat(heights.count) * barW + CGFloat(heights.count - 1) * gap
var x = size / 2 - total / 2
ctx.setFillColor(NSColor.white.cgColor)
for h in heights {
    let bh = (size - inset * 2) * h
    let bar = CGRect(x: x, y: size / 2 - bh / 2, width: barW, height: bh)
    ctx.addPath(CGPath(roundedRect: bar, cornerWidth: barW / 2, cornerHeight: barW / 2, transform: nil))
    ctx.fillPath()
    x += barW + gap
}
ctx.restoreGState()
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
