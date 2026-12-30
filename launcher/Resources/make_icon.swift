// The app's icon, drawn: swift launcher/Resources/make_icon.swift <out.png>. Original, nothing from the game.
import AppKit

let n: CGFloat = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let g = NSGraphicsContext.current!.cgContext
func rgb(_ r: CGFloat, _ gr: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(red: r, green: gr, blue: b, alpha: a) }
func round(_ r: CGRect, _ c: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: c, cornerHeight: c, transform: nil) }
func fade(_ colors: [CGColor]) -> CGGradient { CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: nil)! }

// Wall.
g.addPath(round(CGRect(x: 100, y: 100, width: 824, height: 824), 186)); g.clip()
g.setFillColor(rgb(0.09, 0.07, 0.08)); g.fill(CGRect(x: 0, y: 0, width: n, height: n))
var seed: UInt64 = 11
for row in 0..<14 {
    for col in -1..<7 {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        let v = CGFloat((seed >> 33) % 100) / 100
        g.setFillColor(rgb(0.30 + 0.10 * v, 0.15 + 0.05 * v, 0.13 + 0.05 * v))
        g.addPath(round(CGRect(x: 100 + CGFloat(col) * 168 + (row % 2 == 0 ? 0 : 84) + 4, y: 100 + CGFloat(row) * 60 + 4, width: 160, height: 52), 5)); g.fillPath()
    }
}
// The sprayed cloud, with drips.
g.drawRadialGradient(fade([rgb(1, 0.62, 0.10), rgb(1, 0.45, 0.05, 0.85), rgb(1, 0.35, 0, 0)]), startCenter: CGPoint(x: 400, y: 640), startRadius: 0,
                     endCenter: CGPoint(x: 400, y: 640), endRadius: 360, options: [])
g.setFillColor(rgb(1, 0.55, 0.08))
for (x, w, len) in [(270.0, 26.0, 250.0), (350.0, 18.0, 360.0), (430.0, 30.0, 290.0), (505.0, 16.0, 200.0)] as [(CGFloat, CGFloat, CGFloat)] {
    g.addPath(round(CGRect(x: x, y: 600 - len, width: w, height: len), w / 2)); g.fillPath()
}
// The can.
g.saveGState()
g.translateBy(x: 690, y: 430); g.rotate(by: 0.28)
g.setShadow(offset: CGSize(width: -14, height: -18), blur: 40, color: rgb(0, 0, 0, 0.7))
g.beginTransparencyLayer(auxiliaryInfo: nil)
func metal(_ r: CGRect, _ c: CGFloat, _ colors: [CGColor]) {
    g.saveGState(); g.addPath(round(r, c)); g.clip()
    g.drawLinearGradient(fade(colors), start: CGPoint(x: r.minX, y: 0), end: CGPoint(x: r.maxX, y: 0), options: []); g.restoreGState()
}
metal(CGRect(x: -115, y: -270, width: 230, height: 420), 30, [rgb(0.55, 0.56, 0.6), rgb(0.97, 0.97, 1), rgb(0.72, 0.73, 0.77), rgb(0.42, 0.43, 0.47)])
metal(CGRect(x: -115, y: -200, width: 230, height: 270), 0, [rgb(0.75, 0.28, 0.02), rgb(1, 0.68, 0.18), rgb(1, 0.5, 0.08), rgb(0.6, 0.2, 0)])
metal(CGRect(x: -88, y: 140, width: 176, height: 44), 18, [rgb(0.45, 0.46, 0.5), rgb(0.9, 0.9, 0.94), rgb(0.4, 0.4, 0.45)])
metal(CGRect(x: -42, y: 178, width: 84, height: 74), 16, [rgb(0.8, 0.8, 0.8), rgb(1, 1, 1), rgb(0.7, 0.7, 0.7)])
g.setFillColor(rgb(0.1, 0.1, 0.1)); g.fillEllipse(in: CGRect(x: -36, y: 206, width: 20, height: 20))
g.setFillColor(rgb(1, 1, 1, 0.95))  // an arrow: up
g.move(to: CGPoint(x: 0, y: 40)); g.addLine(to: CGPoint(x: 78, y: -50)); g.addLine(to: CGPoint(x: 32, y: -50)); g.addLine(to: CGPoint(x: 32, y: -165))
g.addLine(to: CGPoint(x: -32, y: -165)); g.addLine(to: CGPoint(x: -32, y: -50)); g.addLine(to: CGPoint(x: -78, y: -50)); g.closePath(); g.fillPath()
g.endTransparencyLayer(); g.restoreGState()
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
