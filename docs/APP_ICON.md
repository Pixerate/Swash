# App Icon Prompt & Generation Guide

This document records the brand palette, prompts, and rendering pipeline used to create the Swash app icon (`Swash/AppIcon.icon`, built from `brand/swash-avatar-layered.psd`; see §6), the older flat icon set (`Swash/Assets.xcassets/AppIcon.appiconset`) and social media avatar (`brand/swash-avatar-1024.png`), aligned with the Pixerate family visual identity (`JazzPaint/docs/APP_ICON.md`).

## 1. Pixerate Brand Palette

- **Background**: Deep obsidian-violet gradient (`#0D061A` to `#1A0B2E`)
- **Primary Fuchsia (`--primary`)**: `#C800DE` (light) / `#EE6BFF` (dark). The darker value is for light backgrounds, as in [BRAND.md](BRAND.md). `AccentColor` in the asset catalog is still the system default.
- **Glow Outline (`GlowOutline`)**: `#E12AFB` (`oklch(0.667 0.295 322.15)`)
- **Glow Shadow (`GlowShadow`)**: `#8E51FF` / `#7F22FE` (`oklch(0.606 0.25 292.717)`)
- **Swash / Pixel Gradient**: Hot pink (`#EC4899` / `#EE1D7E`) → electric fuchsia (`#E12AFB`) → luminous violet (`#8E51FF`) → electric indigo (`#4338CA`)

## 2. Subagent Brief

```text
Generate a 1024x1024 app icon for "Swash" (a macOS and iOS Markdown & writing app by Pixerate).

Visual brief:
- Style: Typical modern Apple macOS / iOS app icon aesthetic — tactile, dimensional, glossy 3D/vector-crafted object with rich lighting, subtle inner glow, smooth gradients, and clean silhouette.
- Subject: A bold, sculptural, glossy 3D calligraphic serif letter "S" intertwined with its graceful infinity-like looping typographic swash flourish, where the sweeping ends of the calligraphic swash flourish gracefully dissolve and scatter outward into crisp, floating, luminous rounded-square pixel blocks of varying sizes with glowing edges (echoing the Pixerate loose pixel motif).
- Brand Colours (from the Pixerate repo):
  - Background: Full-bleed rich dark obsidian-violet gradient (`#0D061A` to `#1A0B2E`, full square canvas with NO white border, NO transparent corners, and NO pre-cut rounded-rectangle frame inside the image — fill the entire 1024x1024 square edge-to-edge so iOS/macOS icon masks apply cleanly).
  - Swash & Pixels Palette: Pixerate's signature neon gradient — hot pink / rose (`#EC4899` / `#EE1D7E`), electric fuchsia (`#E12AFB` / `#EE6BFF` / `#C800DE`), luminous violet (`#8E51FF` / `#7F22FE`), and deep electric indigo (`#4338CA`).
- Composition: Centered, bold, uncluttered, instantly readable at both 1024px and small 16px/32px dock/home-screen sizes. No text label below the emblem.
```

## 3. Exact Image Generation Prompt

```text
Apple macOS and iOS app icon design for a modern Markdown writing app. Full-bleed edge-to-edge dark obsidian-violet gradient background (#0D061A to #1A0B2E), completely filling the 1:1 square canvas into all four 90-degree corners without rounded corner cutouts, borders, or squircle frames. In the center, a single bold, sculptural, tactile 3D calligraphic serif letter "S" intertwined with an elegant, sweeping infinity-like typographic swash flourish looping through its middle. The 3D calligraphic "S" and its sweeping swash flourish are rendered in glossy, luminous neon gradients of hot pink (#EC4899), electric fuchsia (#E12AFB), vibrant violet (#8E51FF), and deep electric indigo (#4338CA), with glass-like specular highlights and subtle inner bloom. The sweeping loop of the swash flourish gracefully dissolves and scatters outward into crisp, floating, luminous rounded-square pixel blocks of varying sizes with glowing edges. Clean, uncluttered iconic silhouette, centered, readable at small dock sizes, no fountain pen, no extra text wordmark.
```

## 4. Generating the iOS & macOS Asset Set

Xcode no longer uses these PNGs for the app icon: `Swash/AppIcon.icon` (§6) takes over, on every OS version (GOTCHAS #212). They stay for the README header and as flat artwork.


- **iOS (`icon_ios_1024.png`)**: Uses the 1024×1024 full-bleed opaque RGB PNG (`hasAlpha: no`).
- **macOS (`icon_16x16.png` through `icon_512x512@2x.png`)**: Framed to the Apple HIG macOS squircle grid (`824/1024` body, continuous corner radius `22.37%` of the body, specular inner border, and downward Dock drop shadow `dy = +10`, `radius = 16`, `opacity = 28%`):

```bash
swift -e '
import AppKit
import SwiftUI

@MainActor
func renderMacSquircle(nsImage: NSImage, px: Int) -> Data {
    let s = CGFloat(px)
    let body = s * (824.0 / 1024.0)
    let radius = body * 0.2237
    let shadowRadius = s * (16.0 / 1024.0)
    let shadowY = s * (10.0 / 1024.0)
    let borderWidth = max(0.5, s * (2.0 / 1024.0))

    let view = ZStack {
        Color.clear
        Image(nsImage: nsImage)
            .resizable()
            .interpolation(.high)
            .scaledToFill()
            .frame(width: body, height: body)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color(red: 0.93, green: 0.42, blue: 1.0).opacity(0.45),
                                Color.white.opacity(0.12),
                                Color(red: 0.56, green: 0.32, blue: 1.0).opacity(0.28)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: borderWidth
                    )
            )
            .shadow(color: .black.opacity(0.28), radius: shadowRadius, x: 0, y: shadowY)
    }
    .frame(width: s, height: s)

    let renderer = ImageRenderer(content: view)
    renderer.scale = 1.0
    guard let cgImage = renderer.cgImage else {
        fatalError("Failed to render at \(px)")
    }
    let rep = NSBitmapImageRep(cgImage: cgImage)
    rep.size = NSSize(width: s, height: s)
    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        fatalError("Failed to encode PNG")
    }
    return pngData
}

MainActor.assumeIsolated {
    let outDir = "Swash/Assets.xcassets/AppIcon.appiconset"
    let srcPath = "\(outDir)/icon_ios_1024.png"
    guard let nsImage = NSImage(contentsOfFile: srcPath) else {
        fatalError("Could not load \(srcPath)")
    }

    let macSizes: [(name: String, px: Int)] = [
        ("icon_16x16.png", 16),
        ("icon_16x16@2x.png", 32),
        ("icon_32x32.png", 32),
        ("icon_32x32@2x.png", 64),
        ("icon_128x128.png", 128),
        ("icon_128x128@2x.png", 256),
        ("icon_256x256.png", 256),
        ("icon_256x256@2x.png", 512),
        ("icon_512x512.png", 512),
        ("icon_512x512@2x.png", 1024)
    ]

    for item in macSizes {
        let pngData = renderMacSquircle(nsImage: nsImage, px: item.px)
        try! pngData.write(to: URL(fileURLWithPath: "\(outDir)/\(item.name)"))
    }
}
'
```

## 5. Social Media Avatar (`brand/swash-avatar-1024.png`)

- **Purpose**: 1024×1024 full-bleed PNG for social media profile avatars (X/Twitter, Discord, Instagram, GitHub, YouTube, TikTok). The artwork from `icon_ios_1024.png` is inset with extra background padding so the calligraphic "S", swash flourish, and glowing pixels stay comfortably inside circular avatar crops.
- **Generation**:

```bash
swift -e '
import AppKit
import CoreImage

let srcPath = "Swash/Assets.xcassets/AppIcon.appiconset/icon_ios_1024.png"
let outPath = "brand/swash-avatar-1024.png"
guard let ciInput = CIImage(contentsOf: URL(fileURLWithPath: srcPath)) else {
    fatalError("Could not load \(srcPath)")
}

let pad: CGFloat = 84
let trim: CGFloat = 16
let extent = ciInput.extent
let trimmed = ciInput.cropped(to: extent.insetBy(dx: trim, dy: trim))
let paddedExtent = CGRect(
    x: extent.origin.x - pad,
    y: extent.origin.y - pad,
    width: extent.width + pad * 2,
    height: extent.height + pad * 2
)

let bg = trimmed
    .clampedToExtent()
    .applyingGaussianBlur(sigma: 24)
    .cropped(to: paddedExtent)

let maskRect = trimmed.extent
let feather: CGFloat = 32
let maskImg = CIFilter(name: "CIRoundedRectangleGenerator", parameters: [
    "inputExtent": CIVector(cgRect: maskRect.insetBy(dx: feather, dy: feather)),
    "inputRadius": 24.0,
    "inputColor": CIColor.white
])!.outputImage!
    .applyingGaussianBlur(sigma: feather * 0.5)
    .cropped(to: paddedExtent)

let blended = CIFilter(name: "CIBlendWithMask", parameters: [
    kCIInputImageKey: trimmed,
    kCIInputBackgroundImageKey: bg,
    kCIInputMaskImageKey: maskImg
])!.outputImage!
    .cropped(to: paddedExtent)
    .transformed(by: CGAffineTransform(translationX: pad, y: pad))

let scale = 1024.0 / paddedExtent.width
let scaled = blended.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
let finalExtent = CGRect(x: 0, y: 0, width: 1024, height: 1024)

let context = CIContext()
guard let cgImage = context.createCGImage(scaled, from: finalExtent) else {
    fatalError("Failed to render \(outPath)")
}

let rep = NSBitmapImageRep(cgImage: cgImage)
rep.size = NSSize(width: 1024, height: 1024)
guard let pngData = rep.representation(using: .png, properties: [:]) else {
    fatalError("Failed to encode \(outPath)")
}
try! pngData.write(to: URL(fileURLWithPath: outPath))
'
```

## 6. Layered Icon Composer Icon (`Swash/AppIcon.icon`)

The app icon on macOS and iOS is an Icon Composer document, so macOS 26+ and iOS 26+ draw it with the system's edge highlight and shadow and in the Default, Dark, Clear and Tinted styles. Xcode also renders the flat images older macOS versions use from it (GOTCHAS #212).

- **Source**: `brand/swash-avatar-layered.psd` (1024 × 1024, 8-bit RGB). Its groups: `Background`; `Glows` (five `Glow — …` layers in Linear Dodge); `Monogram` (`S`, `Flourish`); `Cubes left`, `Cubes upper right`, `Cubes lower right` (`Cube N` layers). `Original (reference, hidden)` is the flattened artwork, for comparison only.
- **Export**: `swift scripts/app-icon-layers.swift` writes `Background.png`, `Glows.png`, `Flourish.png`, `S.png` and `Cubes.png` into `Swash/AppIcon.icon/Assets`. Composited back together they match the hidden reference layer exactly, apart from rounding.
- **`icon.json`** (top group first): `Monogram` (`S`, `Flourish`) and `Cubes`, each with a 50% `layer-color` shadow; `Glows` with `"blend-mode" : "plus-lighter"` (Linear Dodge); `Background`. Every layer is `"glass" : false` (the artwork has its own highlights) and scaled 1.35 about the centre, because the canvas is the whole squircle: at 1.0 the S looks smaller than in the old flat icon. The `fill` is the background's edge colour.
- **Checking a change**: render every style with Icon Composer's `ictool`, and compare the compiled icon with system apps through `NSWorkspace` (commands in GOTCHAS #212). Open the document in Icon Composer (`Xcode.app/Contents/Applications/Icon Composer.app`) to adjust it by hand.

