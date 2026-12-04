import Foundation
import SwiftUI
import AppKit
import PixerateMarkdown

// Quick Look parity (reading and writing plan, PR 10). Renders each fixture through the Quick Look
// extension's own path (`PreviewViewController.preparePreviewOfFile`) and through the read-only
// editor (reading), then compares each block's metrics: font, size, weight, style, line height,
// spacing above the block, and text colour. Not pixels: line breaks and anti-aliasing differ
// between SwiftUI and TextKit (GOTCHAS #44).
//
// Since PR 11 Quick Look is the read-only editor too, so both sides are measured the same way and
// expected-failures.txt should stay empty. A difference that isn't listed fails the run, and so
// does a listed one that now matches (take it off the list). The runner also snapshots the GFM spec
// fixtures through Quick Look (`<out>/snapshots`) and times a preview of a file over the 256 KB cap.
//
// Usage: ParityRunner <fixtures dir> <expected-failures.txt> <out dir> <gfm fixtures dir> [--update-expected]

// MARK: - Measuring

/// One block's metrics as a renderer shows it. Lengths are in points; `top`/`bottom` are the
/// block's line boxes (without the spacing after its lines), measured downwards.
struct Measured {
    var text: String
    var design: String
    var size: CGFloat
    var weight: String
    var italic: Bool
    var lineHeight: CGFloat
    var lines: Int
    var top: CGFloat
    var bottom: CGFloat
    var color: NSColor
}

/// A text block in the document, in reading order (the unit both renderers are compared by).
struct Block {
    let id: String
    let node: MarkdownNode
}

enum Metric: String, CaseIterable {
    case present, font, size, weight, style, lineHeight = "line-height", spacing, color
}

func pump(_ seconds: Double = 0.15) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

func normalized(_ text: String) -> String {
    text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
}

func design(of font: NSFont) -> String {
    let traits = font.fontDescriptor.symbolicTraits
    if traits.contains(.monoSpace) || font.isFixedPitch { return "mono" }
    let name = (font.familyName ?? font.fontName).lowercased()
    if name.contains("new york") || font.fontName.lowercased().contains("newyork") || name.contains("serif") { return "serif" }
    return "system"
}

func weight(of font: NSFont) -> String {
    let traits = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
    let value = (traits?[.weight] as? NSNumber).map { CGFloat($0.doubleValue) }
        ?? (font.fontDescriptor.symbolicTraits.contains(.bold) ? NSFont.Weight.bold.rawValue : 0)
    switch value {
    case ..<(-0.1): return "light"
    case ..<0.1: return "regular"
    case ..<0.27: return "medium"
    case ..<0.35: return "semibold"
    default: return "bold"
    }
}

func isItalic(_ font: NSFont) -> Bool { font.fontDescriptor.symbolicTraits.contains(.italic) }

/// The colour as drawn in `appearance`, in sRGB.
func resolved(_ color: NSColor, in appearance: NSAppearance) -> NSColor {
    var result = color
    appearance.performAsCurrentDrawingAppearance {
        result = color.usingColorSpace(.extendedSRGB) ?? color
    }
    return result
}

func describe(_ color: NSColor) -> String {
    guard let c = color.usingColorSpace(.extendedSRGB) else { return "\(color)" }
    func byte(_ v: CGFloat) -> String { String(format: "%02X", Int((min(1, max(0, v)) * 255).rounded())) }
    return "#\(byte(c.redComponent))\(byte(c.greenComponent))\(byte(c.blueComponent))" + (c.alphaComponent < 0.999 ? String(format: "@%.2f", c.alphaComponent) : "")
}

func sameColor(_ a: NSColor, _ b: NSColor) -> Bool {
    guard let a = a.usingColorSpace(.extendedSRGB), let b = b.usingColorSpace(.extendedSRGB) else { return false }
    return abs(a.redComponent - b.redComponent) < 0.02 && abs(a.greenComponent - b.greenComponent) < 0.02
        && abs(a.blueComponent - b.blueComponent) < 0.02 && abs(a.alphaComponent - b.alphaComponent) < 0.02
}

/// The document's text blocks: headings, paragraphs (in lists, quotes and alerts too) and code
/// blocks. Tables, rich blocks (math, Mermaid, generated UI), HTML and footnotes aren't compared.
func textBlocks(of document: MarkdownDocument, fixture: String) -> [Block] {
    var blocks: [Block] = []
    func visit(_ node: MarkdownNode, context: String) {
        switch node.kind {
        case .heading(let level, _):
            blocks.append(Block(id: "\(fixture)#\(blocks.count + 1):h\(level)", node: node))
        case .paragraph:
            blocks.append(Block(id: "\(fixture)#\(blocks.count + 1):\(context)paragraph", node: node))
        case .codeBlock(let fenced, let info):
            let language = info.split(separator: " ").first.map(String.init)?.lowercased() ?? ""
            guard language != "math", language != "mermaid", GenUIBlockParser.parse(info: info, source: node.literal) == nil else { return }
            blocks.append(Block(id: "\(fixture)#\(blocks.count + 1):\(context)\(fenced ? "fenced-code" : "indented-code")", node: node))
        case .blockQuote:
            node.children.forEach { visit($0, context: context + "quote-") }
        case .alert:
            node.children.forEach { visit($0, context: context + "alert-") }
        case .list:
            node.children.forEach { visit($0, context: context.hasSuffix("list-") ? context : context + "list-") }
        case .document, .listItem:
            node.children.forEach { visit($0, context: context) }
        default:
            return
        }
    }
    visit(document.root, context: "")
    return blocks
}

// MARK: Quick Look

/// Previews `markdown` through the Quick Look extension's controller, in a window like Quick Look's,
/// and returns the controller (kept alive in `keep`) once the preview is built.
@MainActor
func previewInQuickLook(_ markdown: String, typography: EditorTypography, appearance: NSAppearance, width: CGFloat, height: CGFloat, keep: inout [AnyObject]) -> PreviewViewController {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("swash-parity-\(UUID().uuidString).md")
    try? markdown.write(to: url, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: url) }
    let controller = PreviewViewController()
    controller.typography = typography
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: false)
    window.appearance = appearance
    window.contentViewController = controller
    window.setContentSize(NSSize(width: width, height: height))
    var finished = false
    controller.preparePreviewOfFile(at: url) { error in
        if let error { print("Quick Look failed: \(error)") }
        finished = true
    }
    let deadline = Date().addingTimeInterval(10)
    while !finished, Date() < deadline { pump(0.05) }
    pump(0.25)
    keep.append(controller); keep.append(window)
    return controller
}

/// Quick Look's text view, laid out.
@MainActor
func renderQuickLook(_ markdown: String, typography: EditorTypography, appearance: NSAppearance, width: CGFloat, height: CGFloat, keep: inout [AnyObject]) -> NSTextView? {
    let controller = previewInQuickLook(markdown, typography: typography, appearance: appearance, width: width, height: height, keep: &keep)
    guard let textView = findTextView(in: controller.view) else { return nil }
    if let container = textView.textContainer { textView.layoutManager?.ensureLayout(for: container) }
    return textView
}

// MARK: Reading (the read-only editor)

final class TextBox { var text: String; init(_ text: String) { self.text = text } }

func findTextView(in view: NSView) -> NSTextView? {
    if let textView = view as? NSTextView { return textView }
    for subview in view.subviews { if let found = findTextView(in: subview) { return found } }
    return nil
}

func isHidden(_ attributes: [NSAttributedString.Key: Any]) -> Bool {
    if let font = attributes[.font] as? NSFont, font.pointSize < 1 { return true }
    if let color = attributes[.foregroundColor] as? NSColor, color == .clear { return true }
    return false
}

/// Opens `markdown` in the editor for reading, as a document does (PR 3).
@MainActor
func renderReading(_ markdown: String, typography: EditorTypography, appearance: NSAppearance, width: CGFloat, height: CGFloat, keep: inout [AnyObject]) -> NSTextView? {
    let box = TextBox(markdown)
    let binding = Binding<String>(get: { box.text }, set: { box.text = $0 })
    let controller = SwashEditorController()
    let editor = SwashTextView(text: binding, selectedRange: .constant(nil), selectionRect: .constant(nil),
                               isStyled: true, flavor: .github, controller: controller, typography: typography)
    let host = NSHostingView(rootView: AnyView(editor.frame(width: width, height: height)))
    host.frame = NSRect(x: 0, y: 0, width: width, height: height)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: false)
    window.appearance = appearance
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    pump(0.25)
    controller.activity = DocumentActivityModel(startingIn: .reading)
    pump(0.25)
    keep.append(controller); keep.append(window); keep.append(box)
    guard let textView = findTextView(in: host) else { return nil }
    if let container = textView.textContainer { textView.layoutManager?.ensureLayout(for: container) }
    return textView
}

func measure(_ block: Block, in textView: NSTextView, appearance: NSAppearance) -> Measured? {
    guard let storage = textView.textStorage, let layoutManager = textView.layoutManager else { return nil }
    let string = storage.string as NSString
    var range = NSIntersectionRange(block.node.range, NSRange(location: 0, length: storage.length))
    // A code block's text is its literal: skip the fence lines
    if case .codeBlock = block.node.kind, let firstLine = block.node.literal.components(separatedBy: "\n").first, !firstLine.isEmpty {
        let found = string.range(of: firstLine, options: [], range: range)
        if found.location != NSNotFound { range = NSRange(location: found.location, length: NSMaxRange(range) - found.location) }
    }
    var visible = ""
    var first: Int?
    var last: Int?
    for index in range.location..<NSMaxRange(range) {
        let attributes = storage.attributes(at: index, effectiveRange: nil)
        guard !isHidden(attributes) else { continue }
        let character = string.substring(with: NSRange(location: index, length: 1))
        visible += character
        if character.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
        if first == nil { first = index }
        last = index
    }
    guard let first, let last else { return nil }
    let attributes = storage.attributes(at: first, effectiveRange: nil)
    let font = attributes[.font] as? NSFont ?? textView.font ?? NSFont.systemFont(ofSize: 14)
    let color = attributes[.foregroundColor] as? NSColor ?? textView.textColor ?? .textColor

    // Line fragments: TextKit adds `paragraphSpacingBefore` above a paragraph's first line (except at
    // the start of the text), `lineSpacing` under every line and `paragraphSpacing` under the last.
    struct Line { var top: CGFloat; var natural: CGFloat }
    var lines: [Line] = []
    let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: first, length: last - first + 1), actualCharacterRange: nil)
    layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, lineGlyphs, _ in
        let characters = layoutManager.characterRange(forGlyphRange: lineGlyphs, actualGlyphRange: nil)
        let style = storage.attribute(.paragraphStyle, at: max(characters.location, first), effectiveRange: nil) as? NSParagraphStyle ?? .default
        let paragraph = string.paragraphRange(for: NSRange(location: characters.location, length: 0))
        let before = characters.location == paragraph.location && paragraph.location > 0 ? style.paragraphSpacingBefore : 0
        let endsParagraph = NSMaxRange(characters) >= NSMaxRange(paragraph)
        let after = endsParagraph ? style.paragraphSpacing : 0
        lines.append(Line(top: rect.minY + before, natural: rect.height - before - after - style.lineSpacing))
        if ProcessInfo.processInfo.environment["PARITY_DEBUG"] != nil { // prints each line fragment
            print("  \(block.id) line \(characters) rect=\(rect) before=\(before) after=\(after) ls=\(style.lineSpacing) min=\(style.minimumLineHeight) text=\(string.substring(with: characters).debugDescription.prefix(30))")
        }
    }
    guard let firstLine = lines.first, let lastLine = lines.last else { return nil }
    let lineSpacing = (attributes[.paragraphStyle] as? NSParagraphStyle)?.lineSpacing ?? 0
    let lineHeight = lines.count > 1 ? (lastLine.top - firstLine.top) / CGFloat(lines.count - 1) : firstLine.natural + lineSpacing
    let origin = textView.textContainerOrigin.y
    return Measured(text: visible, design: design(of: font), size: font.pointSize, weight: weight(of: font), italic: isItalic(font),
                    lineHeight: lineHeight, lines: lines.count, top: origin + firstLine.top, bottom: origin + lastLine.top + lastLine.natural,
                    color: resolved(color, in: appearance))
}

// MARK: - Comparing

struct Variant {
    let name: String
    let typography: EditorTypography
    let appearance: NSAppearance
}

struct Row {
    let key: String
    let quickLook: String
    let reading: String
    let passed: Bool
}

func format(_ value: CGFloat) -> String {
    value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
}

func compare(_ ql: Measured?, _ reading: Measured?, previous: (ql: Measured, reading: Measured)?, key: String) -> [Row] {
    guard let reading else { return [] }
    guard let ql else {
        return [Row(key: "\(key) \(Metric.present.rawValue)", quickLook: "missing", reading: String(normalized(reading.text).prefix(40)), passed: false)]
    }
    var rows: [Row] = []
    func add(_ metric: Metric, _ a: String, _ b: String, _ passed: Bool) {
        rows.append(Row(key: "\(key) \(metric.rawValue)", quickLook: a, reading: b, passed: passed))
    }
    add(.font, ql.design, reading.design, ql.design == reading.design)
    add(.size, format(ql.size), format(reading.size), abs(ql.size - reading.size) < 0.26)
    add(.weight, ql.weight, reading.weight, ql.weight == reading.weight)
    add(.style, ql.italic ? "italic" : "upright", reading.italic ? "italic" : "upright", ql.italic == reading.italic)
    add(.lineHeight, format(ql.lineHeight), format(reading.lineHeight), abs(ql.lineHeight - reading.lineHeight) < 1.01)
    if let previous {
        let a = ql.top - previous.ql.bottom
        let b = reading.top - previous.reading.bottom
        add(.spacing, format(a), format(b), abs(a - b) < 1.01)
    }
    add(.color, describe(ql.color), describe(reading.color), sameColor(ql.color, reading.color))
    return rows
}

// MARK: - App Group typography

/// Settings › Appearance reaches Quick Look through the App Group: the app mirrors the keys, and
/// the extension reads them back (falling back to the defaults).
func checkSharedTypography() -> [String] {
    var failures: [String] = []
    let suffix = "\(ProcessInfo.processInfo.processIdentifier)"
    let appName = "com.pixerate.Swash.parity-app-\(suffix)", groupName = "com.pixerate.Swash.parity-group-\(suffix)"
    guard let app = UserDefaults(suiteName: appName), let group = UserDefaults(suiteName: groupName) else { return ["could not make test defaults"] }
    defer { app.removePersistentDomain(forName: appName); group.removePersistentDomain(forName: groupName) }

    func shared() -> EditorTypography { SharedTypography.read(from: group, domain: groupName) }
    if shared() != EditorTypography() { failures.append("empty group defaults should read as the defaults") }
    app.set(TypographyFont.serif.rawValue, forKey: EditorTypography.Keys.font)
    app.set(19.0, forKey: EditorTypography.Keys.textSize)
    app.set(TypographyLineWidth.readable.rawValue, forKey: EditorTypography.Keys.lineWidth)
    app.set(EditorTheme.ocean.rawValue, forKey: EditorTypography.Keys.theme)
    if !SharedTypography.mirror(from: app, to: group, domain: groupName) { failures.append("mirroring new settings reported no change") }
    let expected = EditorTypography(font: .serif, textSize: 19, lineWidth: .readable, theme: .ocean)
    if shared() != expected { failures.append("mirrored settings read back as \(shared())") }
    if SharedTypography.mirror(from: app, to: group, domain: groupName) { failures.append("mirroring unchanged settings rewrote them") }
    app.removeObject(forKey: EditorTypography.Keys.theme)
    app.set(99.0, forKey: EditorTypography.Keys.textSize)
    SharedTypography.mirror(from: app, to: group, domain: groupName)
    if shared().theme != .system { failures.append("a setting reset in the app stayed in the group (\(shared().theme))") }
    if shared().textSize != EditorTypography.maxTextSize { failures.append("an out-of-range size wasn't clamped (\(shared().textSize))") }
    group.set("no-such-font", forKey: EditorTypography.Keys.font)
    if shared().font != .system { failures.append("an unknown font didn't fall back to System") }
    // Launch arguments hold numbers as strings
    if EditorTypography.read({ $0 == EditorTypography.Keys.textSize ? "22" : nil }).textSize != 22 { failures.append("a text size given as a string wasn't read") }
    // The group's own values only: a suite also sees the process's domains (GOTCHAS #157)
    // (registered defaults are in memory, and a suite's lookups fall through to them as well)
    UserDefaults.standard.register(defaults: [EditorTypography.Keys.textSize: 17.0])
    group.removeObject(forKey: EditorTypography.Keys.textSize)
    if group.object(forKey: EditorTypography.Keys.textSize) == nil { failures.append("expected the suite to fall through to registered defaults") }
    if shared().textSize != EditorTypography.defaultTextSize { failures.append("the group read the process's own text size (\(shared().textSize))") }
    // An unsigned process has no group, and Quick Look then shows the defaults
    if SharedTypography.groupIdentifier == nil, SharedTypography.forQuickLook != EditorTypography() {
        failures.append("without an App Group, Quick Look should use the defaults")
    }
    return failures
}

// MARK: - Snapshots and timing

/// Renders each GFM spec case through Quick Look to a PNG, checking each shows something and
/// stays read-only.
@MainActor
func snapshotGFMFixtures(from directory: URL, to outDirectory: URL, keep: inout [AnyObject]) -> (count: Int, failures: [String]) {
    struct Fixture: Decodable { struct Case: Decodable { let id: String; let markdown: String }; let cases: [Case] }
    try? FileManager.default.createDirectory(at: outDirectory, withIntermediateDirectories: true)
    let files = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).filter { $0.hasSuffix(".json") }.sorted()
    var count = 0
    var tablesChecked = 0
    var failures: [String] = []
    NSApp.appearance = NSAppearance(named: .aqua)
    for file in files {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(file)),
              let fixture = try? JSONDecoder().decode(Fixture.self, from: data) else {
            failures.append("\(file): couldn't read the GFM fixture"); continue
        }
        for item in fixture.cases {
            var local: [AnyObject] = []
            let controller = previewInQuickLook(item.markdown, typography: EditorTypography(), appearance: NSAppearance(named: .aqua)!, width: 650, height: 400, keep: &local)
            guard let textView = findTextView(in: controller.view) else { failures.append("\(item.id): Quick Look showed no text view"); continue }
            if textView.isEditable { failures.append("\(item.id): Quick Look's text view is editable") }
            if let container = textView.textContainer { textView.layoutManager?.ensureLayout(for: container) }
            textView.displayIfNeeded()
            guard let rep = textView.bitmapImageRepForCachingDisplay(in: textView.bounds) else { failures.append("\(item.id): no snapshot"); continue }
            textView.cacheDisplay(in: textView.bounds, to: rep)
            if !showsSomething(rep) { failures.append("\(item.id): the Quick Look snapshot is blank") }
            // Tables are measured in a shared view before they're drawn (GOTCHAS #161): the room
            // the text leaves for each must be what its own view needs
            for table in textView.subviews.compactMap({ $0 as? TableHostingView<InteractiveTableView> }) {
                let needed = ceil(max(44, table.fittingSize.height))
                if abs(table.frame.height - needed) > 0.5 {
                    failures.append("\(item.id): a table was given \(table.frame.height) pt but needs \(needed) pt")
                }
                tablesChecked += 1
            }
            try? rep.representation(using: .png, properties: [:])?.write(to: outDirectory.appendingPathComponent("\(item.id).png"))
            count += 1
            keep += local
        }
    }
    NSApp.appearance = nil
    if tablesChecked == 0 { failures.append("no drawn tables were found to check their heights") }
    print("QUICK LOOK TABLES: \(tablesChecked) drawn tables checked against their own views' heights")
    return (count, failures)
}

/// Whether a snapshot has pixels other than its background (the top-left pixel).
func showsSomething(_ rep: NSBitmapImageRep) -> Bool {
    guard rep.pixelsWide > 0, rep.pixelsHigh > 0, let background = rep.colorAt(x: 0, y: 0) else { return false }
    for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
        for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
            if let color = rep.colorAt(x: x, y: y), !sameColor(color, background) { return true }
        }
    }
    return false
}

/// The process's memory footprint, in bytes.
func memoryFootprint() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? info.phys_footprint : 0
}

/// Previews a Markdown file over the 256 KB cap, with and without a small table in every section
/// (each table is an attachment, which is most of the cost), and reports when it's shown (the
/// first screen laid out; TextKit lays out the rest in the background), when all of it is laid
/// out, and how much memory that took. The time limit, on the full layout, leaves room for CI
/// runners, which take about four times as long as an M-series Mac. The memory limit catches each
/// table keeping its own SwiftUI view again (GOTCHAS #161).
@MainActor
func timeLargePreview(tables: Bool, limit: TimeInterval, memoryLimit: Double = 200, keep: inout [AnyObject]) -> (summary: String, failures: [String]) {
    let section = """
    ## Section heading

    A paragraph with **bold**, *italic*, `code` and a [link](https://example.com), long enough to wrap \
    across a line or two at the width Quick Look opens at, so layout has real work to do.

    - A list item
    - Another, with `code`
      - A nested one

    > A quote with *emphasis*.

    ```swift
    let answer = 42
    print(answer)
    ```


    """
    let table = """
    | Column | Another |
    | --- | --- |
    | cell | cell |


    """
    var markdown = ""
    while markdown.utf8.count <= PreviewViewController.maximumPreviewBytes + 16 * 1024 { markdown += section + (tables ? table : "") }
    let before = memoryFootprint()
    let start = Date()
    let controller = previewInQuickLook(markdown, typography: EditorTypography(), appearance: NSAppearance(named: .aqua)!, width: 800, height: 600, keep: &keep)
    guard let textView = findTextView(in: controller.view), let container = textView.textContainer else {
        return ("A file over the cap showed no text view.", ["the 256 KB preview (tables: \(tables)) showed no text view"])
    }
    let shownAfter = Date().timeIntervalSince(start)
    textView.layoutManager?.ensureLayout(for: container)
    let seconds = Date().timeIntervalSince(start)
    let grown = Double(Int64(memoryFootprint()) - Int64(before)) / 1_048_576
    let shown = textView.string.utf8.count
    let summary = String(format: "QUICK LOOK 256 KB%@: %.0f KB file (%.0f KB shown) shown after %.2f s, laid out in %.2f s (limit %.0f s); memory grew %.0f MB (limit %.0f MB)", tables ? " with tables" : "", Double(markdown.utf8.count) / 1024, Double(shown) / 1024, shownAfter, seconds, limit, grown, memoryLimit)
    var failures: [String] = []
    if seconds > limit { failures.append(String(format: "laying out a file over the cap%@ took %.1f s (limit %.0f s)", tables ? " with tables" : "", seconds, limit)) }
    if grown > memoryLimit { failures.append(String(format: "previewing a file over the cap%@ took %.0f MB (limit %.0f MB)", tables ? " with tables" : "", grown, memoryLimit)) }
    if !textView.string.contains("Open the file in Swash to see all of it") { failures.append("the preview of a file over the cap doesn't say it was cut") }
    return (summary, failures)
}

// MARK: - Main

@main @MainActor
struct ParityRunner {
    static func main() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let arguments = CommandLine.arguments
        guard arguments.count >= 5 else {
            print("usage: ParityRunner <fixtures dir> <expected-failures.txt> <out dir> <gfm fixtures dir> [--update-expected]")
            exit(2)
        }
        let fixturesURL = URL(fileURLWithPath: arguments[1])
        let expectedURL = URL(fileURLWithPath: arguments[2])
        let outURL = URL(fileURLWithPath: arguments[3])
        let gfmURL = URL(fileURLWithPath: arguments[4])
        let updateExpected = arguments.contains("--update-expected")
        try? FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)

        let fixtures = ((try? FileManager.default.contentsOfDirectory(atPath: fixturesURL.path)) ?? []).filter { $0.hasSuffix(".md") }.sorted()
        let light = NSAppearance(named: .aqua)!, dark = NSAppearance(named: .darkAqua)!
        let variants = [
            Variant(name: "default", typography: EditorTypography(), appearance: light),
            Variant(name: "default-dark", typography: EditorTypography(), appearance: dark),
            Variant(name: "serif-18-ocean", typography: EditorTypography(font: .serif, textSize: 18, lineWidth: .full, theme: .ocean), appearance: light),
        ]
        let width: CGFloat = 720, height: CGFloat = 1600
        var keep: [AnyObject] = []
        var rows: [Row] = []
        var checkFailures: [String] = []
        var report = "# Quick Look parity\n\nEach text block rendered by Quick Look (`PreviewViewController`) and by reading (the read-only editor). Line height is the distance from one line to the next; spacing is the gap above a block, from the previous block's last line box to its first. ✗ marks a difference.\n"

        for variant in variants {
            NSApp.appearance = variant.appearance
            report += "\n## \(variant.name)\n"
            for fixture in fixtures {
                guard let markdown = try? String(contentsOf: fixturesURL.appendingPathComponent(fixture), encoding: .utf8) else { continue }
                let blocks = textBlocks(of: MarkdownPreviewView.parse(markdown, flavor: .github), fixture: fixture)
                let qlView = renderQuickLook(markdown, typography: variant.typography, appearance: variant.appearance, width: width, height: height, keep: &keep)
                guard let textView = renderReading(markdown, typography: variant.typography, appearance: variant.appearance, width: width, height: height, keep: &keep) else {
                    rows.append(Row(key: "\(variant.name) \(fixture) editor", quickLook: "", reading: "no text view", passed: false))
                    continue
                }
                if qlView == nil { checkFailures.append("\(variant.name) \(fixture): Quick Look showed no text view") }
                if qlView?.isEditable == true { checkFailures.append("\(variant.name) \(fixture): Quick Look's text view is editable") }
                report += "\n### \(fixture)\n\n| Block | Metric | Quick Look | Reading |\n|---|---|---|---|\n"
                var previous: (ql: Measured, reading: Measured)?
                for block in blocks {
                    guard let reading = measure(block, in: textView, appearance: variant.appearance) else { continue }
                    let match = qlView.flatMap { measure(block, in: $0, appearance: variant.appearance) }
                    let blockRows = compare(match, reading, previous: previous, key: "\(variant.name) \(block.id)")
                    for row in blockRows {
                        let metric = row.key.split(separator: " ").last.map(String.init) ?? ""
                        report += "| \(block.id) | \(metric) | \(row.quickLook) | \(row.reading)\(row.passed ? "" : " ✗") |\n"
                    }
                    rows += blockRows
                    previous = match.map { ($0, reading) }
                }
            }
        }
        NSApp.appearance = nil

        report += "\n## GFM fixtures through Quick Look\n\n"
        let snapshots = snapshotGFMFixtures(from: gfmURL, to: outURL.appendingPathComponent("snapshots"), keep: &keep)
        report += "\(snapshots.count) snapshots in `snapshots/`.\n"
        checkFailures += snapshots.failures

        report += "\n## A file over the 256 KB cap\n\n"
        for (tables, limit) in [(false, 10.0), (true, 30.0)] {
            let timing = timeLargePreview(tables: tables, limit: limit, keep: &keep)
            report += "- \(timing.summary)\n"
            print(timing.summary)
            checkFailures += timing.failures
        }

        let sharedFailures = checkSharedTypography()
        report += "\n## App Group typography\n\n" + (sharedFailures.isEmpty ? "Mirroring and reading back pass.\n" : sharedFailures.map { "- \($0)\n" }.joined())

        // Expected failures: "<variant> <fixture>#<n>:<kind> <metric>", one per line; # starts a comment.
        // "~ " marks one whose result depends on the macOS version (SwiftUI's line box changed
        // between 27.0 and 27.2, GOTCHAS #158): it may match or differ without failing the run.
        let expectedText = (try? String(contentsOf: expectedURL, encoding: .utf8)) ?? ""
        var expected = Set<String>()
        var varies = Set<String>()
        for line in expectedText.components(separatedBy: "\n") where !line.hasPrefix("#") {
            // Block ids contain "#", so a comment starts a line or follows " # "
            var entry = (line.components(separatedBy: " # ").first ?? line).trimmingCharacters(in: .whitespaces)
            if entry.hasPrefix("~ ") {
                entry = String(entry.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                varies.insert(entry)
            } else if !entry.isEmpty {
                expected.insert(entry)
            }
        }
        let failing = Set(rows.filter { !$0.passed }.map(\.key))
        let unexpectedFailures = failing.subtracting(expected).subtracting(varies).sorted()
        let unexpectedPasses = expected.subtracting(failing).sorted()

        if updateExpected {
            // Keeps the "~" entries, and lists every other difference
            let header = expectedText.components(separatedBy: "\n").prefix { $0.hasPrefix("#") || $0.isEmpty }.joined(separator: "\n")
            let lines = (failing.subtracting(varies).map { $0 } + varies.map { "~ " + $0 }).sorted { $0.replacingOccurrences(of: "~ ", with: "") < $1.replacingOccurrences(of: "~ ", with: "") }
            try? (header.trimmingCharacters(in: .newlines) + "\n\n" + lines.joined(separator: "\n") + "\n").write(to: expectedURL, atomically: true, encoding: .utf8)
            print("Wrote \(lines.count) expected failures to \(expectedURL.path)")
        }

        let compared = rows.count
        let summary = "QUICK LOOK PARITY: \(compared) comparisons, \(compared - failing.count) match, \(failing.count) differ (\(failing.intersection(expected).count) expected, \(failing.intersection(varies).count) of \(varies.count) that vary by macOS version)"
        report += "\n## Summary\n\n\(summary)\n"
        try? report.write(to: outURL.appendingPathComponent("report.md"), atomically: true, encoding: .utf8)
        print(summary)
        print("Report: \(outURL.appendingPathComponent("report.md").path)")
        var ok = sharedFailures.isEmpty && checkFailures.isEmpty
        if !sharedFailures.isEmpty { print("APP GROUP FAILURES:\n" + sharedFailures.joined(separator: "\n")) }
        if !checkFailures.isEmpty { print("QUICK LOOK FAILURES:\n" + checkFailures.joined(separator: "\n")) }
        if !updateExpected {
            if !unexpectedFailures.isEmpty {
                ok = false
                print("UNEXPECTED DIFFERENCES (fix them, or list them in expected-failures.txt):")
                for key in unexpectedFailures { if let row = rows.first(where: { $0.key == key }) { print("  \(key): Quick Look \(row.quickLook), reading \(row.reading)") } }
            }
            if !unexpectedPasses.isEmpty {
                ok = false
                print("NOW MATCHING (take them off expected-failures.txt):")
                unexpectedPasses.forEach { print("  \($0)") }
            }
        }
        _ = keep
        exit(ok ? 0 : 1)
    }
}
