#!/usr/bin/env swift
// Draws the menu bar icon (#320): the Swash mark (the S, its swash loop and two pixel squares)
// simplified for 16 pt, as a template PDF for Swash/Assets.xcassets/MenuBarIcon.imageset.
// Run from the repo root: swift scripts/make_menubar_icon.swift [preview.png]
import AppKit

/// The mark in a 100×100 box, y down.
func drawMark(in ctx: CGContext) {
    ctx.setFillColor(NSColor.black.cgColor)
    ctx.setStrokeColor(NSColor.black.cgColor)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    // The S
    let s = CGMutablePath()
    s.move(to: CGPoint(x: 68, y: 21))
    s.addCurve(to: CGPoint(x: 49, y: 10), control1: CGPoint(x: 63, y: 13), control2: CGPoint(x: 56, y: 10))
    s.addCurve(to: CGPoint(x: 30, y: 27), control1: CGPoint(x: 37, y: 10), control2: CGPoint(x: 30, y: 17))
    s.addCurve(to: CGPoint(x: 50, y: 48), control1: CGPoint(x: 30, y: 39), control2: CGPoint(x: 41, y: 43))
    s.addCurve(to: CGPoint(x: 70, y: 69), control1: CGPoint(x: 59, y: 53), control2: CGPoint(x: 70, y: 57))
    s.addCurve(to: CGPoint(x: 49, y: 88), control1: CGPoint(x: 70, y: 81), control2: CGPoint(x: 60, y: 88))
    s.addCurve(to: CGPoint(x: 27, y: 77), control1: CGPoint(x: 40, y: 88), control2: CGPoint(x: 32, y: 84))
    ctx.addPath(s)
    ctx.setLineWidth(11)
    ctx.strokePath()

    // The swash: a loop out to the lower left, back through the S, ending in a hook at the right
    let swash = CGMutablePath()
    swash.move(to: CGPoint(x: 44, y: 97))
    swash.addCurve(to: CGPoint(x: 6, y: 72), control1: CGPoint(x: 22, y: 98), control2: CGPoint(x: 6, y: 88))
    swash.addCurve(to: CGPoint(x: 36, y: 50), control1: CGPoint(x: 6, y: 58), control2: CGPoint(x: 20, y: 50))
    swash.addCurve(to: CGPoint(x: 78, y: 60), control1: CGPoint(x: 54, y: 50), control2: CGPoint(x: 64, y: 62))
    swash.addCurve(to: CGPoint(x: 90, y: 44), control1: CGPoint(x: 86, y: 58), control2: CGPoint(x: 91, y: 52))
    ctx.addPath(swash)
    ctx.setLineWidth(5)
    ctx.strokePath()

    // Two pixel squares, corner radius about 28% of the side (docs/BRAND.md)
    for (x, y, side) in [(80.0, 14.0, 11.0), (93.0, 2.0, 6.0)] {
        let rect = CGRect(x: x, y: y, width: side, height: side)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: side * 0.28, cornerHeight: side * 0.28, transform: nil))
        ctx.fillPath()
    }
}

/// Draws the mark into a `size`-point square, flipped so the 100-unit box is y down.
func render(_ ctx: CGContext, size: CGFloat) {
    ctx.saveGState()
    ctx.translateBy(x: 0, y: size)
    ctx.scaleBy(x: size / 100, y: -size / 100)
    drawMark(in: ctx)
    ctx.restoreGState()
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let setURL = root.appendingPathComponent("Swash/Assets.xcassets/MenuBarIcon.imageset")
try FileManager.default.createDirectory(at: setURL, withIntermediateDirectories: true)

// 18×18 pt canvas: the mark fills about 16 pt of it
let canvas: CGFloat = 18
var box = CGRect(x: 0, y: 0, width: canvas, height: canvas)
let pdfURL = setURL.appendingPathComponent("MenuBarIcon.pdf")
guard let pdf = CGContext(pdfURL as CFURL, mediaBox: &box, nil) else { fatalError("PDF context") }
pdf.beginPDFPage(nil)
pdf.translateBy(x: 1, y: 1)
render(pdf, size: canvas - 2)
pdf.endPDFPage()
pdf.closePDF()

let contents = """
{
  "images" : [
    {
      "filename" : "MenuBarIcon.pdf",
      "idiom" : "universal"
    }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  },
  "properties" : {
    "preserves-vector-representation" : true,
    "template-rendering-intent" : "template"
  }
}

"""
try contents.write(to: setURL.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)

// Optional preview: the mark at 400 px, and at 16 and 32 px (1× and 2×) on light and dark bars
if CommandLine.arguments.count > 1 {
    let width = 400 + 20 + 4 * 40
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 400, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let g = NSGraphicsContext(bitmapImageRep: rep)!
    let ctx = g.cgContext
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: 400))
    render(ctx, size: 400)
    for (i, dark) in [false, true].enumerated() {
        let x = CGFloat(420 + i * 80)
        ctx.setFillColor(dark ? NSColor(white: 0.15, alpha: 1).cgColor : NSColor(white: 0.92, alpha: 1).cgColor)
        ctx.fill(CGRect(x: x, y: 0, width: 80, height: 400))
        for (j, px) in [16.0, 32.0].enumerated() {
            ctx.saveGState()
            ctx.translateBy(x: x + 8, y: CGFloat(300 - j * 100))
            if dark {
                ctx.setBlendMode(.normal)
            }
            let tile = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(px), pixelsHigh: Int(px), bitsPerSample: 8,
                                        samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            let tg = NSGraphicsContext(bitmapImageRep: tile)!
            render(tg.cgContext, size: px)
            tg.flushGraphics()
            var image = tile.cgImage!
            if dark, let inverted = CIFilter(name: "CIColorInvert", parameters: [kCIInputImageKey: CIImage(cgImage: image)])?.outputImage {
                image = CIContext().createCGImage(inverted, from: inverted.extent)!
            }
            // Nearest-neighbour, scaled up 2× so the real pixels are visible
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: px * 2, height: px * 2))
            ctx.restoreGState()
        }
    }
    g.flushGraphics()
    try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
}
