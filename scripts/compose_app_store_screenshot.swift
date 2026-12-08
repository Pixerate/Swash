// Composes one Mac App Store screenshot: a captured Swash window on a brand background with a
// headline and a line of text, at 2880×1800 (16:10, an accepted Mac size).
// Usage: swift compose_app_store_screenshot.swift <window.png> <output.png> <headline> <subhead> [headline.png]
// With headline.png (from render_app_store_headline.swift: the words with Flair's ribbon curl, at
// twice size), that picture stands in for the plain headline.
import AppKit

let args = CommandLine.arguments
guard args.count == 5 || args.count == 6, let window = NSImage(contentsOfFile: args[1]) else {
    FileHandle.standardError.write("usage: compose_app_store_screenshot.swift <window.png> <output.png> <headline> <subhead> [headline.png]\n".data(using: .utf8)!)
    exit(1)
}
let outputPath = args[2], headline = args[3], subhead = args[4]
let width = 2880, height = 1800

func color(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { exit(1) }
rep.size = NSSize(width: width, height: height)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let canvas = NSRect(x: 0, y: 0, width: width, height: height)

// Brand colours (docs/BRAND.md, site/src/styles/global.css): the dark page and surface as the
// obsidian base, glows in the accent gradient (pink → fuchsia → violet → indigo), and a few
// pixel-square speckles, the rounded square from the icon (corner radius about 28% of its side).
let page = color(0x0D061A), surface = color(0x1A0B2E)
let pink = color(0xEC4899), fuchsia = color(0xE12AFB), violet = color(0x8E51FF), indigo = color(0x4338CA)
NSGradient(colors: [page, surface])!.draw(in: canvas, angle: 90)
func glow(_ c: NSColor, _ alpha: CGFloat, at p: NSPoint, radius: CGFloat) {
    NSGradient(colors: [c.withAlphaComponent(alpha), c.withAlphaComponent(0)])!
        .draw(fromCenter: p, radius: 0, toCenter: p, radius: radius, options: [])
}
glow(fuchsia, 0.34, at: NSPoint(x: 2350, y: 1700), radius: 1250)
glow(pink, 0.18, at: NSPoint(x: 1500, y: 1900), radius: 900)
glow(violet, 0.30, at: NSPoint(x: 400, y: 300), radius: 1200)
glow(indigo, 0.30, at: NSPoint(x: 1400, y: -200), radius: 1100)
let speckles: [(x: CGFloat, y: CGFloat, side: CGFloat, color: NSColor, alpha: CGFloat)] = [
    (210, 1560, 34, pink, 0.85), (300, 1480, 20, fuchsia, 0.7), (150, 1420, 14, violet, 0.6),
    (2600, 1560, 30, fuchsia, 0.85), (2700, 1470, 18, violet, 0.7), (2520, 1440, 12, pink, 0.6),
    (180, 260, 22, violet, 0.6), (2690, 300, 26, indigo, 0.7), (2620, 220, 14, fuchsia, 0.55),
]
for s in speckles {
    s.color.withAlphaComponent(s.alpha).setFill()
    NSBezierPath(roundedRect: NSRect(x: s.x, y: s.y, width: s.side, height: s.side),
                 xRadius: s.side * 0.28, yRadius: s.side * 0.28).fill()
}

// Headline and subhead, centred at the top.
let centred = NSMutableParagraphStyle()
centred.alignment = .center
if args.count == 6, let ribbon = NSImageRep(contentsOfFile: args[5]) {
    // Rendered at twice size, the words' middle at the picture's middle.
    let w = CGFloat(ribbon.pixelsWide) / 2, h = CGFloat(ribbon.pixelsHigh) / 2
    ribbon.draw(in: NSRect(x: (CGFloat(width) - w) / 2, y: CGFloat(height) - 228 - h / 2, width: w, height: h),
                from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
} else {
    let headlineFont = NSFont(name: "New York", size: 120) ?? NSFont.systemFont(ofSize: 120, weight: .semibold)
    NSAttributedString(string: headline, attributes: [
        .font: headlineFont, .foregroundColor: color(0xF4EEFB), .paragraphStyle: centred
    ]).draw(in: NSRect(x: 160, y: height - 320, width: width - 320, height: 170))
}
NSAttributedString(string: subhead, attributes: [
    .font: NSFont.systemFont(ofSize: 56, weight: .regular),
    .foregroundColor: color(0xA99CBD), .paragraphStyle: centred
]).draw(in: NSRect(x: 260, y: height - 430, width: width - 520, height: 90))

// The window, scaled to fit below the text, with a shadow.
let maxSize = NSSize(width: 2400, height: 1300)
let scale = min(maxSize.width / window.size.width, maxSize.height / window.size.height)
let size = NSSize(width: window.size.width * scale, height: window.size.height * scale)
let frame = NSRect(x: (CGFloat(width) - size.width) / 2, y: 60, width: size.width, height: size.height)
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.55)
shadow.shadowBlurRadius = 80
shadow.shadowOffset = NSSize(width: 0, height: -30)
NSGraphicsContext.saveGraphicsState()
shadow.set()
window.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1)
NSGraphicsContext.restoreGraphicsState()

NSGraphicsContext.restoreGraphicsState()
// App Store Connect rejects screenshots with an alpha channel, so flatten to RGB JPEG-free PNG.
guard let cg = rep.cgImage,
      let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { exit(1) }
ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
guard let flat = ctx.makeImage(),
      let png = NSBitmapImageRep(cgImage: flat).representation(using: .png, properties: [:]) else { exit(1) }
try png.write(to: URL(fileURLWithPath: outputPath))
print("Wrote \(outputPath)")
