// Draws the Lapa app icon: a leaf whose veins are an indented outline.
// Run through scripts/make-icon.sh, which compiles this and packs Lapa.icns.
import AppKit

let green = NSColor(srgbRed: 0x2E / 255.0, green: 0x7D / 255.0, blue: 0x4F / 255.0, alpha: 1)
let paperTop = NSColor(srgbRed: 0xFA / 255.0, green: 0xF8 / 255.0, blue: 0xF2 / 255.0, alpha: 1)
let paperBottom = NSColor(srgbRed: 0xEC / 255.0, green: 0xE7 / 255.0, blue: 0xDB / 255.0, alpha: 1)

/// The mark is designed on a 256 grid with the origin at the top left.
/// `simple` is the two-bullet version for the smallest sizes.
func drawMark(in c: CGContext, simple: Bool) {
    let leaf = CGMutablePath()
    leaf.move(to: CGPoint(x: 40, y: 36))
    leaf.addCurve(to: CGPoint(x: 208, y: 208), control1: CGPoint(x: 112, y: 44), control2: CGPoint(x: 222, y: 84))
    leaf.addCurve(to: CGPoint(x: 40, y: 36), control1: CGPoint(x: 84, y: 222), control2: CGPoint(x: 44, y: 112))
    leaf.closeSubpath()

    c.beginTransparencyLayer(auxiliaryInfo: nil)
    c.setFillColor(green.cgColor)
    c.setStrokeColor(green.cgColor)
    c.addPath(leaf)
    c.fillPath()
    c.setLineCap(.round)
    c.setLineWidth(simple ? 16 : 12)
    c.move(to: CGPoint(x: 206, y: 206))
    c.addLine(to: CGPoint(x: 236, y: 236))
    c.strokePath()

    // The outline is cut out of the leaf, so whatever is behind shows through.
    c.setBlendMode(.destinationOut)
    c.setFillColor(NSColor.black.cgColor)
    c.setStrokeColor(NSColor.black.cgColor)
    let rows: [(dot: CGFloat, y: CGFloat, from: CGFloat, to: CGFloat)] = simple
        ? [(86, 100, 112, 150), (118, 150, 144, 184)]
        : [(82, 88, 104, 146), (108, 126, 130, 176), (134, 164, 156, 182)]
    let radius: CGFloat = simple ? 12 : 9
    c.setLineWidth(simple ? 14 : 10)
    for row in rows {
        c.fillEllipse(in: CGRect(x: row.dot - radius, y: row.y - radius, width: radius * 2, height: radius * 2))
        c.move(to: CGPoint(x: row.from, y: row.y))
        c.addLine(to: CGPoint(x: row.to, y: row.y))
        c.strokePath()
    }
    c.endTransparencyLayer()
}

/// One icon image, `pixels` on a side: a paper tile with the mark on it.
func icon(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    let c = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    let scale = CGFloat(pixels) / 1024
    c.translateBy(x: 0, y: CGFloat(pixels))       // top-left origin, like the design grid
    c.scaleBy(x: scale, y: -scale)

    // Apple's icon grid: an 824 point tile centred on a 1024 canvas.
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 22 * scale, color: NSColor.black.withAlphaComponent(0.28).cgColor)
    c.addPath(tile)
    c.setFillColor(paperBottom.cgColor)
    c.fillPath()
    c.restoreGState()
    c.saveGState()
    c.addPath(tile)
    c.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [paperTop.cgColor, paperBottom.cgColor] as CFArray, locations: [0, 1])!
    c.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 100), end: CGPoint(x: 0, y: 924), options: [])
    c.restoreGState()

    // The mark fills about 60% of the tile, centred on its own middle (138, 136 on the 256 grid).
    let simple = pixels <= 32
    let size: CGFloat = simple ? 2.9 : 2.55
    c.translateBy(x: 512 - 138 * size, y: 512 - 136 * size)
    c.scaleBy(x: size, y: size)
    drawMark(in: c, simple: simple)
    return rep.representation(using: .png, properties: [:])!
}

/// The bare mark on a transparent square, for a README or a web page.
func mark(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    let c = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    let scale = CGFloat(pixels) / 276
    c.translateBy(x: 0, y: CGFloat(pixels))
    c.scaleBy(x: scale, y: -scale)
    drawMark(in: c, simple: false)
    return rep.representation(using: .png, properties: [:])!
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Lapa.iconset")
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for (points, factor) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let name = "icon_\(points)x\(points)\(factor == 2 ? "@2x" : "").png"
    try icon(pixels: points * factor).write(to: out.appendingPathComponent(name))
}
if CommandLine.arguments.count > 2 {
    try mark(pixels: 512).write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
}
