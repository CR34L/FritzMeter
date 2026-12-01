// Renders the FritzMeter app icon: `swift assets/make_icon.swift assets/icon-1024.png`
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-1024.png"
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a) }
let cs = CGColorSpace(name: CGColorSpace.sRGB)!

// macOS icon grid: 824 px body centered on a 1024 canvas, corner radius ~185.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let shape = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

// Drop shadow + background gradient
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: rgb(0, 0, 0, 0.45))
ctx.addPath(shape); ctx.setFillColor(rgb(14, 20, 38)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(shape); ctx.clip()
let bg = CGGradient(colorsSpace: cs, colors: [rgb(33, 46, 84), rgb(12, 16, 32)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
// soft glow behind the gauge
let glow = CGGradient(colorsSpace: cs, colors: [rgb(70, 140, 255, 0.35), rgb(70, 140, 255, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 470), startRadius: 0,
                       endCenter: CGPoint(x: 512, y: 470), endRadius: 420, options: [])
ctx.restoreGState()

// Gauge arc: 220° sweep, gradient blue -> orange -> red, drawn as many short segments.
let center = CGPoint(x: 512, y: 470), radius: CGFloat = 300, width: CGFloat = 64
let start = CGFloat(200) * .pi / 180, end = CGFloat(-20) * .pi / 180
// track
ctx.setLineCap(.round); ctx.setLineWidth(width)
ctx.setStrokeColor(rgb(255, 255, 255, 0.08))
ctx.addArc(center: center, radius: radius, startAngle: start, endAngle: end, clockwise: true); ctx.strokePath()
func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
func arcColor(_ t: CGFloat) -> CGColor {
    let stops: [(CGFloat, (CGFloat, CGFloat, CGFloat))] = [(0, (60, 150, 255)), (0.55, (80, 220, 230)), (0.8, (255, 160, 40)), (1, (255, 70, 70))]
    for i in 0..<stops.count - 1 where t <= stops[i + 1].0 {
        let (t0, c0) = stops[i], (t1, c1) = stops[i + 1], k = (t - t0) / (t1 - t0)
        return rgb(lerp(c0.0, c1.0, k), lerp(c0.1, c1.1, k), lerp(c0.2, c1.2, k))
    }
    return rgb(255, 70, 70)
}
let fill: CGFloat = 0.78   // how far the gauge is "filled"
let steps = 300
ctx.setLineCap(.butt)
for i in 0..<steps {
    let t0 = CGFloat(i) / CGFloat(steps), t1 = CGFloat(i + 1) / CGFloat(steps)
    if t0 > fill { break }
    ctx.setStrokeColor(arcColor(t0))
    ctx.addArc(center: center, radius: radius, startAngle: lerp(start, end, t0), endAngle: lerp(start, end, min(t1 + 0.002, fill)), clockwise: true)
    ctx.strokePath()
}
// round caps at both ends of the filled part
for (t, a) in [(CGFloat(0), start), (fill, lerp(start, end, fill))] {
    ctx.setFillColor(arcColor(t))
    let p = CGPoint(x: center.x + cos(a) * radius, y: center.y + sin(a) * radius)
    ctx.fillEllipse(in: CGRect(x: p.x - width / 2, y: p.y - width / 2, width: width, height: width))
}
// tick marks
ctx.setStrokeColor(rgb(255, 255, 255, 0.35)); ctx.setLineWidth(10); ctx.setLineCap(.round)
for i in 0...10 {
    let a = lerp(start, end, CGFloat(i) / 10)
    let r0 = radius - width / 2 - 34, r1 = radius - width / 2 - (i % 5 == 0 ? 78 : 56)
    ctx.move(to: CGPoint(x: center.x + cos(a) * r0, y: center.y + sin(a) * r0))
    ctx.addLine(to: CGPoint(x: center.x + cos(a) * r1, y: center.y + sin(a) * r1))
}
ctx.strokePath()

// Up / down arrows in the middle
func arrow(x: CGFloat, up: Bool, color: CGColor) {
    let w: CGFloat = 92, h: CGFloat = 210, head: CGFloat = 92, shaft: CGFloat = 38
    let baseY: CGFloat = 330
    let p = CGMutablePath()
    if up {
        p.move(to: CGPoint(x: x - shaft / 2, y: baseY))
        p.addLine(to: CGPoint(x: x - shaft / 2, y: baseY + h - head))
        p.addLine(to: CGPoint(x: x - w, y: baseY + h - head))
        p.addLine(to: CGPoint(x: x, y: baseY + h))
        p.addLine(to: CGPoint(x: x + w, y: baseY + h - head))
        p.addLine(to: CGPoint(x: x + shaft / 2, y: baseY + h - head))
        p.addLine(to: CGPoint(x: x + shaft / 2, y: baseY))
    } else {
        p.move(to: CGPoint(x: x - shaft / 2, y: baseY + h))
        p.addLine(to: CGPoint(x: x - shaft / 2, y: baseY + head))
        p.addLine(to: CGPoint(x: x - w, y: baseY + head))
        p.addLine(to: CGPoint(x: x, y: baseY))
        p.addLine(to: CGPoint(x: x + w, y: baseY + head))
        p.addLine(to: CGPoint(x: x + shaft / 2, y: baseY + head))
        p.addLine(to: CGPoint(x: x + shaft / 2, y: baseY + h))
    }
    p.closeSubpath()
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 30, color: color.copy(alpha: 0.7))
    ctx.addPath(p); ctx.setFillColor(color); ctx.fillPath()
    ctx.restoreGState()
}
arrow(x: 432, up: true, color: rgb(255, 165, 50))
arrow(x: 592, up: false, color: rgb(70, 160, 255))

// subtle top highlight on the squircle
ctx.saveGState()
ctx.addPath(shape); ctx.clip()
let hl = CGGradient(colorsSpace: cs, colors: [rgb(255, 255, 255, 0.10), rgb(255, 255, 255, 0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(hl, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 640), options: [])
ctx.restoreGState()
ctx.addPath(shape); ctx.setStrokeColor(rgb(255, 255, 255, 0.10)); ctx.setLineWidth(3); ctx.strokePath()

NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote", out)
