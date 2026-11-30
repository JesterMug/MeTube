import AppKit
// Apple TV's icon background and Top Shelf pictures, in the app icon's colours (AppIcon.icon).
// Usage: tv-icon-layers <out.png> <width> <height> <back|shelf>
let a = CommandLine.arguments
let out = a[1], w = CGFloat(Int(a[2])!), h = CGFloat(Int(a[3])!), layer = a[4]
let ctx = CGContext(data: nil, width: Int(w), height: Int(h), bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}
let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [color(0xC3A6FF), color(0x7E57F2)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: h), end: .zero, options: [])
if layer == "shelf" {
    // The icon's own artwork (its SVGs, 1024 points square), about nine tenths of the picture's height.
    let s = h * 0.894 / 1024, left = (w - 1024 * s) / 2, top = h * 0.068
    func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
        CGRect(x: left + x * s, y: h - top - (y + height) * s, width: width * s, height: height * s)
    }
    func rounded(_ rect: CGRect, _ radius: CGFloat, _ fill: CGColor) {
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius * s, cornerHeight: radius * s, transform: nil))
        ctx.setFillColor(fill)
        ctx.fillPath()
    }
    rounded(rect(300, 240, 500, 360), 96, color(0xFFFFFF, 0.4))
    ctx.setShadow(offset: CGSize(width: 0, height: -14 * s), blur: 50 * s, color: color(0x2A1463, 0.35))
    rounded(rect(224, 350, 560, 400), 110, color(0xFFFFFF))
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: left + x * s, y: h - top - y * s) }
    ctx.move(to: point(452, 472)); ctx.addLine(to: point(452, 628)); ctx.addLine(to: point(586, 550)); ctx.closePath()
    ctx.setFillColor(color(0xFF453B)); ctx.setStrokeColor(color(0xFF453B))
    ctx.setLineWidth(56 * s); ctx.setLineJoin(.round); ctx.drawPath(using: .fillStroke)
}
try! NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
