import AppKit
// Usage: gen <out.png> <width> <height> <layer: back|middle|front|flat>
let a = CommandLine.arguments
let out = a[1], W = Int(a[2])!, H = Int(a[3])!, layer = a[4]
let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let w = CGFloat(W), h = CGFloat(H)
let red = CGColor(srgbRed: 0.94, green: 0.196, blue: 0.169, alpha: 1)
func back() {
    let g = CGGradient(colorsSpace: nil, colors: [CGColor(srgbRed: 1.0, green: 0.36, blue: 0.30, alpha: 1), red,
                                                   CGColor(srgbRed: 0.78, green: 0.10, blue: 0.10, alpha: 1)] as CFArray,
                       locations: [0, 0.55, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: h), end: CGPoint(x: 0, y: 0), options: [])
}
// Artwork scales with the shorter side, matching the 1024pt icon (screen 640x460, radius 132).
let unit = min(w, h) / 1024 * (W > Int(Double(H) * 2) ? 0.8 : 1.0)
let sw = 640 * unit, sh = 460 * unit
let screen = CGRect(x: (w - sw) / 2, y: (h - sh) / 2, width: sw, height: sh)
func middle() {
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * unit), blur: 40 * unit, color: CGColor(gray: 0, alpha: 0.25))
    ctx.addPath(CGPath(roundedRect: screen, cornerWidth: 132 * unit, cornerHeight: 132 * unit, transform: nil))
    ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fillPath()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
}
func front() {
    let cx = w / 2, cy = h / 2
    let p = CGMutablePath()
    p.move(to: CGPoint(x: cx - 60 * unit, y: cy + 94 * unit))
    p.addLine(to: CGPoint(x: cx - 60 * unit, y: cy - 94 * unit))
    p.addLine(to: CGPoint(x: cx + 100 * unit, y: cy))
    p.closeSubpath()
    ctx.addPath(p); ctx.setFillColor(red); ctx.setStrokeColor(red)
    ctx.setLineWidth(56 * unit); ctx.setLineJoin(.round); ctx.drawPath(using: .fillStroke)
}
switch layer {
case "back": back()
case "middle": middle()
case "front": front()
default: back(); middle(); front()
}
let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
