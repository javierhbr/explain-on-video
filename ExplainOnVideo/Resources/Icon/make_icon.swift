// Draws the ExplainOnVideo app icon at 1024×1024.
// Usage: swift make_icon.swift <output.png>
import AppKit

let size: CGFloat = 1024
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
// Work in top-left coordinates.
ctx.translateBy(x: 0, y: size)
ctx.scaleBy(x: 1, y: -1)

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func gradient(_ colors: [CGColor], _ locations: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: locations)!
}

/// Superellipse |x/a|^n + |y/b|^n = 1 (the app's bubble shape).
func superellipse(_ rect: CGRect, _ n: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let a = rect.width / 2, b = rect.height / 2
    for i in 0...360 {
        let t = CGFloat(i) / 360 * 2 * .pi
        let c = cos(t), s = sin(t)
        let p = CGPoint(x: rect.midX + a * copysign(pow(abs(c), 2 / n), c),
                        y: rect.midY + b * copysign(pow(abs(s), 2 / n), s))
        i == 0 ? path.move(to: p) : path.addLine(to: p)
    }
    path.closeSubpath()
    return path
}

// MARK: Tile (macOS icon grid: 824 pt body inside 1024 canvas)

let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)
let tile = superellipse(tileRect, 5.0)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 18), blur: 36, color: rgb(0x1A0B4A, 0.45))
ctx.addPath(tile); ctx.setFillColor(rgb(0x4B3BE0)); ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(tile); ctx.clip()
ctx.drawLinearGradient(gradient([rgb(0x5A5CFF), rgb(0x6B3FE6), rgb(0xB23AD6)], [0, 0.5, 1]),
                       start: CGPoint(x: 140, y: 120), end: CGPoint(x: 900, y: 920), options: [])
// Soft top glow.
ctx.drawRadialGradient(gradient([rgb(0xFFFFFF, 0.28), rgb(0xFFFFFF, 0)], [0, 1]),
                       startCenter: CGPoint(x: 420, y: 150), startRadius: 0,
                       endCenter: CGPoint(x: 420, y: 150), endRadius: 560, options: [])
ctx.restoreGState()

// MARK: Screen

let screen = CGRect(x: 268, y: 262, width: 520, height: 370)
let screenPath = CGPath(roundedRect: screen, cornerWidth: 40, cornerHeight: 40, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 14), blur: 30, color: rgb(0x220E66, 0.35))
ctx.addPath(screenPath); ctx.setFillColor(rgb(0xFFFFFF)); ctx.fillPath()
ctx.restoreGState()

// Title bar dots.
for (i, color) in [rgb(0xFF6B6B), rgb(0xFFC94A), rgb(0x4CD38A)].enumerated() {
    ctx.setFillColor(color)
    ctx.fillEllipse(in: CGRect(x: screen.minX + 34 + CGFloat(i) * 30, y: screen.minY + 30, width: 18, height: 18))
}
// Slide content: heading and text lines.
ctx.setFillColor(rgb(0x6B4FE8, 0.9))
ctx.addPath(CGPath(roundedRect: CGRect(x: screen.minX + 210, y: screen.minY + 92, width: 250, height: 30),
                   cornerWidth: 15, cornerHeight: 15, transform: nil)); ctx.fillPath()
ctx.setFillColor(rgb(0xD9D3F7))
for (i, width) in [270.0, 230.0, 180.0].enumerated() {
    ctx.addPath(CGPath(roundedRect: CGRect(x: screen.minX + 210, y: screen.minY + 152 + CGFloat(i) * 46,
                                           width: width, height: 20),
                       cornerWidth: 10, cornerHeight: 10, transform: nil))
    ctx.fillPath()
}

// Record dot with glow.
let rec = CGPoint(x: screen.maxX - 52, y: screen.minY + 39)
ctx.drawRadialGradient(gradient([rgb(0xFF3B5C, 0.45), rgb(0xFF3B5C, 0)], [0, 1]),
                       startCenter: rec, startRadius: 0, endCenter: rec, endRadius: 40, options: [])
ctx.setFillColor(rgb(0xFF3B5C))
ctx.fillEllipse(in: CGRect(x: rec.x - 16, y: rec.y - 16, width: 32, height: 32))

// MARK: Microphone level bars (bottom right)

let barHeights: [CGFloat] = [56, 104, 150, 104, 56]
let barWidth: CGFloat = 26, barGap: CGFloat = 20
let barsCenter = CGPoint(x: 676, y: 742)
let barsWidth = CGFloat(barHeights.count) * barWidth + CGFloat(barHeights.count - 1) * barGap
for (i, height) in barHeights.enumerated() {
    let x = barsCenter.x - barsWidth / 2 + CGFloat(i) * (barWidth + barGap)
    ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: barsCenter.y - height / 2, width: barWidth, height: height),
                       cornerWidth: barWidth / 2, cornerHeight: barWidth / 2, transform: nil))
}
ctx.setFillColor(rgb(0xFFFFFF, 0.85))
ctx.fillPath()

// MARK: Camera bubble

let bubbleRect = CGRect(x: 178, y: 486, width: 330, height: 300)
let bubble = superellipse(bubbleRect, 2.7)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 16), blur: 34, color: rgb(0x1A0B4A, 0.5))
ctx.addPath(bubble); ctx.setFillColor(rgb(0xFFFFFF)); ctx.fillPath()
ctx.restoreGState()

// Inside: warm backdrop and a person.
ctx.saveGState()
ctx.addPath(bubble); ctx.clip()
ctx.drawLinearGradient(gradient([rgb(0xFFE3C2), rgb(0xF6C6E6), rgb(0xC9C2FF)], [0, 0.55, 1]),
                       start: CGPoint(x: bubbleRect.minX, y: bubbleRect.minY),
                       end: CGPoint(x: bubbleRect.maxX, y: bubbleRect.maxY), options: [])
let person = rgb(0x3A2A9E, 0.92)
ctx.setFillColor(person)
let headR: CGFloat = 54
ctx.fillEllipse(in: CGRect(x: bubbleRect.midX - headR, y: bubbleRect.minY + 78, width: headR * 2, height: headR * 2))
ctx.addPath(CGPath(roundedRect: CGRect(x: bubbleRect.midX - 112, y: bubbleRect.minY + 206, width: 224, height: 160),
                   cornerWidth: 100, cornerHeight: 90, transform: nil))
ctx.fillPath()
ctx.restoreGState()

// Gradient border: yellow → pink → violet.
ctx.saveGState()
ctx.addPath(superellipse(bubbleRect.insetBy(dx: 8, dy: 8), 2.7))
ctx.setLineWidth(18)
ctx.replacePathWithStrokedPath()
ctx.clip()
ctx.drawLinearGradient(gradient([rgb(0xFFD23F), rgb(0xFF5FA2), rgb(0x8A5CFF)], [0, 0.5, 1]),
                       start: CGPoint(x: bubbleRect.minX, y: bubbleRect.maxY),
                       end: CGPoint(x: bubbleRect.maxX, y: bubbleRect.minY), options: [])
ctx.restoreGState()

let image = ctx.makeImage()!
let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
try png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
