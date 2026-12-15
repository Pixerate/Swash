// Exports the layers of brand/swash-avatar-layered.psd into Swash/AppIcon.icon/Assets.
//
//   swift scripts/app-icon-layers.swift [brand/swash-avatar-layered.psd] [Swash/AppIcon.icon/Assets]
//
// Writes five 1024 × 1024 PNGs, one per Icon Composer layer (docs/APP_ICON.md §6):
//   Background.png  the "Background" layer
//   Glows.png       every "Glow — …" layer added together (Photoshop's Linear Dodge),
//                   stored so `plus-lighter` in icon.json adds the same light
//   Flourish.png    the "Flourish" layer
//   S.png           the "S" layer
//   Cubes.png       every "Cube N" layer, composited normally
// Hidden layers (the flattened reference) are skipped. Only 8-bit RGB PSDs with raw
// or RLE channel data are read, which is what Photoshop writes for this file.

import AppKit

let arguments = CommandLine.arguments
let psdPath = arguments.count > 1 ? arguments[1] : "brand/swash-avatar-layered.psd"
let outputPath = arguments.count > 2 ? arguments[2] : "Swash/AppIcon.icon/Assets"

struct PSDLayer {
    var name = ""
    var top = 0, left = 0, bottom = 0, right = 0
    var channels: [(id: Int, length: Int)] = []
    var blendMode = ""
    var hidden = false
    var isGroupMarker = false
    var pixels: [Int: [UInt8]] = [:]
    var width: Int { right - left }
    var height: Int { bottom - top }
}

struct Reader {
    let bytes: [UInt8]
    var offset = 0
    mutating func u8() -> Int { defer { offset += 1 }; return Int(bytes[offset]) }
    mutating func u16() -> Int { defer { offset += 2 }; return Int(bytes[offset]) << 8 | Int(bytes[offset + 1]) }
    mutating func i16() -> Int { let value = u16(); return value >= 0x8000 ? value - 0x10000 : value }
    mutating func u32() -> Int {
        defer { offset += 4 }
        return Int(bytes[offset]) << 24 | Int(bytes[offset + 1]) << 16 | Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
    }
    mutating func i32() -> Int { let value = u32(); return value >= 0x8000_0000 ? value - 0x1_0000_0000 : value }
    mutating func string(_ count: Int) -> String {
        defer { offset += count }
        return String(bytes: bytes[offset..<offset + count], encoding: .macOSRoman) ?? ""
    }
}

func readLayers(_ path: String) -> (width: Int, height: Int, layers: [PSDLayer]) {
    var r = Reader(bytes: [UInt8](try! Data(contentsOf: URL(fileURLWithPath: path))))
    precondition(r.string(4) == "8BPS" && r.u16() == 1, "\(path) is not a PSD file")
    r.offset += 6
    _ = r.u16()
    let height = r.u32(), width = r.u32()
    precondition(r.u16() == 8 && r.u16() == 3, "Only 8-bit RGB PSDs are supported")
    r.offset += r.u32() // colour mode data
    r.offset += r.u32() // image resources
    _ = r.u32() // layer and mask information length
    _ = r.u32() // layer info length
    let count = abs(r.i16())
    var layers: [PSDLayer] = []
    for _ in 0..<count {
        var layer = PSDLayer()
        layer.top = r.i32(); layer.left = r.i32(); layer.bottom = r.i32(); layer.right = r.i32()
        for _ in 0..<r.u16() { layer.channels.append((r.i16(), r.u32())) }
        _ = r.string(4)
        layer.blendMode = r.string(4)
        _ = r.u8() // opacity
        _ = r.u8() // clipping
        layer.hidden = r.u8() & 2 != 0
        r.offset += 1
        let extraLength = r.u32()
        let extraEnd = r.offset + extraLength
        r.offset += r.u32() // layer mask
        r.offset += r.u32() // blending ranges
        let nameLength = r.u8()
        layer.name = r.string(nameLength)
        r.offset += (nameLength + 4) / 4 * 4 - nameLength - 1
        while r.offset < extraEnd - 12 {
            let signature = r.string(4)
            guard signature == "8BIM" || signature == "8B64" else { break }
            let key = r.string(4), length = r.u32(), start = r.offset
            if key == "luni" {
                let characters = r.u32()
                var units: [UInt16] = []
                for _ in 0..<characters { units.append(UInt16(r.u16())) }
                layer.name = String(decoding: units, as: UTF16.self)
            }
            if key == "lsct" { layer.isGroupMarker = true }
            r.offset = start + (length + 1) / 2 * 2
        }
        r.offset = extraEnd
        layers.append(layer)
    }
    for index in layers.indices {
        let (w, h) = (layers[index].width, layers[index].height)
        for channel in layers[index].channels {
            let start = r.offset
            defer { r.offset = start + channel.length }
            let compression = r.u16()
            guard w > 0, h > 0, channel.id >= -1 else { continue }
            var pixels = [UInt8](repeating: 0, count: w * h)
            switch compression {
            case 0:
                for i in 0..<(w * h) { pixels[i] = UInt8(r.u8()) }
            case 1:
                var rowLengths: [Int] = []
                for _ in 0..<h { rowLengths.append(r.u16()) }
                for row in 0..<h {
                    let end = r.offset + rowLengths[row]
                    var x = 0
                    while r.offset < end {
                        let n = r.u8()
                        if n < 128 {
                            for _ in 0...n { let v = UInt8(r.u8()); if x < w { pixels[row * w + x] = v }; x += 1 }
                        } else if n > 128 {
                            let v = UInt8(r.u8())
                            for _ in 0..<(257 - n) { if x < w { pixels[row * w + x] = v }; x += 1 }
                        }
                    }
                    r.offset = end
                }
            default:
                fatalError("Layer \"\(layers[index].name)\" uses unsupported compression \(compression)")
            }
            layers[index].pixels[channel.id] = pixels
        }
    }
    return (width, height, layers)
}

/// Premultiplied RGBA, 0...1, on the full canvas.
struct Canvas {
    let width: Int, height: Int
    var rgba: [Double]
    init(width: Int, height: Int) { self.width = width; self.height = height; rgba = .init(repeating: 0, count: width * height * 4) }

    /// Calls `body` with each canvas pixel index and the layer's straight (unpremultiplied) RGBA.
    func forEachPixel(of layer: PSDLayer, _ body: (Int, Double, Double, Double, Double) -> Void) {
        guard let r = layer.pixels[0], let g = layer.pixels[1], let b = layer.pixels[2] else { return }
        let alpha = layer.pixels[-1]
        for y in 0..<layer.height {
            for x in 0..<layer.width {
                let cx = x + layer.left, cy = y + layer.top
                guard cx >= 0, cy >= 0, cx < width, cy < height else { continue }
                let s = y * layer.width + x
                body(cy * width + cx, Double(r[s]) / 255, Double(g[s]) / 255, Double(b[s]) / 255, Double(alpha?[s] ?? 255) / 255)
            }
        }
    }

    mutating func sourceOver(_ layer: PSDLayer) {
        forEachPixel(of: layer) { i, r, g, b, a in
            let o = i * 4
            rgba[o] = r * a + rgba[o] * (1 - a)
            rgba[o + 1] = g * a + rgba[o + 1] * (1 - a)
            rgba[o + 2] = b * a + rgba[o + 2] * (1 - a)
            rgba[o + 3] = a + rgba[o + 3] * (1 - a)
        }
    }

    /// Linear Dodge (Add): sums the layer's premultiplied colour.
    mutating func add(_ layer: PSDLayer) {
        forEachPixel(of: layer) { i, r, g, b, a in
            let o = i * 4
            rgba[o] += r * a; rgba[o + 1] += g * a; rgba[o + 2] += b * a
        }
    }

    /// For added light: alpha is the brightest channel, colour is the light divided by it,
    /// so `plus-lighter` (dst + colour × alpha) adds exactly the summed light.
    mutating func makeAdditive() {
        for i in 0..<(width * height) {
            let o = i * 4
            let r = min(1, rgba[o]), g = min(1, rgba[o + 1]), b = min(1, rgba[o + 2])
            let a = max(r, g, b)
            rgba[o] = r; rgba[o + 1] = g; rgba[o + 2] = b; rgba[o + 3] = a < 0.002 ? 0 : a
        }
    }

    func write(_ path: String) {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bitmapFormat: .alphaNonpremultiplied,
            bytesPerRow: width * 4, bitsPerPixel: 32
        )!
        let data = rep.bitmapData!
        for i in 0..<(width * height) {
            let o = i * 4, a = rgba[o + 3]
            guard a > 0 else { continue }
            for c in 0..<3 { data[o + c] = UInt8((min(1, rgba[o + c] / a) * 255).rounded()) }
            data[o + 3] = UInt8((a * 255).rounded())
        }
        let png = rep.representation(using: .png, properties: [:])!
        try! png.write(to: URL(fileURLWithPath: path))
        print("Wrote \(path)")
    }
}

let psd = readLayers(psdPath)
let visible = psd.layers.filter { !$0.hidden && !$0.isGroupMarker && $0.width > 0 && $0.height > 0 }
func layer(_ name: String) -> PSDLayer {
    guard let match = visible.first(where: { $0.name == name }) else { fatalError("No visible layer named \"\(name)\"") }
    return match
}
try! FileManager.default.createDirectory(atPath: outputPath, withIntermediateDirectories: true)
let blank = Canvas(width: psd.width, height: psd.height)

for name in ["Background", "Flourish", "S"] {
    var canvas = blank
    canvas.sourceOver(layer(name))
    canvas.write("\(outputPath)/\(name).png")
}

var glows = blank
let glowLayers = visible.filter { $0.name.hasPrefix("Glow") }
precondition(!glowLayers.isEmpty && glowLayers.allSatisfy { $0.blendMode == "lddg" }, "Expected Linear Dodge glow layers")
glowLayers.forEach { glows.add($0) }
glows.makeAdditive()
glows.write("\(outputPath)/Glows.png")

var cubes = blank
// PSD layer records run bottom to top, so compositing in order keeps the stacking.
visible.filter { $0.name.hasPrefix("Cube ") }.forEach { cubes.sourceOver($0) }
cubes.write("\(outputPath)/Cubes.png")
