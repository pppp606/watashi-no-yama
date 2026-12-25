// 「私の山」アプリアイコン（1024px）を書き出す：swift design/make-icon.swift <出力先.png>
// シリーズ共通の型：白地に、太いペンで一筆書きした黒い線だけ。角丸はiOSがかける
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.png"
let size = 1024
let s = CGFloat(size) / 120 // デザインは 120×120 の座標で描いている

// ICON_LAYER=1 のときは線だけを透明な地に描く（Icon Composer 形式 App/AppIcon.icon の層。白地は icon.json の fill で塗る）
let layerOnly = ProcessInfo.processInfo.environment["ICON_LAYER"] == "1"
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: (layerOnly ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast).rawValue)!
ctx.translateBy(x: 0, y: CGFloat(size)); ctx.scaleBy(x: 1, y: -1) // SVG と同じ上向きの座標
if !layerOnly {
    ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
}

// 山：M14 90 C 24 70, 33 52, 41 40 C 45 34, 50 35, 52 44 C 54 54, 55 63, 60 61 C 66 57, 70 31, 78 22 C 84 15, 89 23, 91 36 C 94 55, 98 74, 106 88
let p = CGMutablePath()
func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }
p.move(to: pt(14, 90))
p.addCurve(to: pt(41, 40), control1: pt(24, 70), control2: pt(33, 52))
p.addCurve(to: pt(52, 44), control1: pt(45, 34), control2: pt(50, 35))
p.addCurve(to: pt(60, 61), control1: pt(54, 54), control2: pt(55, 63))
p.addCurve(to: pt(78, 22), control1: pt(66, 57), control2: pt(70, 31))
p.addCurve(to: pt(91, 36), control1: pt(84, 15), control2: pt(89, 23))
p.addCurve(to: pt(106, 88), control1: pt(94, 55), control2: pt(98, 74))

ctx.addPath(p)
ctx.setStrokeColor(CGColor(srgbRed: 0x14/255, green: 0x14/255, blue: 0x14/255, alpha: 1))
ctx.setLineWidth(13 * s)
ctx.setLineCap(.round); ctx.setLineJoin(.round)
ctx.strokePath()

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
