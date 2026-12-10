// Render the XynxPix Pro app icon to a 1024×1024 PNG with CoreGraphics.
//   swift scripts/make-icon.swift <out.png>
// A rounded-rect (macOS safe-area inset) with a diagonal indigo→magenta
// gradient and a white "sparkle" (auto-enhance) glyph, plus a small second one.

import Foundation
import CoreGraphics
import ImageIO

let outPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"
let S = 1024.0

let cs = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8,
                          bytesPerRow: 0, space: cs,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
    fatalError("cannot create context")
}

// Rounded-rect background with macOS-style padding.
let margin = S * 0.085
let rect = CGRect(x: margin, y: margin, width: S - 2 * margin, height: S - 2 * margin)
let radius = rect.width * 0.2237
let bg = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

ctx.saveGState()
ctx.addPath(bg)
ctx.clip()
let colors = [CGColor(red: 0.30, green: 0.20, blue: 0.86, alpha: 1),
              CGColor(red: 0.55, green: 0.22, blue: 0.80, alpha: 1),
              CGColor(red: 0.92, green: 0.28, blue: 0.47, alpha: 1)] as CFArray
let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0, 0.5, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: rect.minX, y: rect.maxY),
                       end: CGPoint(x: rect.maxX, y: rect.minY), options: [])
ctx.restoreGState()

// A 4-point sparkle: outer points at N/E/S/W (radius R), inner at the
// diagonals (radius r), connected with straight edges → concave star.
func sparkle(_ cx: Double, _ cy: Double, _ R: Double, _ r: Double) -> CGPath {
    let p = CGMutablePath()
    for k in 0..<8 {
        let a = -Double.pi / 2 + Double(k) * Double.pi / 4
        let rad = (k % 2 == 0) ? R : r
        let x = cx + rad * cos(a), y = cy + rad * sin(a)
        if k == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
    }
    p.closeSubpath()
    return p
}

// Main sparkle, slightly left/low; small accent top-right.
ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
ctx.addPath(sparkle(S * 0.44, S * 0.47, S * 0.30, S * 0.085))
ctx.fillPath()

ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.92))
ctx.addPath(sparkle(S * 0.71, S * 0.70, S * 0.11, S * 0.032))
ctx.fillPath()

guard let img = ctx.makeImage(),
      let dest = CGImageDestinationCreateWithURL(
        URL(fileURLWithPath: outPath) as CFURL, "public.png" as CFString, 1, nil) else {
    fatalError("cannot encode PNG")
}
CGImageDestinationAddImage(dest, img, nil)
guard CGImageDestinationFinalize(dest) else { fatalError("cannot write \(outPath)") }
print("wrote \(outPath)")
