// Headless checks for RichContentRenderer: KaTeX and Mermaid render offline to images.
// Run via scripts/run_rich_render_tests.sh (sets SWASH_RENDER_RESOURCES to Swash/Rendering).
import AppKit
import SwiftUI

final class TextBox { var text: String; init(_ t: String) { text = t } }
var windows: [NSWindow] = []

func findTextView(in v: NSView) -> NSTextView? {
    if let tv = v as? NSTextView { return tv }
    for s in v.subviews { if let f = findTextView(in: s) { return f } }
    return nil
}

@MainActor
func wait(timeout: Double = 8, until condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 50_000_000)
    }
    return condition()
}

@MainActor
func snapshot(_ view: NSView, to url: URL) {
    view.layoutSubtreeIfNeeded()
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: url)
}

/// Rich previews in the editor's storage: (character, info).
@MainActor
func previews(in tv: NSTextView) -> [(Int, RichPreviewInfo)] {
    var found: [(Int, RichPreviewInfo)] = []
    tv.textStorage?.enumerateAttribute(.richPreview, in: NSRange(location: 0, length: tv.textStorage?.length ?? 0), options: []) { value, range, _ in
        if let info = value as? RichPreviewInfo { found.append((range.location, info)) }
    }
    return found
}

/// Mermaid blocks collapse into image attachments in Edit Text, like tables and images.
@MainActor
func diagrams(in tv: NSTextView) -> [ImageTextAttachment] {
    var found: [ImageTextAttachment] = []
    tv.textStorage?.enumerateAttribute(.attachment, in: NSRange(location: 0, length: tv.textStorage?.length ?? 0), options: []) { value, _, _ in
        if let attachment = value as? ImageTextAttachment, attachment.alt == "Mermaid Diagram" { found.append(attachment) }
    }
    return found
}

/// Display-maths blocks collapse into image attachments in Edit Text too.
@MainActor
func formulas(in tv: NSTextView) -> [ImageTextAttachment] {
    var found: [ImageTextAttachment] = []
    tv.textStorage?.enumerateAttribute(.attachment, in: NSRange(location: 0, length: tv.textStorage?.length ?? 0), options: []) { value, _, _ in
        if let attachment = value as? ImageTextAttachment, attachment.alt == "Math" { found.append(attachment) }
    }
    return found
}

@MainActor
func opaquePixelFraction(_ image: NSImage) -> Double {
    guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return 0 }
    let rep = NSBitmapImageRep(cgImage: cg)
    var opaque = 0, total = 0
    let step = max(1, min(rep.pixelsWide, rep.pixelsHigh) / 40)
    for y in stride(from: 0, to: rep.pixelsHigh, by: step) {
        for x in stride(from: 0, to: rep.pixelsWide, by: step) {
            total += 1
            if let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.1 { opaque += 1 }
        }
    }
    return total == 0 ? 0 : Double(opaque) / Double(total)
}

@MainActor
func run() async {
    let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/rich-render")
    try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    var failures = 0
    func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        print("\(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : " — \(detail)")")
        if !ok { failures += 1 }
    }
    func save(_ image: NSImage, _ name: String) {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: out.appendingPathComponent(name + ".png"))
    }
    check("resources found", RichContentRenderer.isAvailable)
    let renderer = RichContentRenderer.shared

    let cases: [(String, RichContentRenderer.Request)] = [
        ("inline-fraction", .init(kind: .inlineMath, source: "\\frac{a}{b} + \\sqrt{x^2+1}", dark: false)),
        ("display-integral", .init(kind: .displayMath, source: "\\int_0^\\infty e^{-x^2}\\,dx = \\frac{\\sqrt{\\pi}}{2}", dark: false, fontSize: 15)),
        ("display-matrix-dark", .init(kind: .displayMath, source: "\\begin{pmatrix} a & b \\\\ c & d \\end{pmatrix}", dark: true, fontSize: 15)),
        ("chem", .init(kind: .inlineMath, source: "\\ce{H2O}", dark: false)),
        ("mermaid-flow", .init(kind: .mermaid, source: "graph TD\n  A[Start] --> B{Choice}\n  B -->|Yes| C[Done]\n  B -->|No| A", dark: false)),
        ("mermaid-sequence-dark", .init(kind: .mermaid, source: "sequenceDiagram\n  Alice->>Bob: Hello\n  Bob-->>Alice: Hi", dark: true)),
    ]
    for (name, request) in cases {
        let start = Date()
        let outcome = await renderer.render(request)
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        switch outcome {
        case .rendered(let r):
            save(r.image, name)
            let fraction = opaquePixelFraction(r.image)
            check("\(name) renders", r.image.size.width > 4 && r.image.size.height > 4 && fraction > 0.005,
                  "\(Int(r.image.size.width))×\(Int(r.image.size.height))pt, baseline \(String(format: "%.1f", r.baseline)), ink \(String(format: "%.3f", fraction)), \(ms) ms")
            check("\(name) has a transparent background", fraction < 0.98)
        case .failed(let message):
            check("\(name) renders", false, message)
        }
    }

    // A zoomed diagram (the iOS full-screen viewer's sharper copy) is the same drawing, larger
    if let plain = await renderer.render(cases[4].1).rendered,
       let zoomed = await renderer.render(.init(kind: .mermaid, source: cases[4].1.source, dark: false, zoom: 4)).rendered {
        save(zoomed.image, "mermaid-flow-zoom4")
        let widthRatio = zoomed.image.size.width / plain.image.size.width
        let aspect = (zoomed.image.size.width / zoomed.image.size.height) / (plain.image.size.width / plain.image.size.height)
        check("zoomed diagram is about 4× larger, same shape", widthRatio > 3.5 && widthRatio < 4.5 && abs(aspect - 1) < 0.05,
              "×\(String(format: "%.2f", widthRatio)), aspect ratio \(String(format: "%.3f", aspect))")
    } else {
        check("zoomed diagram is about 4× larger, same shape", false, "didn't render")
    }

    // Inline math baseline sits inside the image, with some descent for the fraction
    if let r = await renderer.render(cases[0].1).rendered {
        check("inline baseline within image", r.baseline > 0 && r.baseline < r.image.size.height, "descent \(r.descent)")
    }
    // Cached results do not re-render
    let before = renderer.renderCount
    _ = await renderer.render(cases[1].1)
    check("cache hit avoids a second snapshot", renderer.renderCount == before)
    // Invalid input fails cleanly, and the renderer keeps working afterwards
    if case .failed(let message) = await renderer.render(.init(kind: .displayMath, source: "\\frac{", dark: false)) {
        check("invalid TeX fails cleanly", !message.isEmpty, message)
    } else { check("invalid TeX fails cleanly", false) }
    if case .failed(let message) = await renderer.render(.init(kind: .mermaid, source: "graph TD\n A -->", dark: false)) {
        check("invalid Mermaid fails cleanly", !message.isEmpty, String(message.prefix(80)))
    } else { check("invalid Mermaid fails cleanly", false) }
    check("renders after a failure", await renderer.render(.init(kind: .inlineMath, source: "x_1", dark: false)).rendered != nil)
    // Concurrent identical requests share one render
    let shared = RichContentRenderer.Request(kind: .inlineMath, source: "e^{i\\pi}+1=0", dark: false)
    let countBefore = renderer.renderCount
    async let a = renderer.render(shared)
    async let b = renderer.render(shared)
    let (ra, rb) = await (a, b)
    check("duplicate requests coalesce", ra.rendered != nil && rb.rendered != nil && renderer.renderCount == countBefore + 1)
    // Formulas queued together are typeset as one batch and snapshotted once; each cropped image
    // matches the size of the same formula rendered on its own (here, in the other appearance)
    let batchSources = ["\\frac{a}{b}", "x^{2}+y^{2}", "\\sum_{k=1}^{n} k", "\\sqrt{2}", "e^{i\\theta}", "\\int_0^1 f"]
    var alone: [CGSize] = []
    for source in batchSources {
        alone.append(await renderer.render(.init(kind: .displayMath, source: source, dark: false, fontSize: 16)).rendered?.image.size ?? .zero)
    }
    let batchCount = renderer.renderCount
    let batched = await withTaskGroup(of: (Int, CGSize).self) { group -> [CGSize] in
        for (index, source) in batchSources.enumerated() {
            group.addTask { @MainActor in
                (index, await renderer.render(.init(kind: .displayMath, source: source, dark: true, fontSize: 16)).rendered?.image.size ?? .zero)
            }
        }
        var sizes = [CGSize](repeating: .zero, count: batchSources.count)
        for await (index, size) in group { sizes[index] = size }
        return sizes
    }
    let sameSizes = zip(alone, batched).allSatisfy { abs($0.width - $1.width) <= 1 && abs($0.height - $1.height) <= 1 && $1.width > 0 }
    check("formulas queued together share snapshots", renderer.renderCount - batchCount <= 2, "\(renderer.renderCount - batchCount) snapshots for \(batchSources.count) formulas")
    check("batched formulas match their single renders", sameSizes, "\(alone) vs \(batched)")
    // Typing in a formula: a newer request from the same slot replaces the older queued one, so
    // only the state already rendering and the latest one are snapshotted
    let typedCount = renderer.renderCount
    let states = ["a", "a+", "a+b", "a+b^", "a+b^2"].map { RichContentRenderer.Request(kind: .displayMath, source: "\\sqrt{\($0)}", dark: false) }
    for state in states { _ = RichContentRenderer.cachedOrRequest(state, owner: "typing-slot") }
    _ = await renderer.render(states[states.count - 1])
    check("typing in a formula skips intermediate states", renderer.renderCount - typedCount <= 2 && renderer.cached(states[2]) == nil,
          "\(renderer.renderCount - typedCount) renders")
    // A cancelled wait drops its queued render
    let blocker = RichContentRenderer.Request(kind: .mermaid, source: "graph TD\n  P --> Q\n  Q --> R\n  R --> S", dark: false)
    let abandoned = RichContentRenderer.Request(kind: .displayMath, source: "\\frac{abandoned}{1}", dark: false)
    // Queue the blocker synchronously, so it is ahead of the formula: two tasks started together
    // can reach the renderer in either order, and a formula that got there first rendered at once.
    final class Done { var value = false }
    let blockerDone = Done()
    renderer.render(blocker) { _ in blockerDone.value = true }
    let abandonedTask = Task { await renderer.render(abandoned) }
    for _ in 0..<5 { await Task.yield() }   // the formula is queued behind the rendering blocker
    abandonedTask.cancel()
    _ = await abandonedTask.value
    for _ in 0..<500 where !blockerDone.value { try? await Task.sleep(for: .milliseconds(20)) }
    try? await Task.sleep(for: .milliseconds(300))
    check("cancelled requests are not rendered", renderer.cached(abandoned) == nil)

    // MARK: Edit Text
    // Display maths and Mermaid collapse into their renderings (no source, no overlay); the Markdown is unchanged
    let source = "# Math\n\n$$\n\\sum_{i=1}^n i\n$$\n\nText after\n\n```mermaid\ngraph LR\n  A --> B\n```\n\nEnd\n"
    let box = TextBox(source)
    let binding = Binding<String>(get: { box.text }, set: { box.text = $0 })
    func makeEditor() -> some View {
        SwashTextView(text: binding, selectedRange: .constant(nil), selectionRect: .constant(nil),
                      isStyled: true, flavor: .github).frame(width: 600, height: 700)
    }
    let host = NSHostingView(rootView: makeEditor())
    host.frame = NSRect(x: 0, y: 0, width: 600, height: 700)
    let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = host
    windows.append(window)
    host.layoutSubtreeIfNeeded()
    let tv = findTextView(in: host)!
    window.makeFirstResponder(tv)
    let coordinator = tv.delegate as! SwashTextView.Coordinator
    func mathRenderReady() -> Bool {
        formulas(in: tv).count == 1 && diagrams(in: tv).count == 1 && coordinator.pendingRichPreviews.isEmpty
    }
    let settled = await wait { mathRenderReady() }
    check("editor shows rendered math and Mermaid", settled, "\(formulas(in: tv).count) formulas, \(diagrams(in: tv).count) diagrams")
    check("the formula's source is hidden", !tv.string.contains("\\sum") && previews(in: tv).isEmpty, tv.string.debugDescription)
    check("the formula keeps its Markdown", formulas(in: tv).first?.rawMarkdown == "$$\n\\sum_{i=1}^n i\n$$", formulas(in: tv).first?.rawMarkdown ?? "")
    check("the diagram keeps its Markdown", diagrams(in: tv).first?.rawMarkdown == "```mermaid\ngraph LR\n  A --> B\n```")
    check("rendering leaves the Markdown untouched", box.text == source, box.text.debugDescription)
    let firstWidth = formulas(in: tv).first?.image?.size.width ?? 0
    let firstHeight = formulas(in: tv).first?.image?.size.height ?? 0
    check("the formula is drawn, not a placeholder", firstHeight > 30, "\(firstWidth)×\(firstHeight)")
    // Copying the formula copies its Markdown
    if let attachmentRange = Optional((tv.string as NSString).range(of: "\u{FFFC}")), attachmentRange.location != NSNotFound {
        tv.setSelectedRange(attachmentRange)
        tv.copy(nil)
        check("copying the formula copies its Markdown", NSPasteboard.general.string(forType: .string) == "$$\n\\sum_{i=1}^n i\n$$",
              NSPasteboard.general.string(forType: .string)?.debugDescription ?? "nil")
        // Text typed after the formula lands after its Markdown
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).range(of: "Text after").location + 4, length: 0))
        tv.insertText("X", replacementRange: tv.selectedRange())
        _ = await wait(timeout: 2) { box.text.contains("TextX after") }
        check("raw offsets stay right after the formula", box.text == source.replacingOccurrences(of: "Text after", with: "TextX after"), box.text.debugDescription)
        tv.undoManager?.undo()
        _ = await wait(timeout: 2) { box.text == source }
    }
    snapshot(host, to: out.appendingPathComponent("editor.png"))

    // Replacing the formula with new Markdown (a paste over the selected formula) re-renders it
    func replaceFormula(with markdown: String) {
        let attachment = (tv.string as NSString).range(of: "\u{FFFC}")
        tv.setSelectedRange(attachment)
        tv.insertText(markdown, replacementRange: attachment)
    }
    replaceFormula(with: "$$\n\\sum_{i=1}^n i + \\frac{1}{2}\n$$")
    let newWidth = await wait { mathRenderReady() && (formulas(in: tv).first?.image?.size.width ?? 0) > firstWidth + 5 }
    check("edited formula re-renders", newWidth, "width \(firstWidth) → \(formulas(in: tv).first?.image?.size.width ?? 0)")
    check("…and writes its Markdown", box.text.contains("$$\n\\sum_{i=1}^n i + \\frac{1}{2}\n$$\n\nText after"), box.text.debugDescription)

    // A broken formula shows its error
    replaceFormula(with: "$$\n\\sum_{i=1}^n i \\frac{\n$$")
    let showsError = await wait { mathRenderReady() && (formulas(in: tv).first?.image?.size.height ?? 0) <= 30 }
    check("invalid TeX shows its error in place of the formula", showsError, "\(formulas(in: tv).first?.image?.size ?? .zero)")
    check("…and keeps its Markdown", box.text.contains("\\frac{\n$$\n\nText after"), box.text.debugDescription)
    snapshot(host, to: out.appendingPathComponent("editor-error.png"))

    // The formula the caret is in shows its source (with the rendering below) until the caret leaves
    let formulasBefore = formulas(in: tv).count
    tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
    tv.insertText("\n$$\n\n$$", replacementRange: tv.selectedRange())
    _ = await wait(timeout: 2) { box.text.hasSuffix("End\n\n$$\n\n$$") }
    let inside = (tv.string as NSString).length - 3
    tv.setSelectedRange(NSRange(location: inside, length: 0))
    for character in ["y", "^", "2"] { tv.insertText(character, replacementRange: tv.selectedRange()) }
    let typedInside = await wait(timeout: 3) { box.text.hasSuffix("$$\ny^2\n$$") }
    check("typing in a new formula stays in it", typedInside, box.text.debugDescription)
    check("…its source shows while the caret is in it", tv.string.contains("y^2") && formulas(in: tv).count == formulasBefore, tv.string.debugDescription)
    let livePreview = await wait { previews(in: tv).contains { $0.1.size.width > 0 && $0.1.alpha == 1 } }
    check("…with its rendering below", livePreview, "\(previews(in: tv).map { $0.1.size })")
    snapshot(host, to: out.appendingPathComponent("editor-revealed.png"))
    tv.setSelectedRange(NSRange(location: 0, length: 0))
    let collapsed = await wait { !tv.string.contains("y^2") && formulas(in: tv).count == formulasBefore + 1 && previews(in: tv).isEmpty }
    check("leaving the formula collapses it into its rendering", collapsed, tv.string.debugDescription)
    check("…and keeps its Markdown", box.text.hasSuffix("End\n\n$$\ny^2\n$$"), box.text.debugDescription)
    // An unclosed block being typed at the end of the document stays open too
    tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
    for character in ["\n", "\n", "$", "$", "\n", "z"] { tv.insertText(character, replacementRange: tv.selectedRange()) }
    _ = await wait(timeout: 2) { box.text.hasSuffix("$$\nz") }
    check("an unclosed formula being typed shows its source", tv.string.hasSuffix("$$\nz"), tv.string.debugDescription)
    for character in ["\n", "$", "$"] { tv.insertText(character, replacementRange: tv.selectedRange()) }
    let closedCollapses = await wait { !tv.string.contains("$$\nz") }
    check("closing it collapses it", closedCollapses, tv.string.debugDescription)

    // Clicking a diagram opens its source, with the rendering below, until the caret leaves it
    func diagramLocation() -> Int? {
        var found: Int?
        tv.textStorage?.enumerateAttribute(.attachment, in: NSRange(location: 0, length: tv.textStorage?.length ?? 0), options: []) { value, range, _ in
            if (value as? ImageTextAttachment)?.alt == "Mermaid Diagram" { found = range.location }
        }
        return found
    }
    let beforeDiagram = box.text
    // A real click: the tracking loop in mouseDown ends at the queued mouse-up
    if let location = diagramLocation(), let lm = tv.layoutManager, let container = tv.textContainer {
        let glyphs = lm.glyphRange(forCharacterRange: NSRange(location: location, length: 1), actualCharacterRange: nil)
        let rect = lm.boundingRect(forGlyphRange: glyphs, in: container)
        let point = tv.convert(NSPoint(x: rect.midX + tv.textContainerOrigin.x, y: rect.midY + tv.textContainerOrigin.y), to: nil)
        func click(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
        }
        if let down = click(.leftMouseDown), let up = click(.leftMouseUp) {
            NSApp.postEvent(up, atStart: false)
            tv.mouseDown(with: down)
        }
    }
    check("clicking a diagram opens it", await wait(timeout: 2) { diagrams(in: tv).isEmpty }, tv.string.debugDescription)
    let diagramRevealed = await wait { tv.string.contains("graph LR") && diagrams(in: tv).isEmpty
        && previews(in: tv).contains { $0.1.size.width > 0 && $0.1.alpha == 1 } }
    check("…its source shows with the rendering below", diagramRevealed, "\(previews(in: tv).map { $0.1.size }) \(tv.string.debugDescription)")
    let caretLine = (tv.string as NSString).substring(with: (tv.string as NSString).lineRange(for: tv.selectedRange()))
    check("…with the caret on its first line", caretLine.hasPrefix("graph LR"), caretLine.debugDescription)
    check("…and its Markdown unchanged", box.text == beforeDiagram, box.text.debugDescription)
    snapshot(host, to: out.appendingPathComponent("editor-diagram-revealed.png"))
    let edgeEnd = NSMaxRange((tv.string as NSString).range(of: "A --> B"))
    tv.setSelectedRange(NSRange(location: edgeEnd, length: 0))
    tv.insertText("\n  B --> C", replacementRange: tv.selectedRange())
    _ = await wait(timeout: 2) { box.text.contains("A --> B\n  B --> C\n```") }
    check("typing in an open diagram edits its source", box.text.contains("```mermaid\ngraph LR\n  A --> B\n  B --> C\n```"), box.text.debugDescription)
    check("…which stays open", tv.string.contains("B --> C") && diagrams(in: tv).isEmpty, tv.string.debugDescription)
    tv.setSelectedRange(NSRange(location: 0, length: 0))
    let diagramCollapsed = await wait { !tv.string.contains("graph LR") && diagrams(in: tv).count == 1 && previews(in: tv).isEmpty }
    check("leaving the diagram collapses it into its rendering", diagramCollapsed, tv.string.debugDescription)
    check("…which keeps its Markdown", diagrams(in: tv).first?.rawMarkdown == "```mermaid\ngraph LR\n  A --> B\n  B --> C\n```",
          diagrams(in: tv).first?.rawMarkdown ?? "")
    // Renders are remembered by raw location: a formula after the diagram never borrows its image
    let diagramSize = diagrams(in: tv).first?.image?.size
    check("formulas after the diagram keep their own renderings", formulas(in: tv).allSatisfy { $0.image?.size != diagramSize },
          "\(formulas(in: tv).map { $0.image?.size ?? .zero }) vs \(diagramSize ?? .zero)")
    // A diagram being typed at the end of the document shows its source until it is closed
    tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
    tv.insertText("\n\n```mermaid\ngraph TD\n  X --> Y", replacementRange: tv.selectedRange())
    _ = await wait(timeout: 2) { box.text.hasSuffix("X --> Y") }
    check("an unclosed diagram being typed shows its source", tv.string.hasSuffix("X --> Y") && diagrams(in: tv).count == 1, tv.string.debugDescription)
    // …with room laid out for its rendering below the document's last line, where TextKit drops paragraph spacing
    _ = await wait { previews(in: tv).contains { $0.1.size.height > 0 && $0.1.alpha == 1 } }
    if let lm = tv.layoutManager, let container = tv.textContainer,
       let endPreview = previews(in: tv).last?.1, endPreview.size.height > 0 {
        lm.ensureLayout(for: container)
        let lastLine = lm.lineFragmentUsedRect(forGlyphAt: lm.numberOfGlyphs - 1, effectiveRange: nil)
        let bottom = lm.usedRect(for: container).maxY
        check("…with room for its rendering below the last line", bottom >= lastLine.maxY + endPreview.reservedHeight - 0.5,
              "\(bottom) vs \(lastLine.maxY) + \(endPreview.reservedHeight)")
    } else {
        check("…with room for its rendering below the last line", false, "no rendering below the unclosed diagram")
    }
    tv.insertText("\n```", replacementRange: tv.selectedRange())
    let typedDiagramCollapses = await wait { !tv.string.contains("X --> Y") && diagrams(in: tv).count == 2 }
    check("closing it collapses it", typedDiagramCollapses, tv.string.debugDescription)

    // MARK: Preview
    let preview = NSHostingView(rootView: MarkdownPreviewView(text: "Inline $e^{i\\pi} + 1 = 0$ math.\n\n## Heading with $x^2$\n\n" + source, flavor: .github).frame(width: 600, height: 700))
    preview.frame = NSRect(x: 0, y: 0, width: 600, height: 700)
    let previewWindow = NSWindow(contentRect: preview.frame, styleMask: [.titled], backing: .buffered, defer: false)
    previewWindow.contentView = preview
    windows.append(previewWindow)
    // The Preview follows the system appearance, so the cache keys do too
    let dark = preview.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    let inline = RichContentRenderer.Request(kind: .inlineMath, source: "e^{i\\pi} + 1 = 0", dark: dark, fontSize: 13)
    let previewReady = await wait { renderer.cached(inline)?.rendered != nil && renderer.cached(.init(kind: .mermaid, source: "graph LR\n  A --> B", dark: dark))?.rendered != nil }
    try? await Task.sleep(nanoseconds: 300_000_000)
    check("preview requests inline math and diagrams", previewReady)
    // Inline math in a heading renders at the heading's size (H2 = 20pt), not the body's
    let headingMath = RichContentRenderer.Request(kind: .inlineMath, source: "x^2", dark: dark, fontSize: 20)
    let headingReady = await wait { renderer.cached(headingMath)?.rendered != nil }
    let bodyMath = await renderer.render(.init(kind: .inlineMath, source: "x^2", dark: dark, fontSize: 13)).rendered
    let headingHeight = renderer.cached(headingMath)?.rendered?.image.size.height ?? 0
    check("heading inline math follows the heading size", headingReady && headingHeight > (bodyMath?.image.size.height ?? .infinity) * 1.3,
          "\(headingHeight)pt vs \(bodyMath?.image.size.height ?? 0)pt")
    snapshot(preview, to: out.appendingPathComponent("preview.png"))

    // MARK: Trailing spaces
    // Spaces typed at the end of a line (a hard break once there are two) keep their width
    let spacesBox = TextBox("# Title\n\nHello   \nworld\n")
    let spacesBinding = Binding<String>(get: { spacesBox.text }, set: { spacesBox.text = $0 })
    let spacesHost = NSHostingView(rootView: SwashTextView(text: spacesBinding, selectedRange: .constant(nil), selectionRect: .constant(nil),
                                                          isStyled: true, flavor: .github).frame(width: 600, height: 300))
    spacesHost.frame = NSRect(x: 0, y: 0, width: 600, height: 300)
    let spacesWindow = NSWindow(contentRect: spacesHost.frame, styleMask: [.titled], backing: .buffered, defer: false)
    spacesWindow.contentView = spacesHost
    windows.append(spacesWindow)
    spacesHost.layoutSubtreeIfNeeded()
    let spacesView = findTextView(in: spacesHost)!
    func pointSize(at index: Int) -> CGFloat {
        (spacesView.textStorage?.attribute(.font, at: index, effectiveRange: nil) as? NSFont)?.pointSize ?? 0
    }
    // Styled once the heading's marker is hidden
    let spacesStyled = await wait { spacesView.string.hasPrefix("#") && pointSize(at: 0) < 1 }
    try? await Task.sleep(for: .milliseconds(300))
    let spaceIndex = (spacesView.string as NSString).range(of: "Hello").location + 5
    check("trailing spaces of a hard break stay visible", spacesStyled && pointSize(at: spaceIndex) > 1, "styled \(spacesStyled), \(pointSize(at: spaceIndex))pt")

    print("RICH RENDER: \(failures == 0 ? "all passed" : "\(failures) failed") (images in \(out.path))")
    exit(failures == 0 ? 0 : 1)
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
Task { @MainActor in await run() }
app.run()
