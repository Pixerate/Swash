#!/usr/bin/env swift
// Draws the writing partner's mode symbols as custom SF Symbols, one idea growing into the next:
//   SwashPartnerOff        a pen nib: you write on your own
//   SwashPartnerCopyedit   the Swash mark: the S and its swash, in the brand's calligraphic stroke
//   SwashPartnerGhostwrite a ghost whose hem trails into a swirl: it writes with you
//   SwashPartnerPaused     the mark with pause bars
// The pen and ghost use the weight of a Regular system symbol, with round ends, so they sit
// beside Apple's symbols in toolbars and menus. Each is a symbol template (the Regular weight, at each
// scale) in Swash/Assets.xcassets, so it scales, sits on the text baseline and takes the tint.
// Run from the repo root: swift scripts/make_partner_symbols.swift [preview.png]
import AppKit

// MARK: - Shapes, in a 100×100 box, y down

/// The stroke weight of a Regular symbol, in box units.
let weight: CGFloat = 8

func stroked(_ path: CGPath, width: CGFloat = weight) -> CGPath {
    path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 4)
}

func polyline(_ points: [CGPoint]) -> CGPath {
    let path = CGMutablePath()
    path.addLines(between: points)
    return path
}

/// Points along a spiral around `centre`, from `start` to `end` radians (y down, so increasing
/// angles turn clockwise), its radius going from `r0` to `r1`.
func spiral(_ centre: CGPoint, from start: CGFloat, to end: CGFloat, r0: CGFloat, r1: CGFloat, steps: Int = 48) -> [CGPoint] {
    (0...steps).map { i in
        let t = CGFloat(i) / CGFloat(steps)
        let a = start + (end - start) * t
        let r = r0 + (r1 - r0) * t
        return CGPoint(x: centre.x + r * cos(a), y: centre.y + r * sin(a))
    }
}

/// Points along a cubic Bézier.
func bezier(_ p0: CGPoint, _ c1: CGPoint, _ c2: CGPoint, _ p3: CGPoint, steps: Int = 24) -> [CGPoint] {
    (0...steps).map { i in
        let t = CGFloat(i) / CGFloat(steps), u = 1 - t
        let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
        return CGPoint(x: a * p0.x + b * c1.x + c * c2.x + d * p3.x,
                       y: a * p0.y + b * c1.y + c * c2.y + d * p3.y)
    }
}

/// A fountain pen nib, tip to the lower left like the system's pencil, its grip joined on.
func penNib() -> CGPath {
    let nib = CGMutablePath()
    nib.move(to: CGPoint(x: 0, y: 44))
    nib.addCurve(to: CGPoint(x: -16, y: 4), control1: CGPoint(x: -6, y: 30), control2: CGPoint(x: -16, y: 16))
    nib.addLine(to: CGPoint(x: -16, y: -10))
    nib.addLine(to: CGPoint(x: 16, y: -10))
    nib.addLine(to: CGPoint(x: 16, y: 4))
    nib.addCurve(to: CGPoint(x: 0, y: 44), control1: CGPoint(x: 16, y: 16), control2: CGPoint(x: 6, y: 30))
    nib.closeSubpath()
    let grip = polyline([CGPoint(x: -16, y: -10), CGPoint(x: -16, y: -40), CGPoint(x: 16, y: -40), CGPoint(x: 16, y: -10)])
    var shape = stroked(nib).union(stroked(grip)).union(stroked(polyline([CGPoint(x: 0, y: 14), CGPoint(x: 0, y: 34)]), width: 6))
        .union(CGPath(ellipseIn: CGRect(x: -4, y: 3, width: 8, height: 8), transform: nil))
    var t = CGAffineTransform(translationX: 50, y: 50).rotated(by: .pi / 4)
    shape = shape.copy(using: &t)!
    return shape
}
/// A calligraphic stroke along `points`: broad across a 45° pen angle, thin along it, tapering to
/// points at both ends, as the brand's swash stroke.
func calligraphic(_ points: [CGPoint], width: CGFloat, contrast: CGFloat = 0.5, taper: CGFloat = 0.22) -> CGPath {
    var left: [CGPoint] = [], right: [CGPoint] = []
    let n = points.count
    for i in 0..<n {
        let a = points[max(0, i - 1)], b = points[min(n - 1, i + 1)]
        let dx = b.x - a.x, dy = b.y - a.y
        let len = max(0.0001, (dx * dx + dy * dy).squareRoot())
        let tx = dx / len, ty = dy / len
        let angle = atan2(ty, tx)
        let pen = abs(sin(angle - .pi / 4))
        let t = CGFloat(i) / CGFloat(n - 1)
        let ends = min(1, min(t, 1 - t) / taper)
        let w = width * (1 - contrast + contrast * pen) * (0.18 + 0.82 * ends.squareRoot())
        left.append(CGPoint(x: points[i].x - ty * w / 2, y: points[i].y + tx * w / 2))
        right.append(CGPoint(x: points[i].x + ty * w / 2, y: points[i].y - tx * w / 2))
    }
    let path = CGMutablePath()
    path.addLines(between: left + right.reversed())
    path.closeSubpath()
    return path.union(CGPath(rect: .zero, transform: nil))
}

/// The whole mark: the S and its swash, in the calligraphic stroke.
func markLines() -> ([CGPoint], [CGPoint]) {
    let s = bezier(CGPoint(x: 68, y: 21), CGPoint(x: 63, y: 13), CGPoint(x: 56, y: 10), CGPoint(x: 49, y: 10))
        + bezier(CGPoint(x: 49, y: 10), CGPoint(x: 37, y: 10), CGPoint(x: 30, y: 17), CGPoint(x: 30, y: 27)).dropFirst()
        + bezier(CGPoint(x: 30, y: 27), CGPoint(x: 30, y: 39), CGPoint(x: 41, y: 43), CGPoint(x: 50, y: 48)).dropFirst()
        + bezier(CGPoint(x: 50, y: 48), CGPoint(x: 59, y: 53), CGPoint(x: 70, y: 57), CGPoint(x: 70, y: 69)).dropFirst()
        + bezier(CGPoint(x: 70, y: 69), CGPoint(x: 70, y: 81), CGPoint(x: 60, y: 88), CGPoint(x: 49, y: 88)).dropFirst()
        + bezier(CGPoint(x: 49, y: 88), CGPoint(x: 40, y: 88), CGPoint(x: 32, y: 84), CGPoint(x: 27, y: 77)).dropFirst()
    let swash = bezier(CGPoint(x: 44, y: 97), CGPoint(x: 22, y: 98), CGPoint(x: 6, y: 88), CGPoint(x: 6, y: 72))
        + bezier(CGPoint(x: 6, y: 72), CGPoint(x: 6, y: 58), CGPoint(x: 20, y: 50), CGPoint(x: 36, y: 50)).dropFirst()
        + bezier(CGPoint(x: 36, y: 50), CGPoint(x: 54, y: 50), CGPoint(x: 64, y: 62), CGPoint(x: 78, y: 60)).dropFirst()
        + bezier(CGPoint(x: 78, y: 60), CGPoint(x: 86, y: 58), CGPoint(x: 91, y: 52), CGPoint(x: 90, y: 44)).dropFirst()
    return (s, swash)
}

/// The Swash mark, in the calligraphic stroke: the S and its swash loop, without the icon's
/// pixels, which only clutter it at this size.
func swashMark() -> CGPath {
    let (letter, swash) = markLines()
    return calligraphic(letter, width: 14, taper: 0.12).union(calligraphic(swash, width: 9))
}

/// A ghost, its hem trailing into a swirl.
func ghost() -> CGPath {
    let body = CGMutablePath()
    body.move(to: CGPoint(x: 18, y: 86))
    body.addLine(to: CGPoint(x: 18, y: 42))
    body.addArc(center: CGPoint(x: 44, y: 40), radius: 26, startAngle: .pi, endAngle: 0, clockwise: false)
    body.addLine(to: CGPoint(x: 70, y: 56))
    let outline = stroked(body)
    // The hem: from the left side's foot a wave along the bottom, up into a curl on the right
    let hem = bezier(CGPoint(x: 18, y: 86), CGPoint(x: 28, y: 76), CGPoint(x: 36, y: 92), CGPoint(x: 48, y: 82))
        + bezier(CGPoint(x: 48, y: 82), CGPoint(x: 58, y: 74), CGPoint(x: 64, y: 86), CGPoint(x: 77, y: 83))
    let curl = spiral(CGPoint(x: 83, y: 70), from: .pi * 0.6, to: -.pi * 1.25, r0: 14, r1: 5.5)
    let tail = stroked(polyline(hem + curl))
    let eyes = CGPath(ellipseIn: CGRect(x: 32, y: 33, width: 8, height: 11), transform: nil)
        .union(CGPath(ellipseIn: CGRect(x: 48, y: 33, width: 8, height: 11), transform: nil))
    return outline.union(tail).union(eyes)
}

/// Pause bars in the top right, and the clearance cut around them.
func withPauseBars(_ base: CGPath) -> CGPath {
    let bars = stroked(polyline([CGPoint(x: 82, y: 4), CGPoint(x: 82, y: 24)]))
        .union(stroked(polyline([CGPoint(x: 96, y: 4), CGPoint(x: 96, y: 24)])))
    let clearance = CGPath(roundedRect: CGRect(x: 73, y: -6, width: 40, height: 38), cornerWidth: 8, cornerHeight: 8, transform: nil)
    return base.subtracting(clearance).union(bars)
}

func symbol(_ name: String) -> CGPath {
    switch name {
    case "SwashPartnerOff": return penNib()
    case "SwashPartnerCopyedit": return swashMark()
    case "SwashPartnerGhostwrite": return ghost()
    default: return withPauseBars(swashMark())
    }
}

// MARK: - Symbol template

/// SVG path data for `path`, in template units: the 100-unit box drawn `scale` units per unit at `origin`.
func svgPathData(_ path: CGPath, scale: CGFloat, origin: CGPoint) -> String {
    func f(_ v: CGFloat) -> String { String(format: "%.3f", v) }
    func pt(_ p: CGPoint) -> String { "\(f(origin.x + p.x * scale)) \(f(origin.y + p.y * scale))" }
    var d = ""
    path.applyWithBlock { element in
        let e = element.pointee
        switch e.type {
        case .moveToPoint: d += "M\(pt(e.points[0])) "
        case .addLineToPoint: d += "L\(pt(e.points[0])) "
        case .addQuadCurveToPoint: d += "Q\(pt(e.points[0])) \(pt(e.points[1])) "
        case .addCurveToPoint: d += "C\(pt(e.points[0])) \(pt(e.points[1])) \(pt(e.points[2])) "
        case .closeSubpath: d += "Z "
        @unknown default: break
        }
    }
    return d.trimmingCharacters(in: .whitespaces)
}

/// A version 3 symbol template with the Regular weight at each scale (AppKit asks for every scale
/// and stops the app if one is missing); the other weights are worked out from them.
func template(for path: CGPath) -> String {
    // Each scale's glyph is the 100-unit box drawn `scale` units per unit, centred on the cap
    // height (70.459 units) like a system symbol. Small is about 0.84 of medium, large about 1.29.
    struct Variant { var id: String; var baseline: CGFloat; var scale: CGFloat; var left: CGFloat }
    let variants = [
        Variant(id: "S", baseline: 696, scale: 0.88, left: 1391),
        Variant(id: "M", baseline: 1126, scale: 1.04, left: 1391),
        Variant(id: "L", baseline: 1556, scale: 1.34, left: 1391),
    ]
    var margins = ""
    var glyphs = ""
    for v in variants {
        let height = 100 * v.scale
        let centre = v.baseline - 70.459 / 2
        let origin = CGPoint(x: v.left, y: centre - height / 2)
        let right = v.left + 100 * v.scale
        margins += """
          <line id="left-margin-Regular-\(v.id)" style="fill:none;stroke:#00AEEF;stroke-width:0.5;opacity:1.0;" x1="\(v.left)" x2="\(v.left)" y1="\(v.baseline - 95)" y2="\(v.baseline + 24)"/>
          <line id="right-margin-Regular-\(v.id)" style="fill:none;stroke:#00AEEF;stroke-width:0.5;opacity:1.0;" x1="\(right)" x2="\(right)" y1="\(v.baseline - 95)" y2="\(v.baseline + 24)"/>

        """
        glyphs += """
          <g id="Regular-\(v.id)">
           <path d="\(svgPathData(path, scale: v.scale, origin: origin))"/>
          </g>

        """
    }
    return """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" "http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd">
    <!--Generated by scripts/make_partner_symbols.swift-->
    <svg version="1.1" xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="3300" height="2200">
     <!--glyph: "", point size: 100.0, font version: "", template writer version: "Swash"-->
     <g id="Notes">
      <rect height="2200" id="artboard" style="fill:white;opacity:1" width="3300" x="0" y="0"/>
      <text style="stroke:none;fill:black;font-family:sans-serif;font-size:13;" transform="matrix(1 0 0 1 263 322)">Regular</text>
      <text style="stroke:none;fill:black;font-family:sans-serif;font-size:13;" transform="matrix(1 0 0 1 263 1953)">Template v.3.0</text>
     </g>
     <g id="Guides">
      <line id="Baseline-S" style="fill:none;stroke:#27AAE1;opacity:1;stroke-width:0.5;" x1="263" x2="3036" y1="696" y2="696"/>
      <line id="Capline-S" style="fill:none;stroke:#27AAE1;opacity:1;stroke-width:0.5;" x1="263" x2="3036" y1="625.541" y2="625.541"/>
      <line id="Baseline-M" style="fill:none;stroke:#27AAE1;opacity:1;stroke-width:0.5;" x1="263" x2="3036" y1="1126" y2="1126"/>
      <line id="Capline-M" style="fill:none;stroke:#27AAE1;opacity:1;stroke-width:0.5;" x1="263" x2="3036" y1="1055.54" y2="1055.54"/>
      <line id="Baseline-L" style="fill:none;stroke:#27AAE1;opacity:1;stroke-width:0.5;" x1="263" x2="3036" y1="1556" y2="1556"/>
      <line id="Capline-L" style="fill:none;stroke:#27AAE1;opacity:1;stroke-width:0.5;" x1="263" x2="3036" y1="1485.54" y2="1485.54"/>
    \(margins) </g>
     <g id="Symbols">
    \(glyphs) </g>
    </svg>

    """
}

let names = ["SwashPartnerOff", "SwashPartnerCopyedit", "SwashPartnerGhostwrite", "SwashPartnerPaused"]
let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
for name in names {
    let setURL = root.appendingPathComponent("Swash/Assets.xcassets/\(name).symbolset")
    try FileManager.default.createDirectory(at: setURL, withIntermediateDirectories: true)
    try template(for: symbol(name)).write(to: setURL.appendingPathComponent("\(name).svg"), atomically: true, encoding: .utf8)
    let contents = """
    {
      "info" : {
        "author" : "xcode",
        "version" : 1
      },
      "symbols" : [
        {
          "filename" : "\(name).svg",
          "idiom" : "universal"
        }
      ]
    }

    """
    try contents.write(to: setURL.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
}

// Optional preview: each symbol large, then at 16 px beside the system symbols it sits with
if CommandLine.arguments.count > 1 {
    let cell: CGFloat = 220
    let width = Int(cell) * names.count
    let height = 320
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    for (i, name) in names.enumerated() {
        let path = symbol(name)
        for (size, y) in [(CGFloat(180), CGFloat(120)), (CGFloat(32), CGFloat(40)), (CGFloat(16), CGFloat(48))] {
            ctx.saveGState()
            let x = CGFloat(i) * cell + (size == 180 ? 20 : (size == 32 ? 40 : 120))
            ctx.translateBy(x: x, y: y + size)
            ctx.scaleBy(x: size / 100, y: -size / 100)
            ctx.addPath(path)
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fillPath()
            ctx.restoreGState()
        }
    }
    NSGraphicsContext.current = nil
    try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
}
