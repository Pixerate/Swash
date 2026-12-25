import Foundation
import MacAppKitExtras
import SwiftUI
import AppKit
import FlairEffects
import PixerateCore
import PixerateMarkdown

final class TextBox { var text: String; init(_ t: String) { text = t } }
func pump(_ s: Double = 0.15) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
/// Runs the loop until the writing partner has played every fix (up to `limit` seconds), then a turn
/// more for the editor to restyle.
@MainActor func waitForPartner(_ tv: NSTextView, limit: Double = 10) {
    let deadline = Date().addingTimeInterval(limit)
    pump(0.05)
    while Date() < deadline, let coordinator = tv.delegate as? SwashTextView.Coordinator, !coordinator.writingPartner.isIdle { pump(0.02) }
    pump(0.05)
}
func findTextView(in v: NSView) -> NSTextView? {
    if let tv = v as? NSTextView { return tv }
    for s in v.subviews { if let f = findTextView(in: s) { return f } }
    return nil
}

var windows: [NSWindow] = []
/// Waits until every earlier editor's partner has nothing pending. An editor left over from an
/// earlier check can still finish a fix or a pause after it, and record what was kept or undone in
/// the shared stats, which turn a rule off for the next check (two undos do).
@MainActor func settleEarlierPartners(limit: Double = 5) {
    for win in windows { if let view = win.contentView, let tv = findTextView(in: view) { waitForPartner(tv, limit: limit) } }
}
func makeEditor(_ box: TextBox, styled: Bool = true, flavor: MarkdownFlavor = .github, writing: WritingOptions = WritingOptions(), baseURL: URL? = nil) -> NSTextView {
    let binding = Binding<String>(get: { box.text }, set: { box.text = $0 })
    let editor = SwashTextView(text: binding, selectedRange: .constant(nil), selectionRect: .constant(nil),
                               isStyled: styled, flavor: flavor, baseURL: baseURL, writingOptions: writing)
    let host = NSHostingView(rootView: editor.frame(width: 600, height: 600))
    host.frame = NSRect(x: 0, y: 0, width: 600, height: 600)
    let win = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
    win.contentView = host
    windows.append(win)
    host.layoutSubtreeIfNeeded()
    pump(0.3)
    let tv = findTextView(in: host)!
    win.makeFirstResponder(tv)
    return tv
}

/// An editor whose document is being read (READING_AND_WRITING_PLAN.md, PR 3): `controller.activity`
/// holds the model, as `ContentView` sets it.
@MainActor func makeReadingEditor(_ box: TextBox, styled: Bool = true, canWrite: Bool = true,
                                  onFormatCommand: ((SwashEditorController, FormatCommand) -> Void)? = nil) -> (NSTextView, DocumentActivityModel, SwashEditorController) {
    let binding = Binding<String>(get: { box.text }, set: { box.text = $0 })
    let controller = SwashEditorController()
    let model = DocumentActivityModel(canWrite: canWrite, startingIn: .reading)
    controller.activity = model
    let editor = SwashTextView(text: binding, selectedRange: .constant(nil), selectionRect: .constant(nil),
                               isStyled: styled, flavor: .github, controller: controller,
                               onFormatCommand: onFormatCommand.map { handler in { [weak controller] in if let controller { handler(controller, $0) } } })
    let host = NSHostingView(rootView: editor.frame(width: 600, height: 600))
    host.frame = NSRect(x: 0, y: 0, width: 600, height: 600)
    let win = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
    win.contentView = host
    windows.append(win)
    host.layoutSubtreeIfNeeded()
    pump(0.3)
    let tv = findTextView(in: host)!
    win.makeFirstResponder(tv)
    return (tv, model, controller)
}

/// The document screen's editor as `ContentView` hosts it, for the switch from reading to writing:
/// the writing options follow the model, so Focus (by paragraph) and Typewriter turn on when the
/// document enters writing, on SwiftUI's next update.
struct SwitchEditorHost: View {
    let box: TextBox
    let controller: SwashEditorController
    let model: DocumentActivityModel
    var body: some View {
        let box = box
        SwashTextView(text: Binding(get: { box.text }, set: { box.text = $0 }), selectedRange: .constant(nil), selectionRect: .constant(nil),
                      isStyled: true, flavor: .github, controller: controller,
                      writingOptions: WritingOptions(activity: model.activity, focus: .paragraph, typewriter: true, readableColumn: false))
    }
}

@MainActor func makeSwitchEditor(_ box: TextBox) -> (NSTextView, DocumentActivityModel, SwashEditorController) {
    let controller = SwashEditorController()
    let model = DocumentActivityModel(startingIn: .reading)
    controller.activity = model
    let host = NSHostingView(rootView: SwitchEditorHost(box: box, controller: controller, model: model).frame(width: 600, height: 600))
    host.frame = NSRect(x: 0, y: 0, width: 600, height: 600)
    let win = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
    win.contentView = host
    windows.append(win)
    host.layoutSubtreeIfNeeded()
    pump(0.3)
    let tv = findTextView(in: host)!
    win.makeFirstResponder(tv)
    return (tv, model, controller)
}

func caretAfter(_ needle: String, in tv: NSTextView) {
    let r = (tv.string as NSString).range(of: needle)
    tv.setSelectedRange(NSRange(location: r.location + r.length, length: 0))
}
func caretBefore(_ needle: String, in tv: NSTextView) {
    let r = (tv.string as NSString).range(of: needle)
    tv.setSelectedRange(NSRange(location: r.location, length: 0))
}

// Key commands are sent with doCommand(by:) so the text view delegate sees them, exactly as key presses do
var out = ""
var failures: [String] = []
/// Records a probe. When `expect` is given the probe is a regression assertion.
func log(_ id: String, _ before: String, _ after: String, _ note: String = "", expect: String? = nil) {
    out += "## \(id)\nBEFORE: \(before.debugDescription)\nAFTER:  \(after.debugDescription)\n\(note.isEmpty ? "" : "NOTE: \(note)\n")\n"
    if let expected = expect, expected != after {
        failures.append("\(id): expected \(expected.debugDescription), got \(after.debugDescription)")
    }
}

@main
struct InteractionRunner {
    static func main() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        // The checks expect only the editor and the writing partner to change what's typed, so
        // macOS's own autocorrect and capitals stay off whatever this Mac's settings are: a CI
        // runner's account has them on, and turned "so i dont" into "so I don't" with the partner
        // off. Set for this run only, in the argument domain, so nothing is stored. The checks
        // that want the system's autocorrect turn it on for their text view.
        UserDefaults.standard.setVolatileDomain([
            "NSAutomaticSpellingCorrectionEnabled": false,
            "WebAutomaticSpellingCorrectionEnabled": false,
            "NSAutomaticCapitalizationEnabled": false,
        ], forName: UserDefaults.argumentDomain)
        // Likewise the partner animates its fixes whatever the Mac's Reduce Motion setting, since the
        // cursor and paste checks time the animation; AUDIT_REDUCE_MOTION=1 runs them without it.
        WritingPartnerOverlay.reduceMotionOverride = ProcessInfo.processInfo.environment["AUDIT_REDUCE_MOTION"] == "1"

        // 1. Enter at end of bullet item
        do { let b = TextBox("- first item"); let tv = makeEditor(b); caretAfter("first item", in: tv)
             tv.doCommand(by: #selector(NSResponder.insertNewline(_:))); pump(); tv.insertText("second", replacementRange: tv.selectedRange()); pump()
             log("enter-continues-bullet-list", "- first item", b.text, expect: "- first item\n- second") }
        // 2. Enter at end of ordered item
        do { let b = TextBox("1. first"); let tv = makeEditor(b); caretAfter("first", in: tv)
             tv.doCommand(by: #selector(NSResponder.insertNewline(_:))); pump(); tv.insertText("second", replacementRange: tv.selectedRange()); pump()
             log("enter-continues-ordered-list", "1. first", b.text, expect: "1. first\n2. second") }
        // 3. Enter at end of task item
        do { let b = TextBox("- [x] done"); let tv = makeEditor(b); caretAfter("done", in: tv)
             tv.doCommand(by: #selector(NSResponder.insertNewline(_:))); pump(); tv.insertText("next", replacementRange: tv.selectedRange()); pump()
             log("enter-continues-task-list", "- [x] done", b.text, expect: "- [x] done\n- [ ] next") }
        // 4. Tab in list item
        do { let b = TextBox("- a\n- b"); let tv = makeEditor(b); caretAfter("- b", in: tv)
             tv.doCommand(by: #selector(NSResponder.insertTab(_:))); pump()
             log("tab-indents-list-item", "- a\n- b", b.text, expect: "- a\n  - b") }
        // 5. Enter in blockquote
        do { let b = TextBox("> quote"); let tv = makeEditor(b); caretAfter("quote", in: tv)
             tv.doCommand(by: #selector(NSResponder.insertNewline(_:))); pump(); tv.insertText("more", replacementRange: tv.selectedRange()); pump()
             log("enter-continues-quote", "> quote", b.text, expect: "> quote\nmore".replacingOccurrences(of: "\nmore", with: "\n> more")) }
        // 6. Backspace at visual start of heading text
        do { let b = TextBox("## Title"); let tv = makeEditor(b); caretBefore("Title", in: tv)
             tv.doCommand(by: #selector(NSResponder.deleteBackward(_:))); pump()
             log("backspace-at-heading-start", "## Title", b.text, expect: "Title") }
        // 7. Backspace at visual start of bullet text
        do { let b = TextBox("- item"); let tv = makeEditor(b); caretBefore("item", in: tv)
             tv.doCommand(by: #selector(NSResponder.deleteBackward(_:))); pump()
             log("backspace-at-list-start", "- item", b.text, expect: "item") }
        // 7b. Return at the start of a line that opens with hidden bold moves the whole line down
        do { let b = TextBox("first\n**bold** rest"); let tv = makeEditor(b)
             tv.setSelectedRange(NSRange(location: (tv.string as NSString).range(of: "\n").location + 1, length: 0)); pump()
             tv.doCommand(by: #selector(NSResponder.insertNewline(_:))); pump()
             log("enter-before-hidden-bold", "first\n**bold** rest", b.text, "the ** must move down with its line", expect: "first\n\n**bold** rest") }
        do { let b = TextBox("**bold** rest"); let tv = makeEditor(b)
             tv.setSelectedRange(NSRange(location: 0, length: 0)); pump()
             tv.doCommand(by: #selector(NSResponder.insertNewline(_:))); pump()
             log("enter-before-hidden-bold-first-line", "**bold** rest", b.text, expect: "\n**bold** rest") }
        do { let b = TextBox("## **Bold** title"); let tv = makeEditor(b)
             tv.setSelectedRange(NSRange(location: 0, length: 0)); pump()
             let at = tv.selectedRange().location
             tv.doCommand(by: #selector(NSResponder.insertNewline(_:))); pump()
             log("enter-before-hidden-bold-in-heading", "## **Bold** title", b.text, "caret snapped to \(at); heading prefix stays with its line", expect: "\n## **Bold** title") }
        do { let b = TextBox("## Title"); let tv = makeEditor(b)
             tv.setSelectedRange(NSRange(location: 0, length: 0)); pump()
             tv.doCommand(by: #selector(NSResponder.insertNewline(_:))); pump()
             log("enter-at-heading-start", "## Title", b.text, expect: "\n## Title") }
        do { let b = TextBox("- **bold** item"); let tv = makeEditor(b); caretAfter("item", in: tv)
             tv.doCommand(by: #selector(NSResponder.insertNewline(_:))); pump(); tv.insertText("next", replacementRange: tv.selectedRange()); pump()
             log("enter-after-bold-list-item", "- **bold** item", b.text, expect: "- **bold** item\n- next") }
        // 8. Arrow keys across hidden markers: count presses to move from before 'x' to after 'y' in 'x **b** y'
        do { let b = TextBox("x **b** y"); let tv = makeEditor(b); caretAfter("x", in: tv)
             var presses = 0; let target = (tv.string as NSString).range(of: " y").location
             while tv.selectedRange().location < target && presses < 20 { tv.moveRight(nil); presses += 1 }
             log("arrow-keys-hidden-markers", "x **b** y", "presses=\(presses)", "one press per visible character", expect: "presses=3") }
        // 9. Typing right after a bold run: does new text inherit bold / land inside markers?
        do { let b = TextBox("**bold** tail"); let tv = makeEditor(b); caretAfter("bold", in: tv)
             tv.insertText("X", replacementRange: tv.selectedRange()); pump()
             log("type-at-end-of-bold", "**bold** tail", b.text, "caret visually after 'bold' sits before hidden '**' so text lands inside bold") }
        // 10. Undo after typing in a document containing a table
        do { let md = "| A | B |\n|---|---|\n| 1 | 2 |\n\nPara"
             let b = TextBox(md); let tv = makeEditor(b); caretAfter("Para", in: tv)
             tv.insertText("graph", replacementRange: tv.selectedRange()); pump()
             let afterType = b.text
             tv.undoManager?.undo(); pump()
             let afterUndo = b.text
             log("undo-with-table-present", md, afterUndo, "after typing: \(afterType.debugDescription)", expect: md) }
        // 11. Undo after typing in a doc with an image
        do { let md = "![alt](missing.png)\n\nHello"
             let b = TextBox(md); let tv = makeEditor(b); caretAfter("Hello", in: tv)
             tv.insertText(" world", replacementRange: tv.selectedRange()); pump()
             let afterType = b.text
             tv.undoManager?.undo(); pump()
             log("undo-with-image-present", md, b.text, "after typing: \(afterType.debugDescription)") }
        // 12. Undo of plain typing (no attachments)
        do { let md = "Hello"
             let b = TextBox(md); let tv = makeEditor(b); caretAfter("Hello", in: tv)
             tv.insertText(" world", replacementRange: tv.selectedRange()); pump()
             tv.undoManager?.undo(); pump()
             log("undo-plain", md, b.text, expect: "Hello") }
        // 13. Opening doc then typing: are untouched tables reformatted?
        do { let md = "|a|b|\n|-|-|\n|1|2|\n\nx"
             let b = TextBox(md); let tv = makeEditor(b); caretAfter("x", in: tv)
             tv.insertText("y", replacementRange: tv.selectedRange()); pump()
             log("typing-rewrites-untouched-table", md, b.text, "untouched tables must round-trip verbatim", expect: md + "y") }
        // 14. Selection coordinates vs raw markdown (attachments collapse to 1 char)
        do { let md = "![alt](missing.png) target word"
             let b = TextBox(md); let tv = makeEditor(b)
             let r = (tv.string as NSString).range(of: "target")
             let rawR = (md as NSString).range(of: "target")
             log("selection-offset-drift", md, md, "'target' is at storage offset \(r.location) but raw-markdown offset \(rawR.location); ContentView applies bubble actions to document.text using storage offsets → wrong span") }
        // 15. Paste rich text (HTML) into WYSIWYG
        do { let b = TextBox(""); let tv = makeEditor(b)
             let pb = NSPasteboard.general; pb.clearContents()
             pb.setString("<b>Bold</b> and <a href=\"https://x.com\">link</a>", forType: .html)
             pb.setString("Bold and link", forType: .string)
             tv.paste(nil); pump()
             log("paste-html", "(empty) + clipboard HTML '<b>Bold</b> and <a>link</a>'", b.text, expect: "**Bold** and [link](https://x.com)") }
        // 15b. Plain-equivalent HTML pastes as plain text; code-editor HTML keeps its indentation
        do { let b = TextBox(""); let tv = makeEditor(b)
             let pb = NSPasteboard.general; pb.clearContents()
             pb.setString("<p>5 * 3 = 15</p>", forType: .html); pb.setString("5 * 3 = 15", forType: .string)
             tv.paste(nil); pump()
             log("paste-plain-equivalent-html", "<p>5 * 3 = 15</p>", b.text, expect: "5 * 3 = 15") }
        do { let b = TextBox(""); let tv = makeEditor(b)
             let pb = NSPasteboard.general; pb.clearContents()
             pb.setString("<div style=\"white-space: pre;\"><div><span>func a() {</span></div><div><span>    return 1</span></div></div>", forType: .html)
             pb.setString("func a() {\n    return 1", forType: .string)
             tv.paste(nil); pump()
             log("paste-code-editor-html", "VS Code-style HTML", b.text, expect: "func a() {\n    return 1") }
        // 15d. RTF (TextEdit, Pages) converts through HTML
        do { let b = TextBox(""); let tv = makeEditor(b)
             let rich = NSMutableAttributedString(string: "Bold and italic text")
             rich.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 13), range: NSRange(location: 0, length: 4))
             rich.addAttribute(.font, value: NSFontManager.shared.convert(NSFont.systemFont(ofSize: 13), toHaveTrait: .italicFontMask), range: NSRange(location: 9, length: 6))
             let rtf = try! rich.data(from: NSRange(location: 0, length: rich.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
             let pb = NSPasteboard.general; pb.clearContents()
             pb.setData(rtf, forType: .rtf); pb.setString(rich.string, forType: .string)
             tv.paste(nil); pump()
             log("paste-rtf", "RTF: **Bold** and *italic* text", b.text, expect: "**Bold** and *italic* text") }
        // 15c. Copy within Swash pastes the exact Markdown (tables and images included)
        do { let md = "| A | B |\n|---|---|\n| ![i](x.png) | **b** |\n\nPara *x*"
             let src = TextBox(md); let tv1 = makeEditor(src); tv1.selectAll(nil); tv1.copy(nil); pump()
             let dst = TextBox(""); let tv2 = makeEditor(dst); tv2.paste(nil); pump()
             log("copy-paste-roundtrip", md, dst.text, expect: md) }
        // 16. Copy from WYSIWYG → plain-text clipboard content
        do { let md = "**bold** and [link](https://x.com)"
             let b = TextBox(md); let tv = makeEditor(b); tv.selectAll(nil); tv.copy(nil); pump()
             log("copy-plain-flavor", md, NSPasteboard.general.string(forType: .string) ?? "nil", "plain-text flavour should be raw markdown") }
        // 17. Typing '---' then Enter — live HR?
        do { let b = TextBox("Para\n"); let tv = makeEditor(b); tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
             tv.insertText("---", replacementRange: tv.selectedRange()); pump()
             log("type-hr-under-paragraph", "Para\\n + '---'", b.text, "'Para' immediately becomes a setext H2 and '---' disappears (no blank line)") }

        // 18. Consecutive keystrokes after a table keep the caret in place
        do { let md = "| A | B |\n|---|---|\n| 1 | 2 |\n\nPara"
             let b = TextBox(md); let tv = makeEditor(b); caretAfter("Para", in: tv)
             for ch in ["a", "b", "c"] { tv.insertText(ch, replacementRange: tv.selectedRange()); pump() }
             log("consecutive-typing-after-table", md, b.text, expect: md + "abc") }
        // 19. Consecutive keystrokes between two images
        do { let md = "![a](x.png) mid ![b](y.png) end"
             let b = TextBox(md); let tv = makeEditor(b); caretAfter("mid", in: tv)
             for ch in ["1", "2"] { tv.insertText(ch, replacementRange: tv.selectedRange()); pump() }
             tv.undoManager?.undo(); pump()
             let afterUndo = b.text
             tv.undoManager?.redo(); pump()
             log("typing-undo-redo-between-images", md, b.text, "after undo: \(afterUndo.debugDescription)", expect: "![a](x.png) mid12 ![b](y.png) end")
             if afterUndo != md { failures.append("typing-undo-redo-between-images: undo expected original, got \(afterUndo.debugDescription)") } }

        // 22. Arrow keys back across hidden markers, and a click at line start lands on the content
        do { let b = TextBox("x **b** y"); let tv = makeEditor(b); caretAfter("y", in: tv)
             var presses = 0; let target = (tv.string as NSString).range(of: "x").location + 1
             while tv.selectedRange().location > target && presses < 20 { tv.doCommand(by: #selector(NSResponder.moveLeft(_:))); presses += 1 }
             log("arrow-left-hidden-markers", "x **b** y", "presses=\(presses)", expect: "presses=4") }
        do { let b = TextBox("## Title"); let tv = makeEditor(b); tv.setSelectedRange(NSRange(location: 0, length: 0)); pump()
             tv.insertText("New ", replacementRange: tv.selectedRange()); pump()
             log("click-line-start-types-into-heading", "## Title", b.text, expect: "## New Title") }
        do { let b = TextBox("```\ncode\n```\nafter"); let tv = makeEditor(b); caretAfter("code", in: tv)
             tv.doCommand(by: #selector(NSResponder.moveRight(_:))); pump()
             tv.insertText("X", replacementRange: tv.selectedRange()); pump()
             log("arrow-over-collapsed-fence-line", "```\ncode\n```\nafter", b.text, expect: "```\ncode\n```\nXafter") }
        
        // 23. Clicking a task checkbox toggles it (and undo restores it)
        func clickCheckbox(_ tv: NSTextView, line index: Int) {
            guard let lm = tv.layoutManager, let storage = tv.textStorage else { return }
            var markers: [NSRange] = []
            storage.enumerateAttribute(.listMarker, in: NSRange(location: 0, length: storage.length)) { v, r, _ in if v != nil { markers.append(r) } }
            guard index < markers.count else { return }
            let r = markers[index]
            let glyph = lm.glyphIndexForCharacter(at: NSMaxRange(r))
            let lineRect = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let contentX = lineRect.minX + lm.location(forGlyphAt: glyph).x
            let containerPoint = NSPoint(x: contentX - 14, y: lineRect.midY)
            let viewPoint = NSPoint(x: containerPoint.x + tv.textContainerOrigin.x, y: containerPoint.y + tv.textContainerOrigin.y)
            let windowPoint = tv.convert(viewPoint, to: nil)
            let event = NSEvent.mouseEvent(with: .leftMouseDown, location: windowPoint, modifierFlags: [], timestamp: 0,
                                           windowNumber: tv.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            tv.mouseDown(with: event)
        }
        do { let md = "- [ ] first\n- [x] second"
             let b = TextBox(md); let tv = makeEditor(b)
             clickCheckbox(tv, line: 0); pump()
             let afterFirst = b.text
             clickCheckbox(tv, line: 1); pump()
             let afterSecond = b.text
             tv.undoManager?.undo(); pump()
             log("checkbox-click-toggles", md, afterFirst + " | " + afterSecond + " | undo: " + b.text,
                 expect: "- [x] first\n- [x] second | - [x] first\n- [ ] second | undo: - [x] first\n- [x] second") }
        
        // 24. "/" on an empty line opens the block menu; the chosen block replaces the slash
        SwashTextView.Coordinator.blockMenuPresenter = { _, _, choose in choose(.heading2) }
        do { let b = TextBox("Intro\n"); let tv = makeEditor(b)
             tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
             tv.insertText("/", replacementRange: tv.selectedRange()); pump(0.3)
             tv.insertText("Title", replacementRange: tv.selectedRange()); pump()
             log("slash-menu-heading", "Intro\n + '/' → Heading 2", b.text, expect: "Intro\n## Title") }
        SwashTextView.Coordinator.blockMenuPresenter = { _, _, choose in choose(.todoList) }
        do { let b = TextBox("- a\n- "); let tv = makeEditor(b)
             tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
             tv.insertText("/", replacementRange: tv.selectedRange()); pump(0.3)
             tv.insertText("task", replacementRange: tv.selectedRange()); pump()
             log("slash-menu-in-list-item", "- a\n- + '/' → To-do", b.text, expect: "- a\n- [ ] task") }
        var presented = false
        SwashTextView.Coordinator.blockMenuPresenter = { _, _, choose in presented = true; choose(nil) }
        do { let b = TextBox("and/or"); let tv = makeEditor(b); caretAfter("and", in: tv)
             tv.insertText("/", replacementRange: tv.selectedRange()); pump(0.3)
             log("slash-mid-sentence-no-menu", "and/or", "\(b.text) presented=\(presented)", expect: "and//or presented=false") }
        do { let b = TextBox(""); let tv = makeEditor(b)
             tv.insertText("/", replacementRange: tv.selectedRange()); pump(0.3)
             log("slash-menu-dismissed-keeps-slash", "'/' then Escape", "\(b.text) presented=\(presented)", expect: "/ presented=true") }
        
        // 25. Code block language badge: shown, and clicking it changes the fence's language
        SwashTextView.Coordinator.languageMenuPresenter = { _, _, _, choose in choose(.some("python")) }
        do { let md = "Intro\n\n```swift\nlet x = 1\n```"
             let b = TextBox(md); let tv = makeEditor(b)
             var badges: [String] = []
             var badgeRange = NSRange(location: NSNotFound, length: 0)
             tv.textStorage!.enumerateAttribute(.codeBadge, in: NSRange(location: 0, length: tv.textStorage!.length)) { v, r, _ in
                 if let info = v as? CodeBadgeInfo { badges.append(info.title); badgeRange = r } }
             if badgeRange.location != NSNotFound, let lm = tv.layoutManager {
                 let lineRect = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: badgeRange.location), effectiveRange: nil)
                 let rect = CodeBadgeInfo(language: "swift").rect(in: lineRect)
                 let viewPoint = NSPoint(x: rect.midX + tv.textContainerOrigin.x, y: rect.midY + tv.textContainerOrigin.y)
                 let event = NSEvent.mouseEvent(with: .leftMouseDown, location: tv.convert(viewPoint, to: nil), modifierFlags: [], timestamp: 0,
                                                windowNumber: tv.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                 tv.mouseDown(with: event); pump()
             }
             log("code-language-badge", md, "badges=\(badges) | \(b.text)", expect: "badges=[\"SWIFT\"] | Intro\n\n```python\nlet x = 1\n```") }

        // 25b. Syntax colours: whole-block tokens (a block comment across lines), placed after block-quote prefixes
        do { let md = "```js\nconst a = 1 /* one\ntwo */ + 2\n```\n\n> ```py\n> s = '''x\n> y'''\n> ```"
             let b = TextBox(md); let tv = makeEditor(b)
             let storage = tv.textStorage!
             let ns = storage.string as NSString
             func kind(of needle: String) -> String {
                 let r = ns.range(of: needle)
                 guard r.location != NSNotFound, let color = storage.attribute(.foregroundColor, at: r.location, effectiveRange: nil) as? NSColor else { return "missing" }
                 return CodeTokenKind.allCases.first { CodeHighlightTheme.color(for: $0) == color }?.rawValue ?? "plain"
             }
             let result = ["const", "1", "one", "two", "+", "2", "s =", "x", "y'''"].map { "\($0)=\(kind(of: $0))" }.joined(separator: " ")
             log("code-syntax-colours", md, result, expect: "const=keyword 1=number one=comment two=comment +=plain 2=number s ==plain x=string y'''=string") }

        // 26. Incremental restyling must match a full restyle exactly
        func fingerprint(_ tv: NSTextView) -> String {
            guard let storage = tv.textStorage else { return "" }
            var out = ""
            storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length), options: []) { attrs, range, _ in
                let text = (storage.string as NSString).substring(with: range)
                var parts = [text.debugDescription]
                if let f = attrs[.font] as? NSFont { parts.append("\(f.fontName)@\(f.pointSize)") }
                if let c = attrs[.foregroundColor] as? NSColor { parts.append(c.description) }
                if let p = attrs[.paragraphStyle] as? NSParagraphStyle { parts.append("p\(p.headIndent)/\(p.firstLineHeadIndent)/\(p.tailIndent)/\(p.textBlocks.count)") }
                if let m = attrs[.listMarker] as? ListMarkerInfo { parts.append("m\(m.text)@\(m.indent)") }
                if attrs[.link] != nil { parts.append("link") }
                if attrs[.strikethroughStyle] != nil { parts.append("strike") }
                if let a = attrs[.attachment] { parts.append(a is TableTextAttachment ? "TABLE" : "IMAGE") }
                if attrs[.codeBadge] != nil { parts.append("badge") }
                out += parts.joined(separator: " ") + "\n"
            }
            return out
        }
        let base = "# Title\n\nIntro with **bold** and ![img](x.png) here.\n\n- one\n- two\n\n| A | B |\n|---|---|\n| 1 | 2 |\n\n> quote\n\n```swift\nlet x = 1\n```\n\nLast paragraph."
        let scenarios: [(String, String, String, Bool)] = [
            ("type in paragraph", "Intro with", " more", true),
            ("make bold", "Last", "**", true),
            ("open a fence", "Intro", "\n```\n", true),
            ("type in list", "- one", " item", true),
            ("new list item", "- two", "\n- three", true),
            ("setext underline", "Last paragraph.", "\n---", true),
            ("type in quote", "> quote", " text", true),
            ("before table", "- two", "\n\nPara before table", true),
            ("in code", "let x", "y", true),
            ("open block comment in code", "let x", " /*", true),
            ("open string in code", "let x =", " \"", true),
            ("at start", "# Title", "!", true),
            ("at end", "Last paragraph.", " End", true),
            ("add reference definition", "Last paragraph.", "\n\n[r]: https://r.com", false),
        ]
        for (name, anchor, insertion, expectIncremental) in scenarios {
            let b = TextBox(base); let tv = makeEditor(b)
            let coordinator = tv.delegate as! SwashTextView.Coordinator
            caretAfter(anchor, in: tv)
            let before = coordinator.incrementalPassCount
            tv.insertText(insertion, replacementRange: tv.selectedRange()); pump(0.3)
            let usedIncremental = coordinator.incrementalPassCount > before
            let incremental = fingerprint(tv)
            coordinator.forceFullRestyle = true
            coordinator.highlightMarkdown(in: tv); pump(0.1)
            let full = fingerprint(tv)
            let same = incremental == full
            log("incremental-\(name.replacingOccurrences(of: " ", with: "-"))", "\(anchor) + \(insertion.debugDescription)",
                "path=\(usedIncremental ? "incremental" : "full") matchesFull=\(same)",
                same ? "" : "first difference: \(zip(incremental.split(separator: "\n"), full.split(separator: "\n")).first(where: { $0 != $1 }).map { "\($0) vs \($1)" } ?? "length")",
                expect: "path=\(expectIncremental ? "incremental" : "full") matchesFull=true")
        }
        
        // A table cell edit (changing the table's length) keeps the next keystroke incremental
        do {
            let b = TextBox(base); let tv = makeEditor(b)
            let coordinator = tv.delegate as! SwashTextView.Coordinator
            var table: TableTextAttachment? = nil
            tv.textStorage!.enumerateAttribute(.attachment, in: NSRange(location: 0, length: tv.textStorage!.length), options: []) { v, _, stop in
                if let t = v as? TableTextAttachment { table = t; stop.pointee = true }
            }
            var data = table!.tableData
            data.rows[0][0] = "longer cell"
            table!.onUpdate?(data); pump(0.2)
            let textAfterCell = b.text
            caretAfter("Last paragraph.", in: tv)
            let before = coordinator.incrementalPassCount
            tv.insertText("!", replacementRange: tv.selectedRange()); pump(0.3)
            let usedIncremental = coordinator.incrementalPassCount > before
            let incremental = fingerprint(tv)
            coordinator.forceFullRestyle = true
            coordinator.highlightMarkdown(in: tv); pump(0.1)
            log("incremental-after-table-cell-edit", "cell 1 → \"longer cell\", then type",
                "path=\(usedIncremental ? "incremental" : "full") matchesFull=\(incremental == fingerprint(tv)) cellSaved=\(textAfterCell.contains("| longer cell |")) typed=\(b.text.hasSuffix("Last paragraph.!"))",
                expect: "path=incremental matchesFull=true cellSaved=true typed=true")
        }

        // Braces pair inside math and the closing one is stepped over; outside math they don't pair
        do {
            let b = TextBox("Energy $E=mc^$ here, {plain}"); let tv = makeEditor(b)
            caretAfter("mc^", in: tv)
            for ch in ["{", "2", "}"] { tv.insertText(ch, replacementRange: tv.selectedRange()); pump(0.2) }
            tv.insertText("!", replacementRange: tv.selectedRange()); pump(0.2)
            caretAfter("{plain", in: tv)
            tv.insertText("{", replacementRange: tv.selectedRange()); pump(0.2)
            log("math-brace-pairing", "type { 2 } ! inside $…$, then { outside", b.text, expect: "Energy $E=mc^{2}!$ here, {plain{}")
        }

        // 20. Enter on an empty item leaves the list; Backspace with the caret before the hidden marker
        do { let b = TextBox("- a\n- b"); let tv = makeEditor(b); caretAfter("b", in: tv)
             tv.doCommand(by: #selector(NSResponder.insertNewline(_:))); pump(); tv.doCommand(by: #selector(NSResponder.insertNewline(_:))); pump()
             tv.insertText("after", replacementRange: tv.selectedRange()); pump()
             log("enter-twice-exits-list", "- a\n- b", b.text, expect: "- a\n- b\n\nafter") }
        do { let b = TextBox("- item"); let tv = makeEditor(b); tv.setSelectedRange(NSRange(location: 0, length: 0))
             tv.doCommand(by: #selector(NSResponder.deleteBackward(_:))); pump()
             log("backspace-at-line-start-before-hidden-marker", "- item", b.text, expect: "item") }
        // 21. Structural edits are undoable
        do { let b = TextBox("- a"); let tv = makeEditor(b); caretAfter("a", in: tv)
             tv.doCommand(by: #selector(NSResponder.insertNewline(_:))); pump(); tv.undoManager?.undo(); pump()
             log("enter-continuation-undo", "- a", b.text, expect: "- a") }

        // 22. Scroll sync: registered scroll views follow each other directly, and one created later
        //     (a view-mode switch between Formatted and Source) starts at the shared position
        do { let sync = ScrollSync()
             func pane() -> NSScrollView {
                 let sv = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
                 sv.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 5000))
                 sv.contentView.postsBoundsChangedNotifications = true
                 NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: sv.contentView, queue: nil) { _ in
                     sync.scrollViewDidScroll(sv)
                 }
                 sync.register(sv); return sv
             }
             let editorPane = pane(), otherPane = pane(); pump()
             editorPane.contentView.scroll(to: NSPoint(x: 0, y: 420)); editorPane.reflectScrolledClipView(editorPane.contentView)
             let followed = otherPane.contentView.bounds.origin.y
             let laterPane = pane(); pump()
             log("scroll-sync", "scroll editor to 420", "other=\(Int(followed)) newPane=\(Int(laterPane.contentView.bounds.origin.y))",
                 expect: "other=420 newPane=420") }

        // 23. Preview: a vertical gesture that starts over a table or code block scrolls the preview,
        //     a horizontal one stays with the nested view, and mouse wheels are routed per event
        do { let filler = (1...30).map { "Paragraph \($0) of filler text." }.joined(separator: "\n\n")
             let md = filler + "\n\n```swift\nlet x = 1\n```\n\n| A | B |\n|---|---|\n| 1 | 2 |\n\n" + filler
             let host = NSHostingView(rootView: MarkdownPreviewView(text: md, flavor: .github).frame(width: 500, height: 600))
             host.frame = NSRect(x: 0, y: 0, width: 500, height: 600)
             let win = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
             win.contentView = host; windows.append(win)
             func allScrollViews(in v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(allScrollViews) }
             // Wait for the preview, its code block and its table to lay out (about 0.3–0.5 s on a busy
             // Mac) rather than a fixed time: until then the outer document is 0 pt tall
             let laidOut = Date().addingTimeInterval(3)
             repeat { pump(0.05) } while Date() < laidOut && !(allScrollViews(in: host).count >= 3
                 && allScrollViews(in: host).contains { ($0.documentView?.frame.height ?? 0) > host.frame.height })
             let all = allScrollViews(in: host)
             let outer = all.max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }!
             let nested = all.filter { $0 !== outer && $0.isDescendant(of: outer) }
             // Bring the first nested view on screen and aim at its centre
             if let first = nested.first, let doc = outer.documentView {
                 let r = first.convert(first.bounds, to: doc)
                 outer.contentView.scroll(to: NSPoint(x: 0, y: max(0, r.midY - 300))); outer.reflectScrolledClipView(outer.contentView); pump()
             }
             let router = NestedScrollRouter(scrollView: outer)
             let overNested = nested.first.map { $0.convert(NSPoint(x: $0.bounds.midX, y: $0.bounds.midY), to: nil) } ?? .zero
             let overText = outer.convert(NSPoint(x: 250, y: outer.contentView.bounds.minY + 5), to: nil)
             let v = (dx: CGFloat(0), dy: CGFloat(-6)), h = (dx: CGFloat(-6), dy: CGFloat(1))
             func f(_ p: NSEvent.Phase, _ m: NSEvent.Phase = [], _ d: (dx: CGFloat, dy: CGFloat), _ at: NSPoint) -> String {
                 router.shouldForward(phase: p, momentumPhase: m, deltaX: d.dx, deltaY: d.dy, pointInWindow: at) ? "Y" : "n"
             }
             let gesture = [f(.began, [], v, overNested), f(.changed, [], h, overText), f([], .changed, v, overText), f([], .ended, v, overText), f([], .changed, v, overText)].joined()
             let horizontal = [f(.began, [], h, overNested), f(.changed, [], v, overNested)].joined()
             let wheel = [f([], [], v, overNested), f([], [], h, overNested), f([], [], v, overText)].joined()
             log("preview-nested-scroll-routing", "\(nested.count) nested scroll views", "gesture=\(gesture) horizontal=\(horizontal) wheel=\(wheel)",
                 expect: "gesture=YYYYn horizontal=nn wheel=Ynn") }

        // Callouts: change type, back to a plain quote, quote → callout, paragraph → callout
        do {
            func run(_ md: String, _ select: String, _ type: AlertType?) -> String {
                let r = (md as NSString).range(of: select)
                return MarkdownFormatting(text: md).setAlertType(type, selection: r)?.text ?? "nil"
            }
            log("callout-change-type", "> [!NOTE]\n> body", run("> [!NOTE]\n> body", "body", .warning), expect: "> [!WARNING]\n> body")
            log("callout-to-plain-quote", "> [!TIP]\n> body", run("> [!TIP]\n> body", "body", nil), expect: "> body")
            log("quote-to-callout", "> body", run("> body", "body", .tip), expect: "> [!TIP]\n> body")
            log("paragraph-to-callout", "one\ntwo", run("one\ntwo", "one\ntwo", .caution), expect: "> [!CAUTION]\n> one\n> two")
            let nested = "- item\n\n  > [!NOTE]\n  > body"
            log("callout-in-list-change-type", nested, run(nested, "body", .important), expect: "- item\n\n  > [!IMPORTANT]\n  > body")
            log("callout-type-detected", "> [!CAUTION]\n> body",
                "\(MarkdownFormatting(text: "> [!CAUTION]\n> body").alertType(at: NSRange(location: 15, length: 2)).map { "\($0)" } ?? "nil")", expect: "caution")
        }
        // Images: alt text, width (Markdown ↔ <img>), source
        do {
            var image = MarkdownImageSource(markdown: "![old alt](<pics/a b.png> \"T\")")!
            log("image-parse", "![old alt](<pics/a b.png> \"T\")", "\(image.source)|\(image.alt)|\(image.title ?? "-")|\(image.width.map(String.init) ?? "-")", expect: "pics/a b.png|old alt|T|-")
            image.alt = "new [alt]"
            log("image-alt", "", image.markdown, expect: "![new \\[alt\\]](<pics/a b.png> \"T\")")
            image.width = 200
            log("image-width", "", image.markdown, expect: "<img src=\"pics/a b.png\" alt=\"new [alt]\" title=\"T\" width=\"200\">")
            let reparsed = MarkdownImageSource(markdown: image.markdown)!
            log("image-width-roundtrip", "", "\(reparsed.source)|\(reparsed.alt)|\(reparsed.title ?? "-")|\(reparsed.width.map(String.init) ?? "-")", expect: "pics/a b.png|new [alt]|T|200")
            var plain = reparsed
            plain.width = nil
            plain.source = "x.png"
            log("image-original-size", "", plain.markdown, expect: "![new \\[alt\\]](x.png \"T\")")
            let doc = "Intro\n\n<img src=\"a.png\" alt=\"A\" width=\"200\">\n\nEnd"
            let r = (doc as NSString).range(of: "<img src=\"a.png\" alt=\"A\" width=\"200\">")
            log("image-html-block-found", doc, MarkdownFormatting(text: doc).image(exactly: r) != nil ? "found" : "missing", expect: "found")
            log("relative-image-source", "", MarkdownImageSource.source(for: URL(fileURLWithPath: "/docs/pics/my image.png"), relativeTo: URL(fileURLWithPath: "/docs/note.md")), expect: "pics/my%20image.png")
        }
        // An <img> on its own line (what resizing writes) shows as an image in the editor
        do {
            let b = TextBox("Intro\n\n<img src=\"missing.png\" alt=\"A\" width=\"200\">\n\nEnd"); let tv = makeEditor(b)
            var images = 0
            tv.textStorage!.enumerateAttribute(.attachment, in: NSRange(location: 0, length: tv.textStorage!.length), options: []) { v, _, _ in
                if v is ImageTextAttachment { images += 1 }
            }
            log("image-html-block-attachment", b.text, "images=\(images) roundtrip=\(b.text.contains("width=\"200\""))", expect: "images=1 roundtrip=true")
        }
        // Footnotes: insert numbering, lookup, delete
        do {
            let text = "See this[^1] and that.\n\n[^1]: First."
            let caret = (text as NSString).range(of: "that").location + 4
            let inserted = MarkdownFormatting(text: text).insertFootnote(selection: NSRange(location: caret, length: 0))
            log("footnote-insert", text, inserted.map { "\($0.text)|caret=\($0.selection.location == ($0.text as NSString).length)" } ?? "nil",
                expect: "See this[^1] and that[^2].\n\n[^1]: First.\n[^2]: |caret=true")
            let fresh = MarkdownFormatting(text: "Plain text").insertFootnote(selection: NSRange(location: 5, length: 0))?.text ?? "nil"
            log("footnote-insert-first", "Plain text", fresh, expect: "Plain[^1] text\n\n[^1]: ")
            let formatting = MarkdownFormatting(text: text)
            let onRef = formatting.footnote(at: NSRange(location: (text as NSString).range(of: "[^1]").location + 1, length: 0))
            let onDef = formatting.footnote(at: NSRange(location: (text as NSString).range(of: "First").location, length: 0))
            log("footnote-lookup", text, "ref=\(onRef.map { "\($0.label):\($0.isDefinition):\($0.definitionContent.map { (text as NSString).substring(with: $0) } ?? "-")" } ?? "nil") def=\(onDef.map { "\($0.isDefinition):\($0.references.count)" } ?? "nil")",
                expect: "ref=1:false:First. def=true:1")
            log("footnote-delete", text, formatting.deleteFootnote(label: "1", selection: NSRange(location: 0, length: 0))?.text ?? "nil", expect: "See this and that.\n\n")
            let slash = MarkdownEditingCommands.insertBlock(.footnote, text: "Hello /", slashLocation: 6)?.text ?? "nil"
            log("footnote-slash-menu", "Hello /", slash, expect: "Hello [^1]\n\n[^1]: ")
        }
        // Clicking a footnote reference shows its definition, and the definition's label goes back
        do {
            let b = TextBox("See this[^1] and that.\n\n[^1]: First."); let tv = makeEditor(b)
            let coordinator = tv.delegate as! SwashTextView.Coordinator
            coordinator.followFootnote(FootnoteLink(label: "1", isDefinition: false), in: tv); pump()
            let atDefinition = (tv.string as NSString).substring(from: tv.selectedRange().location).hasPrefix("First.")
            coordinator.followFootnote(FootnoteLink(label: "1", isDefinition: true), in: tv); pump()
            let atReference = (tv.string as NSString).substring(from: tv.selectedRange().location).hasPrefix("[^1] and")
            var tagged = 0
            tv.textStorage!.enumerateAttribute(.footnoteLink, in: NSRange(location: 0, length: tv.textStorage!.length), options: []) { v, _, _ in if v != nil { tagged += 1 } }
            log("footnote-navigation", b.text, "definition=\(atDefinition) reference=\(atReference) tagged=\(tagged)", expect: "definition=true reference=true tagged=2")
        }
        // Tables: editing a cell ends the editor's selection; typing after a table keeps its view;
        // the attachment is as tall as the table's content
        do {
            let b = TextBox("Intro text here.\n\n| A | B |\n|---|---|\n| 1 | 2 |\n\nAfter table."); let tv = makeEditor(b)
            tv.display(); pump(0.3)
            var table: TableTextAttachment? = nil
            tv.textStorage!.enumerateAttribute(.attachment, in: NSRange(location: 0, length: tv.textStorage!.length), options: []) { v, _, stop in
                if let t = v as? TableTextAttachment { table = t; stop.pointee = true }
            }
            let hosting = table?.cell.hostingView
            tv.setSelectedRange((tv.string as NSString).range(of: "Intro text")); pump()
            hosting?.rootView.onBeginEditing?(); pump()
            let collapsed = tv.selectedRange().length == 0
            let fits = hosting.map { abs($0.frame.height - ceil(max(44, $0.fittingSize.height))) < 1 } ?? false
            caretAfter("After table.", in: tv)
            tv.insertText(" More", replacementRange: tv.selectedRange()); pump(0.3)
            var after: TableTextAttachment? = nil
            tv.textStorage!.enumerateAttribute(.attachment, in: NSRange(location: 0, length: tv.textStorage!.length), options: []) { v, _, stop in
                if let t = v as? TableTextAttachment { after = t; stop.pointee = true }
            }
            log("table-cell-focus-and-reuse", b.text, "selectionCleared=\(collapsed) heightFits=\(fits) tableKept=\(after != nil && after === table)",
                expect: "selectionCleared=true heightFits=true tableKept=true")
        }

        // A table wider than the editor fits it: the widest columns narrow and their cells wrap,
        // the attachment is as tall as the wrapped table, and a wider editor fits it again
        do {
            let long = "A long cell that keeps going well past the width of the editor so that it has to wrap onto more lines"
            let b = TextBox("| Name | Description | Notes |\n|---|---|---|\n| One | \(long) | \(long) |\n\nAfter table.")
            let tv = makeEditor(b)
            tv.display(); pump(0.3)
            var table: TableTextAttachment? = nil
            tv.textStorage!.enumerateAttribute(.attachment, in: NSRange(location: 0, length: tv.textStorage!.length), options: []) { v, _, stop in
                if let t = v as? TableTextAttachment { table = t; stop.pointee = true }
            }
            let hosting = table?.cell.hostingView
            let container = tv.textContainer!.size.width
            let fits = hosting.map { $0.fittingSize.width <= container + 0.5 } ?? false
            let heightFits = hosting.map { abs($0.frame.height - ceil(max(44, $0.fittingSize.height))) < 1 } ?? false
            let wrapped = (hosting?.frame.height ?? 0) > 120
            let natural: [CGFloat] = [110, 700, 700]
            let fitted = InteractiveTableView.fittedColumnWidths(natural, available: 500, wordWidths: [60, 90, 90], minimum: 80)
            let narrow = InteractiveTableView.fittedColumnWidths(natural, available: 200, wordWidths: [60, 90, 90], minimum: 80)
            let roomy = InteractiveTableView.fittedColumnWidths(natural, available: 2000, minimum: 80)
            log("table-fits-editor-width", b.text,
                "fits=\(fits) heightFits=\(heightFits) wrapped=\(wrapped) fitted=\(fitted.map { Int($0) }) narrow=\(narrow.map { Int($0) }) roomy=\(roomy == natural)",
                expect: "fits=true heightFits=true wrapped=true fitted=[110, 195, 195] narrow=[80, 80, 80] roomy=true")
        }

        // Focus mode and typewriter scrolling
        do { let text = "One sentence. Two three here. Four." as NSString
             let caret = NSRange(location: text.range(of: "three").location, length: 0)
             let sentence = text.substring(with: FocusUnit.range(.sentence, around: caret, in: text))
             let paragraph = text.substring(with: FocusUnit.range(.paragraph, around: caret, in: text))
             log("focus-range", text as String, "sentence=\(sentence) paragraph=\(paragraph)",
                 expect: "sentence=Two three here.  paragraph=One sentence. Two three here. Four.") }
        do { let b = TextBox("First **paragraph**.\n\nSecond paragraph.\n\nThird paragraph.")
             let tv = makeEditor(b, writing: WritingOptions(focus: .paragraph)); pump(0.3)
             caretAfter("Second", in: tv); pump()
             let storage = tv.string as NSString
             func dimmed(_ needle: String) -> String {
                 let at = storage.range(of: needle).location
                 return tv.layoutManager?.temporaryAttribute(.foregroundColor, atCharacterIndex: at, effectiveRange: nil) == nil ? "clear" : "dim"
             }
             let hiddenMarker = storage.range(of: "**").location
             let marker = hiddenMarker == NSNotFound ? "collapsed" :
                 (tv.layoutManager?.temporaryAttribute(.foregroundColor, atCharacterIndex: hiddenMarker, effectiveRange: nil) == nil ? "hidden" : "revealed")
             log("focus-dims-other-paragraphs", b.text, "first=\(dimmed("First")) second=\(dimmed("Second")) third=\(dimmed("Third")) marker=\(marker)",
                 expect: "first=dim second=clear third=dim marker=hidden") }
        do { let b = TextBox((1...120).map { "Line \($0)" }.joined(separator: "\n"))
             let tv = makeEditor(b, styled: false, writing: WritingOptions(typewriter: true)); pump(0.3)
             caretAfter("Line 70", in: tv); pump()
             let clip = tv.enclosingScrollView!.contentView
             let glyph = tv.layoutManager!.glyphIndexForCharacter(at: tv.selectedRange().location - 1)
             let line = tv.layoutManager!.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
             let offset = line.midY + tv.textContainerOrigin.y - clip.bounds.origin.y
             log("typewriter-centres-caret", "caret on line 70 of 120", abs(offset - clip.bounds.height / 2) < 2 ? "centred" : "offset \(offset) of \(clip.bounds.height)",
                 expect: "centred") }

        // Typography settings (font, text size, line width, theme)
        do { let t = EditorTypography()
             log("typography-defaults", "EditorTypography()",
                 "size=\(t.textSize) body=\(t.bodyFont == NSFont.systemFont(ofSize: 14)) source=\(t.sourceFont.pointSize) h1=\(t.scaled(MarkdownEditorStyler.headingSize(1))) accent=\(t.accentColor == .controlAccentColor) link=\(t.linkColor == .systemBlue) previewBody=\(t.previewFont() == .body) column=\(t.readableColumnWidth)",
                 expect: "size=14.0 body=true source=13.5 h1=24.0 accent=true link=true previewBody=true column=700.0") }
        do { let t = EditorTypography(font: .serif, textSize: 21)
             let serif = t.bodyFont.fontName.contains("NewYork")
             log("typography-scaled-values", "serif, 21 pt",
                 "scale=\(t.scale) h1=\(t.scaled(MarkdownEditorStyler.headingSize(1))) serif=\(serif) mono=\(EditorTypography(font: .mono).bodyFont.isFixedPitch) column=\(t.readableColumnWidth)",
                 expect: "scale=1.5 h1=36.0 serif=true mono=true column=1050.0") }
        do { // Styling uses the settings, and a change restyles the open editor in place
             let b = TextBox("# Title\n\nBody with `code` and [link](https://example.com).")
             let binding = Binding<String>(get: { b.text }, set: { b.text = $0 })
             func view(_ t: EditorTypography) -> some View {
                 SwashTextView(text: binding, selectedRange: .constant(nil), selectionRect: .constant(nil),
                               isStyled: true, flavor: .github, typography: t).frame(width: 600, height: 600)
             }
             let host = NSHostingView(rootView: view(EditorTypography()))
             host.frame = NSRect(x: 0, y: 0, width: 600, height: 600)
             let win = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
             win.contentView = host; windows.append(win); host.layoutSubtreeIfNeeded(); pump(0.3)
             let tv = findTextView(in: host)!
             func probe() -> String {
                 let s = tv.string as NSString, storage = tv.textStorage!
                 func font(_ needle: String) -> NSFont { storage.attribute(.font, at: s.range(of: needle).location, effectiveRange: nil) as! NSFont }
                 func color(_ needle: String) -> NSColor? { storage.attribute(.foregroundColor, at: s.range(of: needle).location, effectiveRange: nil) as? NSColor }
                 let serif = font("Body").fontName.contains("NewYork")
                 return "body=\(font("Body").pointSize)\(serif ? " serif" : "") h1=\(font("Title").pointSize) code=\(font("code").pointSize)\(font("code").isFixedPitch ? " mono" : "") codeTeal=\(color("code") == .systemTeal) linkTeal=\(color("link") == .systemTeal) paper=\(tv.backgroundColor == EditorTheme.paper.background)"
             }
             let before = probe()
             host.rootView = view(EditorTypography(font: .serif, textSize: 21, theme: .ocean)); pump(0.3)
             let after = probe()
             host.rootView = view(EditorTypography(theme: .paper)); pump(0.3)
             let paper = probe()
             log("typography-live-restyle", before, after + " | " + paper,
                 expect: "body=21.0 serif h1=36.0 code=20.0 mono codeTeal=true linkTeal=true paper=false | body=14.0 h1=24.0 code=13.0 mono codeTeal=false linkTeal=false paper=true")
             log("typography-default-styling", "default typography", before,
                 expect: "body=14.0 h1=24.0 code=13.0 mono codeTeal=false linkTeal=false paper=false") }
        do { // Source mode follows the text size, staying monospaced
             let b = TextBox("Plain source")
             let binding = Binding<String>(get: { b.text }, set: { b.text = $0 })
             let host = NSHostingView(rootView: SwashTextView(text: binding, selectedRange: .constant(nil), selectionRect: .constant(nil),
                                                              isStyled: false, flavor: .github, typography: EditorTypography(textSize: 28)).frame(width: 600, height: 600))
             host.frame = NSRect(x: 0, y: 0, width: 600, height: 600)
             let win = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
             win.contentView = host; windows.append(win); host.layoutSubtreeIfNeeded(); pump(0.3)
             let tv = findTextView(in: host)!
             let font = tv.textStorage!.attribute(.font, at: 0, effectiveRange: nil) as! NSFont
             log("typography-source-mode", "28 pt", "size=\(font.pointSize) mono=\(font.isFixedPitch)", expect: "size=27.0 mono=true") }
        do { // Readable column: the text is centred in a column, full width otherwise
             let b = TextBox("Some text")
             let full = makeEditor(b, writing: WritingOptions())
             let column = makeEditor(b, writing: WritingOptions(readableColumn: true, columnWidth: 300))
             let clip = column.enclosingScrollView!.contentView.bounds.width
             let expected = max(20, ((clip - 300) / 2).rounded())
             log("typography-readable-column", "column 300 in \(clip)", "full=\(full.textContainerInset.width) column=\(column.textContainerInset.width == expected)",
                 expect: "full=20.0 column=true") }
        do { // Preview: bigger text is taller; a readable column is narrower; blocks re-render when typography changes
             let md = (1...40).map { "Paragraph \($0) with enough words to wrap across the preview when the text gets larger, or when it is set in a readable column instead." }.joined(separator: "\n\n")
             /// Content height, and the left edge of the text (points) in a snapshot of the visible page.
             func measure(_ t: EditorTypography) -> (height: CGFloat, left: Int) {
                 let host = NSHostingView(rootView: MarkdownPreviewView(text: md, flavor: .github, typography: t).frame(width: 1200, height: 600))
                 host.frame = NSRect(x: 0, y: 0, width: 1200, height: 600)
                 let win = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
                 win.contentView = host; windows.append(win); pump(0.4)
                 func allScrollViews(in v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(allScrollViews) }
                 var left = -1
                 if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                     host.cacheDisplay(in: host.bounds, to: rep)
                     let scale = CGFloat(rep.pixelsWide) / host.bounds.width
                     let background = rep.colorAt(x: 1, y: 1)?.usingColorSpace(.sRGB)
                     columns: for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
                         for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
                             if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), let b = background,
                                abs(c.redComponent - b.redComponent) + abs(c.greenComponent - b.greenComponent) + abs(c.blueComponent - b.blueComponent) > 0.3 {
                                 left = Int(CGFloat(x) / scale); break columns
                             }
                         }
                     }
                 }
                 return (allScrollViews(in: host).compactMap { $0.documentView?.frame.height }.max() ?? 0, left)
             }
             let normal = measure(EditorTypography())
             let large = measure(EditorTypography(textSize: 22))
             let readable = measure(EditorTypography(lineWidth: .readable, theme: .forest))
             log("typography-preview-size", "40 paragraphs at 14 / 22 pt, and in a readable column",
                 "largerTaller=\(large.height > normal.height * 1.1) fullLeft=\(normal.left < 60) columnCentred=\(abs(readable.left - (1200 - 756) / 2 - 28) < 20)",
                 expect: "largerTaller=true fullLeft=true columnCentred=true")
             let document = MarkdownDocument.parse("Hello")
             let plain = MarkdownBlockView(node: document.root.children[0], context: MarkdownRenderContext(document: document, baseURL: nil))
             let themed = MarkdownBlockView(node: document.root.children[0], context: MarkdownRenderContext(document: document, baseURL: nil, typography: EditorTypography(theme: .rose)))
             log("typography-preview-block-equality", "same block, different theme", "equal=\(plain == themed) self=\(plain == plain)", expect: "equal=false self=true") }
        do { // View › Bigger / Smaller / Actual Size, and ⌘= in the editor
             let defaults = UserDefaults.standard
             defaults.removeObject(forKey: EditorTypography.Keys.textSize)
             EditorTypography.adjustTextSize(by: 1); let bigger = EditorTypography.current.textSize
             EditorTypography.adjustTextSize(by: -3); let smaller = EditorTypography.current.textSize
             for _ in 0..<40 { EditorTypography.adjustTextSize(by: 1) }; let capped = EditorTypography.current.textSize
             EditorTypography.adjustTextSize(by: 0); let reset = EditorTypography.current.textSize
             let b = TextBox("Zoom"); let tv = makeEditor(b)
             let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: tv.window!.windowNumber,
                                          context: nil, characters: "=", charactersIgnoringModifiers: "=", isARepeat: false, keyCode: 24)!
             let handled = tv.performKeyEquivalent(with: event)
             let afterKey = EditorTypography.current.textSize
             defaults.removeObject(forKey: EditorTypography.Keys.textSize)
             log("typography-zoom", "14 → +1 → −3 → +40 → reset → ⌘=", "\(bigger) \(smaller) \(capped) \(reset) handled=\(handled) \(afterKey) text=\(b.text)",
                 expect: "15.0 12.0 32.0 14.0 handled=true 15.0 text=Zoom") }

        // Images pasted or dropped are copied beside the document and linked relatively
        do { let folder = FileManager.default.temporaryDirectory.appendingPathComponent("swash-images-\(UUID().uuidString)")
             try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
             let doc = folder.appendingPathComponent("Notes.md")
             let outside = FileManager.default.temporaryDirectory.appendingPathComponent("Holiday [1].png")
             let image = NSImage(size: NSSize(width: 2, height: 2), flipped: false) { NSColor.red.setFill(); $0.fill(); return true }
             let png = NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
             try? png.write(to: outside)
             UserDefaults.standard.removeObject(forKey: ImageInsertion.folderDefaultsKey)

             let b = TextBox("Before "); let tv = makeEditor(b, styled: false, baseURL: doc); caretAfter("Before ", in: tv)
             let pb = NSPasteboard.general; pb.clearContents(); pb.setData(png, forType: .png)
             tv.paste(nil); pump()
             let date = DateFormatter(); date.dateFormat = "yyyy-MM-dd"
             let pasted = b.text.hasPrefix("Before ![Pasted Image \(date.string(from: Date())) at ") && b.text.hasSuffix(".png)") && b.text.contains("](assets/Pasted%20Image%20")
             let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("assets").path)) ?? []
             log("paste-screenshot", "Before | + PNG data", "linked=\(pasted) files=\(files.count)", expect: "linked=true files=1")

             let b2 = TextBox(""); let tv2 = makeEditor(b2, styled: false, baseURL: doc)
             pb.clearContents(); pb.writeObjects([outside as NSURL]); tv2.paste(nil); pump()
             let copied = FileManager.default.fileExists(atPath: folder.appendingPathComponent("assets/Holiday [1].png").path)
             log("paste-image-file", "Holiday [1].png from outside the folder", "\(b2.text) copied=\(copied)",
                 expect: "![Holiday \\[1\\]](assets/Holiday%20%5B1%5D.png) copied=true")

             let inside = folder.appendingPathComponent("diagram.png"); try? png.write(to: inside)
             let b3 = TextBox(""); let tv3 = makeEditor(b3, styled: false, baseURL: doc)
             pb.clearContents(); pb.writeObjects([inside as NSURL]); tv3.paste(nil); pump()
             log("paste-image-in-folder", "diagram.png beside the document", b3.text, expect: "![diagram](diagram.png)")

             pb.clearContents(); pb.setString("plain text", forType: .string)
             log("paste-text-not-image", "string on the pasteboard", ImageInsertion.items(on: pb) == nil ? "text" : "image", expect: "text")
             pb.clearContents()
             try? FileManager.default.removeItem(at: folder); try? FileManager.default.removeItem(at: outside) }

        // Writing partner (#61): fixes as you type, each its own undo step
        do { let defaults = UserDefaults.standard
             let savedMode = defaults.string(forKey: WritingPartnerDefaults.mode)
             let savedStats = defaults.data(forKey: WritingPartnerDefaults.stats)
             let savedChatStats = defaults.data(forKey: WritingPartnerDefaults.chatStats)
             // The first-run introduction (#112) holds the partner until it's answered
             let savedIntroShown = defaults.object(forKey: WritingPartnerDefaults.introShown)
             WritingPartnerDefaults.setIntroShown(true, defaults)
             defaults.removeObject(forKey: WritingPartnerDefaults.stats)
             defaults.removeObject(forKey: WritingPartnerDefaults.chatStats)
             func typeEach(_ text: String, into tv: NSTextView) {
                 for ch in text { tv.insertText(String(ch), replacementRange: tv.selectedRange()); pump(0.05) }
                 waitForPartner(tv)
             }
             for styled in [true, false] {
                 let mode = styled ? "styled" : "source"
                 defaults.set(WritingPartnerMode.off.rawValue, forKey: WritingPartnerDefaults.mode)
                 let off = TextBox(""); let tvOff = makeEditor(off, styled: styled)
                 typeEach("so i dont know ", into: tvOff)
                 log("writing-partner-off-\(mode)", "", off.text, expect: "so i dont know ")

                 defaults.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)
                 let b = TextBox(""); let tv = makeEditor(b, styled: styled)
                 typeEach("so i dont know. it works ", into: tv)
                 log("writing-partner-types-\(mode)", "", b.text, expect: "So I don't know. It works ")
                 let caret = tv.selectedRange().location == (tv.string as NSString).length
                 log("writing-partner-caret-\(mode)", "", "atEnd=\(caret)", expect: "atEnd=true")
                 // Undo straight after a fix undoes only the fix, and the caret goes back to the end
                 typeEach("then i ", into: tv)
                 tv.undoManager?.undo(); pump(0.3)
                 typeEach("x", into: tv)
                 log("writing-partner-undo-\(mode)", "", b.text, expect: "So I don't know. It works then i x")

                 let code = TextBox("Text\n\n```\n```"); let tvCode = makeEditor(code, styled: styled)
                 caretAfter("```\n", in: tvCode)
                 typeEach("dont i ", into: tvCode)
                 log("writing-partner-skips-code-\(mode)", "", "\(code.text.contains("dont i ")) \(code.text.contains("don't") || code.text.contains(" I "))",
                     expect: "true false")
             }
             // The pause reminder (#112) waits for back and forth: one undo of a fix doesn't bring it;
             // a redo and a second undo of the same fix (three within two minutes) do
             do {
                 defaults.removeObject(forKey: WritingPartnerDefaults.stats)
                 defaults.set(false, forKey: WritingPartnerDefaults.undoReminderShown)
                 defaults.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)
                 let b = TextBox(""); let tv = makeEditor(b, styled: false)
                 let coord = tv.delegate as! SwashTextView.Coordinator
                 typeEach("so it works then i ", into: tv)
                 tv.undoManager?.undo(); pump(0.3)
                 let afterOne = coord.writingPartner.hasActiveUndoReminder
                 let flagAfterOne = WritingPartnerDefaults.undoReminderShown(defaults)
                 tv.undoManager?.redo(); pump(0.3)
                 let afterRedo = coord.writingPartner.hasActiveUndoReminder
                 tv.undoManager?.undo(); pump(0.3)
                 log("writing-partner-undo-reminder-threshold", "undo, redo, undo a fix",
                     "one=\(afterOne) flag=\(flagAfterOne) redo=\(afterRedo) three=\(coord.writingPartner.hasActiveUndoReminder) shown=\(WritingPartnerDefaults.undoReminderShown(defaults)) view=\(WritingPartnerOverlay.existing(in: tv)?.hasActiveUndoReminder ?? false)",
                     expect: "one=false flag=false redo=false three=true shown=true view=true")
                 _ = coord.writingPartner.dismissUndoReminder(in: tv)
             }

             // Each line is a sentence, at normal speed and typed faster than the run loop turns
             let lines = "It's really interesting becuase I dont know how to do this any more\nwhat could be happenign here\nthis should be capitilised but isnt\n"
             let linesFixed = "It's really interesting becuase I don't know how to do this any more.\nWhat could be happenign here?\nThis should be capitilised but isn't.\n"
             // These check punctuation: spelling (on by default, from the system's spell checker) is off
             defaults.set(false, forKey: WritingPartnerDefaults.spelling)
             for styled in [true, false] {
                 let mode = styled ? "styled" : "source"
                 defaults.removeObject(forKey: WritingPartnerDefaults.stats)
                 let normal = TextBox(""); let tvNormal = makeEditor(normal, styled: styled)
                 typeEach(lines, into: tvNormal)
                 log("writing-partner-lines-\(mode)", lines, normal.text, expect: linesFixed)
                 log("writing-partner-no-inline-predictions-\(mode)", "", "\(tvNormal.inlinePredictionType == .no)", expect: "true")
                 let fast = TextBox(""); let tvFast = makeEditor(fast, styled: styled)
                 for ch in lines { tvFast.insertText(String(ch), replacementRange: tvFast.selectedRange()) }
                 waitForPartner(tvFast)
                 log("writing-partner-fast-\(mode)", lines, fast.text, expect: linesFixed)
             }
             // The partner's cursor and selection show while a fix is on its way, and go afterwards:
             // in the default style (the ribbon, which plays on for a moment after the fix lands)
             // and in another (#100)
             let savedStyle = defaults.string(forKey: WritingPartnerDefaults.style)
             for style in [WritingPartnerDefaults.defaultStyle, "soft-sweep"] {
                 defaults.removeObject(forKey: WritingPartnerDefaults.stats)
                 if style == WritingPartnerDefaults.defaultStyle { defaults.removeObject(forKey: WritingPartnerDefaults.style) }
                 else { defaults.set(style, forKey: WritingPartnerDefaults.style) }
                 let v = TextBox(""); let tvV = makeEditor(v, styled: true)
                 for ch in "so i " { tvV.insertText(String(ch), replacementRange: tvV.selectedRange()) }
                 pump(0.08)
                 let overlay = tvV.subviews.compactMap { $0 as? WritingPartnerOverlay }.first
                 let during = overlay?.layer?.sublayers?.count ?? 0
                 let textDuring = v.text
                 // Timed from the fix landing, not from the partner going idle: a pause check can
                 // keep it busy for a second afterwards (longer with an on-device model), by when a
                 // short landing like the soft sweep's (900 ms) is over
                 let fixDeadline = Date().addingTimeInterval(10)
                 while Date() < fixDeadline, v.text == "so i " { pump(0.01) }
                 pump(0.45)
                 let landing = overlay?.layer?.sublayers?.count ?? 0
                 // The layers behind the text are drawn by the text view, under its glyphs: a picture
                 // of the editor mid-landing shows the ribbon passing under the letters
                 let under = overlay?.drawsUnderText ?? false
                 if style == WritingPartnerDefaults.defaultStyle, let rep = tvV.bitmapImageRepForCachingDisplay(in: tvV.bounds) {
                     tvV.cacheDisplay(in: tvV.bounds, to: rep)
                     try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "build/editor-audit/partner-landing.png"))
                     // And without the overlay: only what the text view drew under its glyphs
                     overlay?.isHidden = true
                     if let underOnly = tvV.bitmapImageRepForCachingDisplay(in: tvV.bounds) {
                         tvV.cacheDisplay(in: tvV.bounds, to: underOnly)
                         try? underOnly.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "build/editor-audit/partner-landing-under.png"))
                     }
                     overlay?.isHidden = false
                 }
                 waitForPartner(tvV)
                 pump(2.6)
                 let afterwards = overlay?.layer?.sublayers?.count ?? 0
                 log("writing-partner-cursor-\(style)", "so i ",
                     "during=\(during > 0) unchangedYet=\(textDuring == "so i ") landing=\(landing > 0) under=\(under) afterwards=\(afterwards) text=\(v.text)",
                     expect: "during=true unchangedYet=true landing=true under=true afterwards=0 text=So I ")
             }
             // The partner's colours follow the editor's own appearance. A system colour read from
             // its timer resolves in the appearance the thread last drew in (after the system
             // switches between Light and Dark that can be the other one), and the page colour it
             // covers the old word with was then the Dark Mode one in a light window.
             for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua)] {
                 let v = TextBox("so I "); let tvV = makeEditor(v, styled: true)
                 tvV.appearance = NSAppearance(named: appearance)
                 NSAppearance.current = NSAppearance(named: appearance == .aqua ? .darkAqua : .aqua)
                 let page = WritingPartnerOverlay.rgba(tvV.backgroundColor, in: tvV)?.r ?? -1
                 let ink = WritingPartnerOverlay.rgba(tvV.textColor, in: tvV)?.r ?? -1
                 let stale = WritingPartnerOverlay.rgba(tvV.backgroundColor)?.r ?? -1
                 let ok = name == "light" ? (page > 0.9 && ink < 0.2) : (page < 0.3 && ink > 0.8)
                 log("writing-partner-colours-\(name)", "so I ", "page and text as the editor shows them=\(ok) (read without its appearance, the page is \(stale > 0.5 ? "light" : "dark"))",
                     expect: "page and text as the editor shows them=true (read without its appearance, the page is \(name == "light" ? "dark" : "light"))")
             }
             if let savedStyle { defaults.set(savedStyle, forKey: WritingPartnerDefaults.style) } else { defaults.removeObject(forKey: WritingPartnerDefaults.style) }
             // The partner takes over autocorrect: spelling fixes come from the system spell checker,
             // through the partner, and the text view's own autocorrect is off while it's on
             for styled in [true, false] {
                 let mode = styled ? "styled" : "source"
                 defaults.removeObject(forKey: WritingPartnerDefaults.stats)
                 defaults.set(true, forKey: WritingPartnerDefaults.spelling)
                 let sp = TextBox(""); let tvSp = makeEditor(sp, styled: styled)
                 tvSp.isAutomaticSpellingCorrectionEnabled = true
                 typeEach("teh dog came because i said so\n", into: tvSp)
                 log("writing-partner-spelling-\(mode)", "", "\(sp.text) systemAutocorrect=\(tvSp.isAutomaticSpellingCorrectionEnabled)",
                     expect: "The dog came because I said so.\n systemAutocorrect=false")
                 // Undoing a spelling fix leaves that word alone from then on
                 typeEach("then hte ", into: tvSp); tvSp.undoManager?.undo(); pump(0.3)
                 typeEach("x hte ", into: tvSp)
                 log("writing-partner-spelling-undo-\(mode)", "", sp.text, expect: "The dog came because I said so.\nThen hte x hte ")
                 // Off, the text view's own autocorrect comes back
                 defaults.set(WritingPartnerMode.off.rawValue, forKey: WritingPartnerDefaults.mode)
                 typeEach("a", into: tvSp)
                 log("writing-partner-autocorrect-restored-\(mode)", "", "\(tvSp.isAutomaticSpellingCorrectionEnabled)", expect: "true")
                 defaults.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)
                 defaults.set(false, forKey: WritingPartnerDefaults.spelling)
             }
             // Turning Copyedit on offers fixes for what was typed while it was off, and marks words the
             // spell checker doesn't know: nothing is changed until a mark is accepted
             for styled in [true, false] {
                 let mode = styled ? "styled" : "source"
                 defaults.removeObject(forKey: WritingPartnerDefaults.stats)
                 defaults.set(true, forKey: WritingPartnerDefaults.spelling)
                 defaults.set(true, forKey: WritingPartnerDefaults.suggestions)
                 defaults.set(WritingPartnerMode.off.rawValue, forKey: WritingPartnerDefaults.mode)
                 let typed = "i cant count the reasons i shoudl stay. they all just fasdfe a way.\n\n"
                 let rv = TextBox(""); let tvReview = makeEditor(rv, styled: styled)
                 typeEach(typed, into: tvReview)
                 defaults.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)
                 pump(0.3); waitForPartner(tvReview)
                 let coordReview = tvReview.delegate as! SwashTextView.Coordinator
                 let marked = coordReview.writingPartner.marks.map { "\($0.original)→\($0.candidates.first ?? "")" }
                 log("writing-partner-review-unchanged-\(mode)", "", rv.text, expect: typed)
                 // Three of the paragraph's other issues, and the unknown word, which the cap never hides
                 log("writing-partner-review-marks-\(mode)", "", "\(marked.contains("shoudl→should")) \(marked.contains { $0.hasPrefix("fasdfe→") }) \(marked.count)",
                     expect: "true true 4")
                 // Dismissing one lets the next of the paragraph's issues show
                 if let first = coordReview.writingPartner.marks.first(where: { !$0.isMisspelling }) {
                     coordReview.writingPartner.keep(markID: first.id, in: tvReview, coordinator: coordReview)
                 }
                 log("writing-partner-review-next-\(mode)", "", "\(coordReview.writingPartner.marks.count)", expect: "4")

                 // With Copyedit on while typing, a word the spell checker doesn't know and can't correct
                 // for sure is marked as soon as it's finished, and the system's own underlines are off
                 // (#315): Swash's mark is the only sign, so it must be there
                 let typedOn = TextBox(""); let tvOn = makeEditor(typedOn, styled: styled)
                 typeEach("they all just fasdfe a way and qwzxv ", into: tvOn)
                 let coordOn = tvOn.delegate as! SwashTextView.Coordinator
                 let onMarks = coordOn.writingPartner.marks.map { "\($0.original):\($0.candidates.count > 0)" }
                 log("writing-partner-unknown-word-marked-\(mode)", "", "\(onMarks) systemSpelling=\(tvOn.isContinuousSpellCheckingEnabled)",
                     expect: "[\"fasdfe:true\", \"qwzxv:false\"] systemSpelling=false")
                 defaults.set(false, forKey: WritingPartnerDefaults.spelling)
                 defaults.removeObject(forKey: WritingPartnerDefaults.suggestions)
             }
             // Two undos in a row stop a rule. These cases repeat "dont" on purpose, so Doubled
             // words (#111) is off until the cleanup below.
             defaults.set(false, forKey: WritingPartnerDefaults.doubledWords)
             defaults.removeObject(forKey: WritingPartnerDefaults.stats)
             defaults.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)
             defaults.set(false, forKey: WritingPartnerDefaults.spelling)
             let learn = TextBox(""); let tvLearn = makeEditor(learn, styled: false)
             typeEach("I dont ", into: tvLearn); tvLearn.undoManager?.undo(); pump()
             typeEach("dont ", into: tvLearn); tvLearn.undoManager?.undo(); pump()
             typeEach("dont ", into: tvLearn)
             let stats = WritingPartnerStats.load()
             log("writing-partner-learns", "", "\(learn.text) contraction=\(stats.isActive(.contraction))",
                 expect: "I dont dont dont  contraction=false")

             // Formatting voice (#113): a block is tidied once the caret has left it, each fix its own
             // undo step, in the Formatted and (since #229) the Source view
             defaults.removeObject(forKey: WritingPartnerDefaults.stats)
             for styled in [true, false] {
                 let mode = styled ? "styled" : "source"
                 let fmt = TextBox("1. Alpha\n3. Beta\n\nThe end"); let tvFmt = makeEditor(fmt, styled: styled)
                 caretAfter("Beta", in: tvFmt)
                 typeEach("s", into: tvFmt)
                 log("writing-partner-format-waits-\(mode)", "type in the list", fmt.text, expect: "1. Alpha\n3. Betas\n\nThe end")
                 tvFmt.setSelectedRange(NSRange(location: (tvFmt.string as NSString).length, length: 0)); waitForPartner(tvFmt)
                 log("writing-partner-format-leaves-\(mode)", "caret to the end", fmt.text, expect: "1. Alpha\n2. Betas\n\nThe end")
                 log("writing-partner-format-undo-name-\(mode)", "", tvFmt.undoManager?.undoActionName ?? "", expect: "Formatting")
                 tvFmt.undoManager?.undo(); pump(0.3)
                 log("writing-partner-format-undo-\(mode)", "⌘Z", fmt.text, expect: "1. Alpha\n3. Betas\n\nThe end")
             }
             // Two fixes in one block are two undo steps
             defaults.removeObject(forKey: WritingPartnerDefaults.stats)
             let two = TextBox("Say `hell`o and hello  world\n\nThe end"); let tvTwo = makeEditor(two)
             caretAfter("world", in: tvTwo)
             typeEach("s", into: tvTwo)
             tvTwo.setSelectedRange(NSRange(location: (tvTwo.string as NSString).length, length: 0)); waitForPartner(tvTwo)
             log("writing-partner-format-two-fixes", "", two.text, expect: "Say `hello` and hello worlds\n\nThe end")
             tvTwo.undoManager?.undo(); pump(0.3)
             log("writing-partner-format-two-fixes-undo", "⌘Z once", two.text, expect: "Say `hello` and hello  worlds\n\nThe end")
             let learnedFormatting = WritingPartnerStats.load().weight(.formatSpacing) < 1
             log("writing-partner-format-learns", "", "spacing weight lowered=\(learnedFormatting)", expect: "spacing weight lowered=true")

             // Paste continuation (SWA-84): pasting onto list items tidies immediately without
             // leaving the block, preserves caret before renumbered items, supports two-step undo,
             // records on the Copyedit layer, shifts existing layer edits, and no-ops when off/paused.
             do {
                 let pb = NSPasteboard.general
                 let savedTypes = pb.types ?? []
                 var savedData: [(NSPasteboard.PasteboardType, Data)] = []
                 for t in savedTypes {
                     if let d = pb.data(forType: t) { savedData.append((t, d)) }
                 }
                 defer {
                     pb.clearContents()
                     for (t, d) in savedData { pb.setData(d, forType: t) }
                 }

                 for styled in [true, false] {
                     let mode = styled ? "styled" : "source"
                     defaults.removeObject(forKey: WritingPartnerDefaults.stats)
                     defaults.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)

                     // 1. Multi-line plain-text paste into middle of ordered list
                     let orderedInit = "1. First\n2. \n3. Fourth"
                     let bOrd = TextBox(orderedInit); let tvOrd = makeEditor(bOrd, styled: styled)
                     let coordOrd = tvOrd.delegate as! SwashTextView.Coordinator
                     caretAfter("2. ", in: tvOrd)
                     pb.clearContents(); pb.setString("Second\nThird", forType: .string)
                     tvOrd.pasteAsPlainText(nil)
                     waitForPartner(tvOrd)
                     let caretAfterPaste = coordOrd.rawRange(forStorage: tvOrd.selectedRange(), in: tvOrd).location
                     let expectedAfterThird = ("1. First\n2. Second\n3. Third" as NSString).length
                     log("writing-partner-paste-ordered-\(mode)", orderedInit,
                         "text=\(bOrd.text) caret=\(caretAfterPaste) expected=\(expectedAfterThird) undo=\(tvOrd.undoManager?.undoActionName ?? "")",
                         expect: "text=1. First\n2. Second\n3. Third\n4. Fourth caret=\(expectedAfterThird) expected=\(expectedAfterThird) undo=Formatting")

                     // First ⌘Z reverts Formatting back to literal paste; second ⌘Z reverts Paste
                     tvOrd.undoManager?.undo(); pump(0.3)
                     log("writing-partner-paste-undo-format-\(mode)", "⌘Z once",
                         "text=\(bOrd.text) learned=\(WritingPartnerStats.load().weight(.formatLists) < 1)",
                         expect: "text=1. First\n2. Second\nThird\n3. Fourth learned=true")
                     tvOrd.undoManager?.undo(); pump(0.3)
                     log("writing-partner-paste-undo-paste-\(mode)", "⌘Z twice", bOrd.text, expect: orderedInit)

                     // 2. Copyedit layer revert on paste continuation
                     defaults.removeObject(forKey: WritingPartnerDefaults.stats)
                     let bBullet = TextBox("- "); let tvBullet = makeEditor(bBullet, styled: styled)
                     let coordBullet = tvBullet.delegate as! SwashTextView.Coordinator
                     caretAfter("- ", in: tvBullet)
                     pb.clearContents(); pb.setString("one\ntwo", forType: .string)
                     tvBullet.paste(nil)
                     waitForPartner(tvBullet)
                     let pasteLayerIds = Set(coordBullet.writingPartner.layerEdits(in: tvBullet, coordinator: coordBullet).map(\.id))
                     let revertedPaste = coordBullet.writingPartner.revertEdits(pasteLayerIds, in: tvBullet, coordinator: coordBullet)
                     pump(0.1)
                     log("writing-partner-paste-layer-\(mode)", "- | + one\\ntwo",
                         "reverted=\(revertedPaste) text=\(bBullet.text)",
                         expect: "reverted=1 text=- one\ntwo")
                 }

                 // 3. Rich HTML list + .swashMarkdown paste in Edit Text + shifting existing layer edits
                 defaults.removeObject(forKey: WritingPartnerDefaults.stats)
                 let bRich = TextBox("- "); let tvRich = makeEditor(bRich, styled: true)
                 caretAfter("- ", in: tvRich)
                 pb.clearContents()
                 pb.setString("<ul><li>one</li><li>two</li></ul>", forType: .html)
                 pb.setString("one\ntwo", forType: .string)
                 tvRich.paste(nil)
                 waitForPartner(tvRich)
                 log("writing-partner-paste-html-list", "- | + HTML <ul>", bRich.text, expect: "- one\n- two")

                 // The paragraph the person left is tidied (its trailing space goes) whether the fix
                 // played word by word, with no tidy between keystrokes, or landed at once (Reduce Motion)
                 let animateOverride = WritingPartnerOverlay.reduceMotionOverride
                 for reduceMotion in [false, true] {
                     WritingPartnerOverlay.reduceMotionOverride = reduceMotion
                     let bShift = TextBox(""); let tvShift = makeEditor(bShift, styled: true)
                     let coordShift = tvShift.delegate as! SwashTextView.Coordinator
                     typeEach("dont \n\n- ", into: tvShift)
                     pb.clearContents()
                     pb.setString("**bold** item", forType: NSPasteboard.PasteboardType("com.pixerate.swash.markdown"))
                     pb.setString("bold item", forType: .string)
                     tvShift.paste(nil)
                     waitForPartner(tvShift)
                     let shiftedLayers = coordShift.writingPartner.layerEdits(in: tvShift, coordinator: coordShift)
                     log("writing-partner-paste-swash-markdown-shifts-layers\(reduceMotion ? "-reduce-motion" : "")", "dont \\n\\n- | + **bold** item",
                         "text=\(bShift.text) layer0=\(shiftedLayers.first?.original ?? "")->\(shiftedLayers.first?.replacement ?? "")",
                         expect: "text=Don't\n\n- **bold** item layer0=dont->Don't")
                 }
                 WritingPartnerOverlay.reduceMotionOverride = animateOverride

                 // 4. Off and paused leave paste untouched
                 defaults.set(WritingPartnerMode.off.rawValue, forKey: WritingPartnerDefaults.mode)
                 let bOff = TextBox("- "); let tvOffPaste = makeEditor(bOff, styled: true)
                 caretAfter("- ", in: tvOffPaste)
                 pb.clearContents(); pb.setString("alpha\nbeta", forType: .string)
                 tvOffPaste.paste(nil); waitForPartner(tvOffPaste)
                 log("writing-partner-paste-off", "- | + alpha\\nbeta", bOff.text, expect: "- alpha\nbeta")

                 defaults.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)
                 let bPaused = TextBox("- "); let tvPaused = makeEditor(bPaused, styled: false)
                 let coordPaused = tvPaused.delegate as! SwashTextView.Coordinator
                 coordPaused.writingPartner.setPaused(true, in: tvPaused)
                 caretAfter("- ", in: tvPaused)
                 pb.clearContents(); pb.setString("alpha\nbeta", forType: .string)
                 tvPaused.paste(nil); waitForPartner(tvPaused)
                 log("writing-partner-paste-paused", "- | + alpha\\nbeta", bPaused.text, expect: "- alpha\nbeta")
             }

             // Edit layers (#229): the partner's fixes are kept apart from the person's typing this
             // session, and reverting the Copyedit layer leaves what was typed since alone
             defaults.set(false, forKey: WritingPartnerDefaults.spelling)
             for styled in [true, false] {
                 let mode = styled ? "styled" : "source"
                 defaults.removeObject(forKey: WritingPartnerDefaults.stats)
                 let layerB = TextBox(""); let tvLayer = makeEditor(layerB, styled: styled)
                 let layerCoord = tvLayer.delegate as! SwashTextView.Coordinator
                 typeEach("I dont ", into: tvLayer)
                 waitForPartner(tvLayer)
                 typeEach("know", into: tvLayer)
                 let layerEdits = layerCoord.writingPartner.layerEdits(in: tvLayer, coordinator: layerCoord)
                 log("writing-partner-layers-recorded-\(mode)", "I dont know",
                     "text=\(layerB.text) edits=\(layerEdits.map { "\($0.layer.rawValue):\($0.original)->\($0.replacement)" }.joined(separator: ","))",
                     expect: "text=I don't know edits=copyedit:dont->don't")
                 let reverted = layerCoord.writingPartner.revertEdits(Set(layerEdits.map(\.id)), in: tvLayer, coordinator: layerCoord)
                 pump(0.1)
                 log("writing-partner-layers-revert-\(mode)", "revert the Copyedit layer",
                     "reverted=\(reverted) text=\(layerB.text) undo=\(tvLayer.undoManager?.undoActionName ?? "")",
                     expect: "reverted=1 text=I dont know undo=Revert Copyedit")
                 tvLayer.undoManager?.undo(); pump(0.3)
                 log("writing-partner-layers-revert-undo-\(mode)", "⌘Z the revert", layerB.text, expect: "I don't know")
             }
             // Slack flavour (#105): the Chat voice fixes apostrophes and capital I, leaves lowercase
             // starts, message ends, ok, lol, :emoji: and Slack syntax alone, and learns separately
             defaults.removeObject(forKey: WritingPartnerDefaults.stats)
             defaults.removeObject(forKey: WritingPartnerDefaults.chatStats)
             defaults.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)
             for styled in [true, false] {
                 let mode = styled ? "styled" : "source"
                 let slack = TextBox(""); let tvSlack = makeEditor(slack, styled: styled, flavor: .slack)
                 typeEach("ok lol <@U123> <#C456|dont> <!here> :thumbsup: <https://x.y|dont i> *dont* _i dont_ ~cant~ i tried but it failed\n", into: tvSlack)
                 log("writing-partner-slack-\(mode)", "", slack.text,
                     expect: "ok lol <@U123> <#C456|dont> <!here> :thumbsup: <https://x.y|dont i> *don't* _I don't_ ~can't~ I tried but it failed\n")
             }
             // Undoing capital I twice in Slack stops it in Chat without stopping it in prose documents
             defaults.removeObject(forKey: WritingPartnerDefaults.stats)
             defaults.removeObject(forKey: WritingPartnerDefaults.chatStats)
             let slackUndo = TextBox(""); let tvSlackUndo = makeEditor(slackUndo, styled: false, flavor: .slack)
             typeEach("so i ", into: tvSlackUndo); tvSlackUndo.undoManager?.undo(); pump()
             typeEach("i ", into: tvSlackUndo); tvSlackUndo.undoManager?.undo(); pump()
             typeEach("i dont ", into: tvSlackUndo)
             let proseAfterSlack = TextBox(""); let tvProseAfterSlack = makeEditor(proseAfterSlack, styled: false, flavor: .github)
             typeEach("so i ", into: tvProseAfterSlack)
             let chatLearned = WritingPartnerStats.load(voice: .chat)
             let proseLearned = WritingPartnerStats.load(voice: .punctuate)
             log("writing-partner-slack-separate-stats", "",
                 "slack=\(slackUndo.text) prose=\(proseAfterSlack.text) chatI=\(chatLearned.isActive(.pronounI)) proseI=\(proseLearned.isActive(.pronounI))",
                 expect: "slack=so i i i don't  prose=So I  chatI=false proseI=true")

             // Subscription pause tier (#120): applies certain spelling & team-term suggestions at once
             // through the partner's cursor, offers uncertain ones as in Suggest mode, learns vocabulary,
             // and reports accepted/undone/dismissed feedback.
             do {
                 defaults.removeObject(forKey: WritingPartnerDefaults.stats)
                 defaults.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)
                 defaults.set(true, forKey: WritingPartnerDefaults.spelling)

                 let initial = "We use pixerate form their on Uchiage."
                 let box = TextBox(initial)
                 let tv = makeEditor(box, styled: false)
                 let coord = tv.delegate as! SwashTextView.Coordinator
                 caretAfter(initial, in: tv)

                 let stub = StubWritingBandleader { req in
                     let ns = req.paragraph as NSString
                     var suggestions: [JazzTextSuggestion] = []
                     let pixRange = ns.range(of: "pixerate")
                     if pixRange.location != NSNotFound {
                         suggestions.append(JazzTextSuggestion(
                             id: "sug-term-pixerate",
                             kind: .houseStyle,
                             range: JazzTextRange(start: pixRange.location, end: NSMaxRange(pixRange)),
                             replacement: "Pixerate",
                             why: "Team term casing",
                             confidence: 0.98,
                             applyAtOnce: true,
                             checkId: "terms.pixerate"
                         ))
                     }
                     let formRange = ns.range(of: "form")
                     if formRange.location != NSNotFound {
                         suggestions.append(JazzTextSuggestion(
                             id: "sug-wrong-form",
                             kind: .wrongWord,
                             range: JazzTextRange(start: formRange.location, end: NSMaxRange(formRange)),
                             replacement: "from",
                             why: "Wrong word in context",
                             confidence: 0.93,
                             applyAtOnce: true
                         ))
                     }
                     let theirRange = ns.range(of: "their")
                     if theirRange.location != NSNotFound {
                         suggestions.append(JazzTextSuggestion(
                             id: "sug-offer-their",
                             kind: .wrongWord,
                             range: JazzTextRange(start: theirRange.location, end: NSMaxRange(theirRange)),
                             replacement: "there",
                             why: "Possible wrong word",
                             confidence: 0.65,
                             applyAtOnce: false
                         ))
                     }
                     return JazzTextLeadResponse(
                         genre: .prose,
                         palette: [JazzTextVoice(voice: .punctuate, strength: 1.0)],
                         suggestions: suggestions,
                         vocabulary: ["Uchiage"],
                         why: "Team terms and spelling"
                     )
                 }

                 let detector = WritingPauseDetector(pauseDelay: 0)
                 detector.noteTyping(
                     character: 0x2E,
                     paragraph: initial,
                     range: NSRange(location: 0, length: (initial as NSString).length),
                     caret: (initial as NSString).length
                 )
                 coord.writingPartner.setBandleaderForTesting(stub)
                 coord.writingPartner.setPauseDetectorForTesting(detector)
                 coord.writingPartner.triggerPauseCheckForTesting(in: tv, coordinator: coord)
                 waitForPartner(tv)

                 // In Copyedit an unsure fix is marked (#128) rather than offered: count both. The text
                 // wasn't typed with the partner on, so the paragraph's review also offers `don't`,
                 // but not `colur`, which recurs (#98)
                 let offeredAfterPause = (coord.writingPartner.suggestions.map { "\($0.edit.original)->\($0.edit.replacement)" }
                     + coord.writingPartner.marks.map { "\($0.original)->\($0.candidates[0])" }).joined(separator: ",")
                 let vocabKnown = coord.writingPartner.sessionMemoryForTesting.isKnownWord("Uchiage")
                 let acceptedIds = stub.feedbackItems.filter { $0.outcome == .accepted }.map(\.suggestionId).joined(separator: ",")
                 log("writing-partner-bandleader-spelling-pause", initial,
                     "text=\(box.text) offered=\(offeredAfterPause) vocab=\(vocabKnown) accepted=\(acceptedIds)",
                     expect: "text=We use Pixerate from their on Uchiage. offered=their->there vocab=true accepted=sug-term-pixerate,sug-wrong-form")

                 // Accept the offered uncertain suggestion with Tab -> plays through cursor and reports .accepted
                 caretAfter("their", in: tv)
                 tv.doCommand(by: #selector(NSResponder.insertTab(_:)))
                 waitForPartner(tv)
                 let acceptedAfterTab = stub.feedbackItems.filter { $0.outcome == .accepted }.map(\.suggestionId).joined(separator: ",")
                 log("writing-partner-bandleader-spelling-accept", "Tab on offered 'their'",
                     "text=\(box.text) offered=\(coord.writingPartner.suggestions.count) accepted=\(acceptedAfterTab)",
                     expect: "text=We use Pixerate from there on Uchiage. offered=0 accepted=sug-term-pixerate,sug-wrong-form,sug-offer-their")

                 // Undo the accepted suggestion -> reverts to 'their' and reports .undone
                 tv.undoManager?.undo(); pump(0.3)
                 waitForPartner(tv)
                 let lastFeedback = stub.feedbackItems.last.map { "\($0.suggestionId):\($0.outcome.rawValue)" } ?? "none"
                 log("writing-partner-bandleader-spelling-undo", "⌘Z after accepting 'there'",
                     "text=\(box.text) lastFeedback=\(lastFeedback)",
                     expect: "text=We use Pixerate from their on Uchiage. lastFeedback=sug-offer-their:undone")
             }

             // Context-aware spelling on device (#98): the model's corrections, judged by ContextSpelling,
             // play through the partner's cursor without moving the caret; low-confidence ones are only
             // offered; a misspelling that recurs in the document is left alone
             do {
                 settleEarlierPartners()
                 defaults.removeObject(forKey: WritingPartnerDefaults.stats)
                 defaults.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)
                 defaults.set(true, forKey: WritingPartnerDefaults.spelling)
                 let initial = "Send it form home so we dont loose the colur, and the colur."
                 let box = TextBox(initial)
                 let tv = makeEditor(box, styled: false)
                 let coord = tv.delegate as! SwashTextView.Coordinator
                 caretAfter(initial, in: tv)
                 let caretBefore = tv.selectedRange().location
                 let stub = StubWritingBandleader { req in
                     JazzTextLeadResponse(
                         genre: .prose,
                         palette: [JazzTextVoice(voice: .punctuate, strength: 1.0)],
                         suggestions: ContextSpelling.suggestions(from: [
                             ContextSpellingCandidate(kind: .wrongWord, original: "form", replacement: "from", confidence: 0.95),
                             ContextSpellingCandidate(kind: .wrongWord, original: "loose", replacement: "lose", confidence: 0.6),
                             ContextSpellingCandidate(kind: .spelling, original: "colur", replacement: "colour", confidence: 0.9),
                         ], paragraph: req.paragraph),
                         why: "Context spelling"
                     )
                 }
                 let detector = WritingPauseDetector(pauseDelay: 0)
                 detector.noteTyping(character: 0x2E, paragraph: initial,
                                     range: NSRange(location: 0, length: (initial as NSString).length),
                                     caret: (initial as NSString).length)
                 coord.writingPartner.setBandleaderForTesting(stub)
                 coord.writingPartner.setPauseDetectorForTesting(detector)
                 coord.writingPartner.triggerPauseCheckForTesting(in: tv, coordinator: coord)
                 waitForPartner(tv)
                 // In Copyedit an unsure fix is marked (#128) rather than offered: count both. The text
                 // wasn't typed with the partner on, so the paragraph's review also offers `don't`,
                 // but not `colur`, which recurs (#98)
                 let offered = (coord.writingPartner.suggestions.map { "\($0.edit.original)->\($0.edit.replacement)" }
                     + coord.writingPartner.marks.map { "\($0.original)->\($0.candidates[0])" }).joined(separator: ",")
                 let caretAfterFix = tv.selectedRange().location - caretBefore
                 log("writing-partner-context-spelling", initial,
                     "text=\(box.text) offered=\(offered) caretMoved=\(caretAfterFix)",
                     expect: "text=Send it from home so we dont loose the colur, and the colur. offered=dont->don't,loose->lose caretMoved=0")
                 if !offered.contains("dont->") {
                     // Failed once on CI only (PR #487): say why the review left `dont` alone
                     let stats = WritingPartnerStats.load(defaults)
                     failures.append("writing-partner-context-spelling (why no dont): contraction enabled=\(WritingPartnerDefaults.isRuleEnabled(.contraction, defaults)) weight=\(stats.weight(.contraction)) marks=\(coord.writingPartner.marks.count)")
                 }
                 tv.undoManager?.undo(); pump(0.3)
                 waitForPartner(tv)
                 log("writing-partner-context-spelling-undo", "⌘Z", box.text, expect: initial)
                 coord.writingPartner.setBandleaderForTesting(nil)
             }

             // Marks (#128): in Copyedit, what the partner isn't sure about changes nothing and
             // leaves a mark that survives typing, settled by review (keep or accept), by editing it,
             // or with the caret in it. Nothing is written into the Markdown.
             do {
                 defaults.removeObject(forKey: WritingPartnerDefaults.stats)
                 defaults.removeObject(forKey: WritingPartnerDefaults.suggestions)
                 defaults.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)
                 defaults.set(true, forKey: WritingPartnerDefaults.spelling)
                 let unsure: @Sendable (JazzTextLeadRequest) -> JazzTextLeadResponse = { req in
                     JazzTextLeadResponse(
                         genre: .prose, palette: [JazzTextVoice(voice: .punctuate, strength: 1.0)],
                         suggestions: ContextSpelling.suggestions(from: [
                             ContextSpellingCandidate(kind: .wrongWord, original: "form", replacement: "from", confidence: 0.9, alternatives: ["for"]),
                             ContextSpellingCandidate(kind: .wrongWord, original: "their", replacement: "there", confidence: 0.65),
                         ], paragraph: req.paragraph),
                         why: "Unsure")
                 }
                 func pause(_ coord: SwashTextView.Coordinator, _ tv: NSTextView, _ text: String) {
                     let detector = WritingPauseDetector(pauseDelay: 0)
                     detector.noteTyping(character: 0x2E, paragraph: text, range: NSRange(location: 0, length: (text as NSString).length),
                                         caret: (text as NSString).length)
                     coord.writingPartner.setPauseDetectorForTesting(detector)
                     coord.writingPartner.triggerPauseCheckForTesting(in: tv, coordinator: coord)
                     waitForPartner(tv)
                 }
                 let initial = "I came form the shop and their it was."
                 let box = TextBox(initial)
                 let tv = makeEditor(box, styled: false)
                 let coord = tv.delegate as! SwashTextView.Coordinator
                 var counts: [Int] = []
                 coord.writingPartner.onMarksChange = { counts.append($0) }
                 caretAfter(initial, in: tv)
                 coord.writingPartner.setBandleaderForTesting(StubWritingBandleader { unsure($0) })
                 pause(coord, tv, initial)
                 let markWords = { coord.writingPartner.marks.map(\.original).joined(separator: ",") }
                 log("writing-partner-marks-made", initial,
                     "text=\(box.text) marks=\(markWords()) offered=\(coord.writingPartner.suggestions.count) count=\(counts.last ?? -1)",
                     expect: "text=\(initial) marks=form,their offered=0 count=2")

                 // Typing on neither dismisses a mark nor counts against it
                 tv.insertText(" Then more", replacementRange: tv.selectedRange()); pump(0.2)
                 log("writing-partner-marks-survive-typing", "type on", "marks=\(markWords()) drawn=\(WritingPartnerOverlay.existing(in: tv)?.markLayers.count ?? 0)",
                     expect: "marks=form,their drawn=2")

                 // Review steps through them in order; Esc keeps the text as written and moves on
                 _ = coord.writingPartner.reviewMarks(in: tv, coordinator: coord)
                 let first = coord.writingPartner.suggestions.map { "\($0.edit.original)->\($0.edit.replacement)" }.joined()
                 _ = coord.writingPartner.nextCandidate(in: tv, coordinator: coord)
                 let other = coord.writingPartner.suggestions.map(\.edit.replacement).joined()
                 log("writing-partner-marks-review-order", "⌥⌘', then Show Other Choice", "first=\(first) other=\(other)", expect: "first=form->from other=for")
                 tv.doCommand(by: #selector(NSResponder.cancelOperation(_:))); pump(0.2)
                 let nowShown = coord.writingPartner.suggestions.map(\.edit.original).joined()
                 log("writing-partner-marks-keep", "Esc", "text=\(box.text) marks=\(markWords()) shown=\(nowShown)",
                     expect: "text=\(initial) Then more marks=their shown=their")
                 // Tab accepts the shown candidate through the partner's cursor, as one undo step
                 tv.doCommand(by: #selector(NSResponder.insertTab(_:)))
                 waitForPartner(tv)
                 log("writing-partner-marks-accept", "Tab", "text=\(box.text) marks=\(markWords()) reviewing=\(coord.writingPartner.isReviewing)",
                     expect: "text=I came form the shop and there it was. Then more marks= reviewing=false")
                 tv.undoManager?.undo(); pump(0.3); waitForPartner(tv)
                 log("writing-partner-marks-accept-undo", "⌘Z", box.text, expect: "\(initial) Then more")
                 // A kept word isn't marked again in this document, nor is a fix that was accepted and then undone
                 pause(coord, tv, box.text)
                 log("writing-partner-marks-kept-stays-kept", "pause again", "marks=\(markWords())", expect: "marks=")

                 // Settling a mark in place: the caret in it shows its candidate; editing it settles it your way
                 let box2 = TextBox(initial); let tv2 = makeEditor(box2, styled: true)
                 let coord2 = tv2.delegate as! SwashTextView.Coordinator
                 caretAfter(initial, in: tv2)
                 coord2.writingPartner.setBandleaderForTesting(StubWritingBandleader { unsure($0) })
                 pause(coord2, tv2, initial)
                 caretAfter("form", in: tv2); pump(0.1)
                 let shownInPlace = coord2.writingPartner.suggestions.map { "\($0.edit.original)->\($0.edit.replacement)" }.joined()
                 log("writing-partner-marks-caret-in-mark", "caret after 'form'", "shown=\(shownInPlace)", expect: "shown=form->from")
                 caretAfter("thei", in: tv2)
                 tv2.insertText("x", replacementRange: tv2.selectedRange()); pump(0.2)
                 // Typing inside the sentence also has it reviewed on the pause (a comma before `and`
                 // may be offered): only the spelling marks matter here
                 log("writing-partner-marks-edited", "type inside 'their'", "text=\(box2.text) marks=\(coord2.writingPartner.marks.filter { $0.edit.rules.contains(.spelling) }.map(\.original).joined(separator: ","))",
                     expect: "text=I came form the shop and theixr it was. marks=form")

                 // A click on a mark places the caret and opens its choices; it never changes the text by
                 // itself, and the candidate isn't shown in place until the click ends
                 let boxClick = TextBox(initial); let tvClick = makeEditor(boxClick, styled: true)
                 let coordClick = tvClick.delegate as! SwashTextView.Coordinator
                 caretAfter(initial, in: tvClick)
                 coordClick.writingPartner.setBandleaderForTesting(StubWritingBandleader { unsure($0) })
                 pause(coordClick, tvClick, initial)
                 final class Seen { var value = "unset" }
                 let shownDuringClick = Seen()
                 func click(_ word: String, in tv: NSTextView, shownDuringClick: Seen) {
                     let ns = tv.string as NSString
                     let range = ns.range(of: word)
                     guard let lm = tv.layoutManager, let tc = tv.textContainer, range.location != NSNotFound else { return }
                     let glyphs = lm.glyphRange(forCharacterRange: NSRange(location: range.location + 1, length: 1), actualCharacterRange: nil)
                     let rect = lm.boundingRect(forGlyphRange: glyphs, in: tc)
                     let p = NSPoint(x: rect.midX + tv.textContainerOrigin.x, y: rect.midY + tv.textContainerOrigin.y)
                     func event(_ type: NSEvent.EventType) -> NSEvent {
                         NSEvent.mouseEvent(with: type, location: tv.convert(p, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: tv.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1,
                                            pressure: type == .leftMouseUp ? 0 : 1)!
                     }
                     NSApp.postEvent(event(.leftMouseUp), atStart: false)
                     let observer = NotificationCenter.default.addObserver(forName: NSTextView.didChangeSelectionNotification, object: tv, queue: nil) { _ in
                         MainActor.assumeIsolated { shownDuringClick.value = (tv.delegate as! SwashTextView.Coordinator).writingPartner.suggestions.map(\.edit.original).joined() }
                     }
                     tv.mouseDown(with: event(.leftMouseDown))
                     NotificationCenter.default.removeObserver(observer)
                     pump(0.1)
                 }
                 click("form", in: tvClick, shownDuringClick: shownDuringClick)
                 let overlayClick = WritingPartnerOverlay.existing(in: tvClick)
                 let choiceTitles = overlayClick?.choicesView?.rows.map(\.item.title).joined(separator: "|") ?? "none"
                 log("writing-partner-click-opens-choices", "click on 'form'",
                     "text=\(boxClick.text) choices=\(choiceTitles) shownDuringClick=\(shownDuringClick.value) shown=\(coordClick.writingPartner.suggestions.map(\.edit.original).joined())",
                     expect: "text=\(initial) choices=Use “from”|Use “for”|Keep “form”|Learn Spelling shownDuringClick= shown=form")
                 // The callout doesn't sit on the word's line
                 if let choicesFrame = overlayClick?.choicesView?.frame,
                    let wordRect = MacWritingPartnerHost.host(for: tvClick)?.partnerRects(forRaw: (initial as NSString).range(of: "form")).first {
                     log("writing-partner-choices-beside-word", "callout frame", "\(choicesFrame.intersects(wordRect))", expect: "false")
                 }
                 // A second click on the same mark still doesn't apply it
                 click("form", in: tvClick, shownDuringClick: shownDuringClick)
                 log("writing-partner-second-click-keeps-text", "click again", boxClick.text, expect: initial)
                 // Choosing the other candidate applies it, through the partner's cursor
                 overlayClick?.choicesView?.choose(titled: "Use “for”")
                 waitForPartner(tvClick)
                 log("writing-partner-choice-applies", "choose 'for'",
                     "text=\(boxClick.text) choicesOpen=\(overlayClick?.choicesView != nil)",
                     expect: "text=I came for the shop and their it was. choicesOpen=false")
                 // Clicking the other mark, then moving away, closes its choices and leaves it marked
                 click("their", in: tvClick, shownDuringClick: shownDuringClick)
                 let openOnTheir = overlayClick?.choicesView != nil
                 caretAfter("I came", in: tvClick); pump(0.1)
                 log("writing-partner-choices-close-on-move", "click 'their', then move the caret",
                     "opened=\(openOnTheir) open=\(overlayClick?.choicesView != nil) marks=\(coordClick.writingPartner.marks.map(\.original).joined(separator: ","))",
                     expect: "opened=true open=false marks=their")
                 // Tab with the choices open accepts the shown candidate
                 click("their", in: tvClick, shownDuringClick: shownDuringClick)
                 tvClick.doCommand(by: #selector(NSResponder.insertTab(_:)))
                 waitForPartner(tvClick)
                 log("writing-partner-choices-tab", "click 'their', Tab",
                     "text=\(boxClick.text) open=\(overlayClick?.choicesView != nil)",
                     expect: "text=I came for the shop and there it was. open=false")
                 coordClick.writingPartner.setBandleaderForTesting(nil)

                 // With Suggestions off (#229), uncertain fixes are left alone: neither marked nor offered
                 defaults.set(false, forKey: WritingPartnerDefaults.suggestions)
                 let box3 = TextBox(initial); let tv3 = makeEditor(box3, styled: false)
                 let coord3 = tv3.delegate as! SwashTextView.Coordinator
                 caretAfter(initial, in: tv3)
                 coord3.writingPartner.setBandleaderForTesting(StubWritingBandleader { unsure($0) })
                 pause(coord3, tv3, initial)
                 log("writing-partner-marks-off", "switch off", "marks=\(coord3.writingPartner.marks.count) offered=\(coord3.writingPartner.suggestions.count)",
                     expect: "marks=0 offered=0")
                 defaults.removeObject(forKey: WritingPartnerDefaults.suggestions)
                 coord.writingPartner.setBandleaderForTesting(nil)
                 coord2.writingPartner.setBandleaderForTesting(nil)
                 coord3.writingPartner.setBandleaderForTesting(nil)
             }

             // Proper capitals (#266): typing tier + ⌘Z learning, pause-tier proper noun marks & repeated-lowercase suppression
             do {
                 defaults.removeObject(forKey: WritingPartnerDefaults.stats)
                 defaults.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)
                 WritingPartnerDefaults.setIntroShown(true, defaults)

                 let box = TextBox("")
                 let tv = makeEditor(box, styled: true)
                 typeEach("meet on monday ", into: tv)
                 log("writing-partner-proper-capitals-typing", "type 'meet on monday '", box.text, expect: "Meet on Monday ")
                 tv.undoManager?.undo(); pump(0.3); waitForPartner(tv)
                 let statsAfterUndo = WritingPartnerStats.load(defaults)
                 log("writing-partner-proper-capitals-undo", "⌘Z", "text=\(box.text) weight=\(statsAfterUndo.weight(.properCapitals))",
                     expect: "text=Meet on monday  weight=0.5")

                 let boxPause = TextBox("I visited paris yesterday.")
                 let tvPause = makeEditor(boxPause, styled: true)
                 let coordPause = tvPause.delegate as! SwashTextView.Coordinator
                 coordPause.writingPartner.properCapitalsNameTaggerForTesting = { text in
                     let ns = text as NSString
                     let r = ns.range(of: "paris")
                     return r.location == NSNotFound ? [] : [(r, .placeName)]
                 }
                 caretAfter("I visited paris yesterday.", in: tvPause)
                 let detPause = WritingPauseDetector(pauseDelay: 0)
                 detPause.noteTyping(character: 0x2E, paragraph: boxPause.text, range: NSRange(location: 0, length: (boxPause.text as NSString).length), caret: (boxPause.text as NSString).length, enterEndedSentence: false)
                 coordPause.writingPartner.setPauseDetectorForTesting(detPause)
                 coordPause.writingPartner.triggerPauseCheckForTesting(in: tvPause, coordinator: coordPause)
                 pump(0.1)
                 log("writing-partner-proper-capitals-pause-mark", "pause on 'paris'",
                     coordPause.writingPartner.marks.map(\.original).joined(separator: ","),
                     expect: "paris")

                 // Typing 'paris' lowercase a second time clears its mark automatically
                 typeEach(" Love paris ", into: tvPause)
                 log("writing-partner-proper-capitals-repeated-clears-mark", "type second 'paris'",
                     "marks=\(coordPause.writingPartner.marks.map(\.original).joined(separator: ","))",
                     expect: "marks=")
                 defaults.removeObject(forKey: WritingPartnerDefaults.stats)
             }

             // Unmatched quotes & brackets (#267): local pause check marks the opening delimiter
             // without modifying text (even with no bandleader and in Ghostwrite), offers the close
             // at sentence end on review/Tab, clears on manual close or continuation paragraph, and
             // respects Suggestions off.
             do {
                 defaults.removeObject(forKey: WritingPartnerDefaults.stats)
                 defaults.removeObject(forKey: WritingPartnerDefaults.suggestions)
                 defaults.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)
                 let initial = "He said \"I'll be there."
                 let box = TextBox(initial)
                 let tv = makeEditor(box, styled: true)
                 let coord = tv.delegate as! SwashTextView.Coordinator
                 caretAfter(initial, in: tv)
                 coord.writingPartner.setBandleaderForTesting(nil)
                 coord.writingPartner.triggerPauseCheckForTesting(in: tv, coordinator: coord)
                 waitForPartner(tv)
                 let markLocs = coord.writingPartner.marks.map { "\($0.range.location):\($0.closingMark ?? "")" }.joined(separator: ",")
                 log("writing-partner-unmatched-mark-pause", initial,
                     "text=\(box.text) marks=\(markLocs) offered=\(coord.writingPartner.suggestions.count)",
                     expect: "text=\(initial) marks=8:\" offered=0")

                 // Review + Tab inserts closing quote at sentence end as one Suggestion undo step
                 _ = coord.writingPartner.reviewMarks(in: tv, coordinator: coord)
                 tv.doCommand(by: #selector(NSResponder.insertTab(_:)))
                 waitForPartner(tv)
                 log("writing-partner-unmatched-mark-accept", "⌥⌘' then Tab",
                     "text=\(box.text) marks=\(coord.writingPartner.marks.count)",
                     expect: "text=He said \"I'll be there.\" marks=0")
                 tv.undoManager?.undo(); pump(0.3); waitForPartner(tv)
                 log("writing-partner-unmatched-mark-undo", "⌘Z", box.text, expect: initial)

                 // Manual close clears mark immediately
                 let box2 = TextBox(initial)
                 let tv2 = makeEditor(box2, styled: false)
                 let coord2 = tv2.delegate as! SwashTextView.Coordinator
                 caretAfter(initial, in: tv2)
                 coord2.writingPartner.triggerPauseCheckForTesting(in: tv2, coordinator: coord2)
                 waitForPartner(tv2)
                 tv2.insertText("\"", replacementRange: tv2.selectedRange()); pump(0.1)
                 log("writing-partner-unmatched-mark-manual-close", "type \"",
                     "text=\(box2.text) marks=\(coord2.writingPartner.marks.count)",
                     expect: "text=He said \"I'll be there.\" marks=0")

                 // Multi-paragraph continuation clears prior paragraph's mark
                 let multiInit = "\"Para 1.\n\n\"Para 2."
                 let box3 = TextBox(multiInit)
                 let tv3 = makeEditor(box3, styled: false)
                 let coord3 = tv3.delegate as! SwashTextView.Coordinator
                 caretAfter(multiInit, in: tv3)
                 coord3.writingPartner.triggerPauseCheckForTesting(in: tv3, coordinator: coord3)
                 waitForPartner(tv3)
                 let multiMarks = coord3.writingPartner.marks.map(\.range.location)
                 log("writing-partner-unmatched-mark-multiparagraph", multiInit,
                     "marks=\(multiMarks)", expect: "marks=[10]")

                 // Suggestions off suppresses unmatched marks
                 defaults.set(false, forKey: WritingPartnerDefaults.suggestions)
                 let box4 = TextBox(initial)
                 let tv4 = makeEditor(box4, styled: false)
                 let coord4 = tv4.delegate as! SwashTextView.Coordinator
                 caretAfter(initial, in: tv4)
                 coord4.writingPartner.triggerPauseCheckForTesting(in: tv4, coordinator: coord4)
                 waitForPartner(tv4)
                 log("writing-partner-unmatched-mark-suggestions-off", "Suggestions off",
                     "marks=\(coord4.writingPartner.marks.count)", expect: "marks=0")
                 defaults.removeObject(forKey: WritingPartnerDefaults.suggestions)
             }

             // macOS 1.74.4 feedback: stray characters after a stop are marked on a pause; a word the
             // caret leaves is checked; an edit in the middle of a sentence rechecks the whole sentence
             do {
                 defaults.removeObject(forKey: WritingPartnerDefaults.stats)
                 defaults.set(true, forKey: WritingPartnerDefaults.suggestions)
                 defaults.set(true, forKey: WritingPartnerDefaults.spelling)
                 defaults.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)

                 let strayText = "It fixed itself./"
                 let strayBox = TextBox(strayText)
                 let tvStray = makeEditor(strayBox, styled: true)
                 let coordStray = tvStray.delegate as! SwashTextView.Coordinator
                 caretAfter(strayText, in: tvStray)
                 coordStray.writingPartner.setBandleaderForTesting(nil)
                 coordStray.writingPartner.triggerPauseCheckForTesting(in: tvStray, coordinator: coordStray)
                 waitForPartner(tvStray)
                 let strayMarks = coordStray.writingPartner.marks.map { "\($0.original)→\($0.candidates.first ?? "")" }
                 log("writing-partner-stray-characters-pause", strayText, "text=\(strayBox.text) marks=\(strayMarks)",
                     expect: "text=\(strayText) marks=[\"./→.\"]")

                 for styled in [true, false] {
                     let mode = styled ? "styled" : "source"
                     // The caret leaves `itslef` (a click elsewhere): the word is marked with its fix
                     let leftText = "It fixed itslef and then stopped."
                     let leftBox = TextBox(leftText)
                     let tvLeft = makeEditor(leftBox, styled: styled)
                     let coordLeft = tvLeft.delegate as! SwashTextView.Coordinator
                     caretAfter("itsl", in: tvLeft); pump(0.05)
                     caretAfter("stopped", in: tvLeft); pump(0.2)
                     let leftMarks = coordLeft.writingPartner.marks.map { "\($0.original)→\($0.candidates.first ?? "")" }
                     log("writing-partner-word-left-checked-\(mode)", leftText, "text=\(leftBox.text) marks=\(leftMarks)",
                         expect: "text=\(leftText) marks=[\"itslef→itself\"]")

                     // Typing in the middle of a sentence: on the pause, the words before the edit in that
                     // sentence are looked at again
                     let midText = "The dog ran fast. It was teh best day."
                     let midBox = TextBox(midText)
                     let tvMid = makeEditor(midBox, styled: styled)
                     let coordMid = tvMid.delegate as! SwashTextView.Coordinator
                     coordMid.writingPartner.setBandleaderForTesting(nil)
                     coordMid.writingPartner.setPauseDetectorForTesting(WritingPauseDetector(pauseDelay: 0.2))
                     caretAfter("best", in: tvMid)
                     typeEach(" sunny", into: tvMid)
                     pump(0.6); waitForPartner(tvMid)
                     let midMarks = coordMid.writingPartner.marks.map { "\($0.original)→\($0.candidates.first ?? "")" }
                     log("writing-partner-mid-sentence-recheck-\(mode)", "type \" sunny\" after best",
                         "text=\(midBox.text) marks=\(midMarks)",
                         expect: "text=The dog ran fast. It was teh best sunny day. marks=[\"teh→the\"]")
                 }
                 defaults.removeObject(forKey: WritingPartnerDefaults.suggestions)
                 defaults.set(false, forKey: WritingPartnerDefaults.spelling)
                 defaults.removeObject(forKey: WritingPartnerDefaults.stats)
             }

             // Pre-warm LanguageModelSession on key-window attach & activation (SWA-43)
             do {
                 defaults.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)
                 WritingPartnerDefaults.setIntroShown(true, defaults)

                 let prewarmStub = StubWritingBandleader { _ in nil }
                 WritingBandleaderFactory.overrideBandleader = prewarmStub
                 let box = TextBox("Hello world.")
                 let tv = makeEditor(box, styled: true)
                 let coord = tv.delegate as! SwashTextView.Coordinator
                 coord.writingPartner.prewarmBandleaderIfNeeded(in: tv, coordinator: coord)
                 let countOnAttach = prewarmStub.prewarmCount
                 // Switching documents resets the session and pre-warms again
                 coord.writingPartner.documentDidChange()
                 coord.writingPartner.prewarmBandleaderIfNeeded(in: tv, coordinator: coord)
                 let countAfterDocChange = prewarmStub.prewarmCount

                 // When mode is .off or paused, prewarm stays silent
                 defaults.set(WritingPartnerMode.off.rawValue, forKey: WritingPartnerDefaults.mode)
                 let offStub = StubWritingBandleader { _ in nil }
                 WritingBandleaderFactory.overrideBandleader = offStub
                 coord.writingPartner.resetBandleaderSession()
                 coord.writingPartner.prewarmBandleaderIfNeeded(in: tv, coordinator: coord)
                 let countWhenOff = offStub.prewarmCount

                 defaults.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)
                 coord.writingPartner.setPaused(true)
                 coord.writingPartner.prewarmBandleaderIfNeeded(in: tv, coordinator: coord)
                 let countWhenPaused = offStub.prewarmCount

                 WritingBandleaderFactory.overrideBandleader = nil
                 coord.writingPartner.setPaused(false)
                 log("writing-partner-prewarm", "attach + docChange + mode/.off/paused",
                     "attach=\(countOnAttach) docChange=\(countAfterDocChange) off=\(countWhenOff) paused=\(countWhenPaused)",
                     expect: "attach=1 docChange=2 off=0 paused=0")
             }

             // Broken & split list items (SWA-83):
             // 1. Typing "1.First" or "1.\nFirst" waits while caret is in the block/pair, then tidies on leave
             //    as one "Formatting" undo step and reverts cleanly from the Copyedit edit layer.
             for styled in [true, false] {
                 let mode = styled ? "styled" : "source"
                 defaults.removeObject(forKey: WritingPartnerDefaults.stats)
                 defaults.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)
                 let bMissing = TextBox(""); let tvMissing = makeEditor(bMissing, styled: styled)
                 typeEach("1.First", into: tvMissing)
                 log("writing-partner-broken-list-waits-\(mode)", "type 1.First", bMissing.text, expect: "1.First")
                 typeEach("\n\n", into: tvMissing)
                 waitForPartner(tvMissing)
                 log("writing-partner-broken-list-tidies-\(mode)", "leave 1.First",
                     "text=\(bMissing.text) undo=\(tvMissing.undoManager?.undoActionName ?? "")",
                     expect: "text=1. First\n\n undo=Formatting")
                 tvMissing.undoManager?.undo(); pump(0.3)
                 log("writing-partner-broken-list-undo-\(mode)", "⌘Z", bMissing.text, expect: "1.First\n\n")

                 defaults.removeObject(forKey: WritingPartnerDefaults.stats)
                 let bDangling = TextBox(""); let tvDangling = makeEditor(bDangling, styled: styled)
                 let coordDangling = tvDangling.delegate as! SwashTextView.Coordinator
                 typeEach("1.\nFirst\n\nNext", into: tvDangling)
                 let danglingLayer = coordDangling.writingPartner.layerEdits(in: tvDangling, coordinator: coordDangling)
                 log("writing-partner-dangling-list-\(mode)", "1.\\nFirst\\n\\nNext",
                     "text=\(bDangling.text) layers=\(danglingLayer.count)",
                     expect: "text=1. First\n\nNext layers=1")
                 if let firstId = danglingLayer.first?.id {
                     _ = coordDangling.writingPartner.revertEdits(Set([firstId]), in: tvDangling, coordinator: coordDangling)
                     pump(0.1)
                     log("writing-partner-dangling-list-revert-\(mode)", "revert layer", bDangling.text, expect: "1.\nFirst\n\nNext")
                 }
             }

             // 2. Pause-tier split-list suggestion shows "Fix list", accepts via Tab onto Copyedit layer,
             //    and applies onto Ghostwrite layer in Ghostwrite mode.
             do {
                 let split = "1. First\n\nSecond\n\n3. Third"
                 let fixed = "1. First\n2. Second\n3. Third"
                 let makeSplitStub = {
                     StubWritingBandleader { req in
                         let suggestion = JazzTextSuggestion(
                             id: "sug-split-list",
                             kind: .list,
                             range: JazzTextRange(start: 0, end: (req.paragraph as NSString).length),
                             replacement: fixed,
                             why: "Merge split list items"
                         )
                         return JazzTextLeadResponse(
                             genre: .list,
                             palette: [JazzTextVoice(voice: .punctuate, strength: 1.0)],
                             suggestions: [suggestion],
                             why: "Split ordered list"
                         )
                     }
                 }

                 defaults.removeObject(forKey: WritingPartnerDefaults.stats)
                 defaults.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)
                 let boxCopy = TextBox(split)
                 let tvCopy = makeEditor(boxCopy, styled: false)
                 let coordCopy = tvCopy.delegate as! SwashTextView.Coordinator
                 caretAfter("Third", in: tvCopy)
                 let detCopy = WritingPauseDetector(pauseDelay: 0)
                 detCopy.noteTyping(character: 0x0A, paragraph: split, range: NSRange(location: 0, length: (split as NSString).length),
                                    caret: (split as NSString).length, enterEndedSentence: true)
                 coordCopy.writingPartner.setBandleaderForTesting(makeSplitStub())
                 coordCopy.writingPartner.setPauseDetectorForTesting(detCopy)
                 coordCopy.writingPartner.triggerPauseCheckForTesting(in: tvCopy, coordinator: coordCopy)
                 waitForPartner(tvCopy)
                 let promptTitle = WritingPartnerOverlay.existing(in: tvCopy)?.suggestionPrompt?.currentTitle ?? ""
                 // The prompt is a callout beside the lines, never over the line the caret is on
                 if let prompt = WritingPartnerOverlay.existing(in: tvCopy)?.suggestionPrompt,
                    let hostCopy = MacWritingPartnerHost.host(for: tvCopy, coordinator: coordCopy),
                    let caretLine = hostCopy.partnerCaretRect(atRaw: hostCopy.partnerRawSelection.location) {
                     let line = NSRect(x: 0, y: caretLine.minY, width: tvCopy.bounds.width, height: caretLine.height)
                     log("writing-partner-structural-prompt-off-caret-line", "prompt frame vs caret line",
                         "overlaps=\(prompt.frame.intersects(line))", expect: "overlaps=false")
                 }
                 tvCopy.doCommand(by: #selector(NSResponder.insertTab(_:)))
                 waitForPartner(tvCopy)
                 let copyLayer = coordCopy.writingPartner.layerEdits(in: tvCopy, coordinator: coordCopy).map(\.layer.rawValue).joined(separator: ",")
                 log("writing-partner-split-list-copyedit", "Fix list + Tab",
                     "title=\(promptTitle) text=\(boxCopy.text) layer=\(copyLayer)",
                     expect: "title=Fix list text=\(fixed) layer=copyedit")
                 tvCopy.undoManager?.undo(); pump(0.3)
                 log("writing-partner-split-list-copyedit-undo", "⌘Z", boxCopy.text, expect: split)
                 coordCopy.writingPartner.setBandleaderForTesting(nil)

                 let savedIsPixerate = WritingBandleaderFactory.isPixerateAvailable
                 WritingBandleaderFactory.isPixerateAvailable = { true }
                 defaults.set(WritingPartnerMode.ghostwrite.rawValue, forKey: WritingPartnerDefaults.mode)
                 let boxGhost = TextBox(split)
                 let tvGhost = makeEditor(boxGhost, styled: false)
                 let coordGhost = tvGhost.delegate as! SwashTextView.Coordinator
                 caretAfter("Third", in: tvGhost)
                 let detGhost = WritingPauseDetector(pauseDelay: 0)
                 detGhost.noteTyping(character: 0x0A, paragraph: split, range: NSRange(location: 0, length: (split as NSString).length),
                                     caret: (split as NSString).length, enterEndedSentence: true)
                 coordGhost.writingPartner.setBandleaderForTesting(makeSplitStub())
                 coordGhost.writingPartner.setPauseDetectorForTesting(detGhost)
                 coordGhost.writingPartner.triggerPauseCheckForTesting(in: tvGhost, coordinator: coordGhost)
                 waitForPartner(tvGhost)
                 let ghostLayer = coordGhost.writingPartner.layerEdits(in: tvGhost, coordinator: coordGhost).map(\.layer.rawValue).joined(separator: ",")
                 log("writing-partner-split-list-ghostwrite", "Ghostwrite auto-fix",
                     "text=\(boxGhost.text) layer=\(ghostLayer)",
                     expect: "text=\(fixed) layer=ghostwrite")
                 if let hostGhost = MacWritingPartnerHost.host(for: tvGhost, coordinator: coordGhost) {
                     _ = coordGhost.writingPartner.revertLayer(.ghostwrite, in: hostGhost)
                 }
                 pump(0.1)
                 log("writing-partner-split-list-ghostwrite-revert", "revert Ghostwrite", boxGhost.text, expect: split)
                 coordGhost.writingPartner.setBandleaderForTesting(nil)

                 // Stored Ghostwrite without Pro behaves as Copyedit and keeps UserDefaults intact (#268)
                 WritingBandleaderFactory.isPixerateAvailable = { false }
                 let boxLapsed = TextBox(split)
                 let tvLapsed = makeEditor(boxLapsed, styled: false)
                 let coordLapsed = tvLapsed.delegate as! SwashTextView.Coordinator
                 caretAfter("Third", in: tvLapsed)
                 let detLapsed = WritingPauseDetector(pauseDelay: 0)
                 detLapsed.noteTyping(character: 0x0A, paragraph: split, range: NSRange(location: 0, length: (split as NSString).length),
                                      caret: (split as NSString).length, enterEndedSentence: true)
                 // Without `hasPro: false` a test bandleader counts as Swash Pro, and Ghostwrite runs
                 coordLapsed.writingPartner.setBandleaderForTesting(makeSplitStub(), hasPro: false)
                 coordLapsed.writingPartner.setPauseDetectorForTesting(detLapsed)
                 coordLapsed.writingPartner.triggerPauseCheckForTesting(in: tvLapsed, coordinator: coordLapsed)
                 waitForPartner(tvLapsed)
                 let lapsedOffered = coordLapsed.writingPartner.hasActiveSuggestion
                 let lapsedStored = defaults.string(forKey: WritingPartnerDefaults.mode) ?? ""
                 log("writing-partner-split-list-lapsed-ghostwrite", "stored ghostwrite without Pro",
                     "offered=\(lapsedOffered) text=\(boxLapsed.text) stored=\(lapsedStored)",
                     expect: "offered=true text=\(split) stored=ghostwrite")
                 coordLapsed.writingPartner.setBandleaderForTesting(nil)
                 WritingBandleaderFactory.isPixerateAvailable = savedIsPixerate

                 // PartnerIntroductionView Pro gating (#268)
                 let intro = PartnerIntroductionView(frame: NSRect(origin: .zero, size: PartnerIntroductionView.preferredSize))
                 var chosenFree: WritingPartnerMode?
                 var paywallOpened = 0
                 intro.configure(
                     onChooseMode: { chosenFree = $0 },
                     onRequirePro: { paywallOpened += 1 },
                     isSubscribed: false,
                     onDismiss: {}
                 )
                 let freeTitle = intro.ghostwriteButton.title
                 let freeAx = intro.ghostwriteButton.accessibilityLabel() ?? ""
                 intro.ghostwriteButton.performClick(nil)
                 var chosenPro: WritingPartnerMode?
                 intro.configure(
                     onChooseMode: { chosenPro = $0 },
                     onRequirePro: { paywallOpened += 1 },
                     isSubscribed: true,
                     onDismiss: {}
                 )
                 let proTitle = intro.ghostwriteButton.title
                 intro.ghostwriteButton.performClick(nil)
                 log("writing-partner-intro-pro-gating", "PartnerIntroductionView Free vs Pro",
                     "free=\(freeTitle) ax=\(freeAx) chosenFree=\(chosenFree?.rawValue ?? "none") paywall=\(paywallOpened) pro=\(proTitle) chosenPro=\(chosenPro?.rawValue ?? "none")",
                     expect: "free=Ghostwrite · Pro ax=Ghostwrite, requires Swash Pro chosenFree=none paywall=1 pro=Ghostwrite chosenPro=ghostwrite")
             }

             // Short-sentence pause punctuation (#263): only after Enter or moving caret off the line,
             // and even when no bandleader provider is configured.
             do {
                 defaults.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)
                 let initial = "First paragraph.\n\n\n\nSecond paragraph."
                 let boxShort = TextBox(initial)
                 let tvShort = makeEditor(boxShort, styled: false)
                 let coordShort = tvShort.delegate as! SwashTextView.Coordinator
                 let detShort = WritingPauseDetector(pauseDelay: 0.05)
                 coordShort.writingPartner.setPauseDetectorForTesting(detShort)
                 let insertOffset = ("First paragraph.\n\n" as NSString).length
                 tvShort.setSelectedRange(NSRange(location: insertOffset, length: 0))
                 typeEach("Very true", into: tvShort)
                 pump(0.15)
                 log("writing-partner-short-sentence-waits-at-caret", "type 'Very true' and pause at line end",
                     boxShort.text, expect: "First paragraph.\n\nVery true\n\nSecond paragraph.")
                 caretAfter("Second paragraph.", in: tvShort)
                 waitForPartner(tvShort)
                 log("writing-partner-short-sentence-pause", "move caret off line",
                     boxShort.text, expect: "First paragraph.\n\nVery true.\n\nSecond paragraph.")
                 tvShort.undoManager?.undo()
                 pump(0.1)
                 log("writing-partner-short-sentence-undo", "⌘Z",
                     boxShort.text, expect: "First paragraph.\n\nVery true\n\nSecond paragraph.")
             }

             // Inline MCP Agent Presence & Bidirectional Cursor Remapping (#151)
             do {
                 defaults.set(WritingPartnerMode.off.rawValue, forKey: WritingPartnerDefaults.mode)
                 let md = "# Heading\n\nHello **bold** world"
                 let box = TextBox(md)
                 let controller = SwashEditorController()
                 let binding = Binding<String>(get: { box.text }, set: { box.text = $0 })
                 let editor = SwashTextView(text: binding, selectedRange: .constant(nil), selectionRect: .constant(nil),
                                            isStyled: true, flavor: .github, controller: controller)
                 let host = NSHostingView(rootView: editor.frame(width: 600, height: 600))
                 host.frame = NSRect(x: 0, y: 0, width: 600, height: 600)
                 let win = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
                 win.contentView = host
                 windows.append(win)
                 host.layoutSubtreeIfNeeded()
                 pump(0.3)
                 let tv = findTextView(in: host)!
                 let coord = tv.delegate as! SwashTextView.Coordinator
                 win.makeFirstResponder(tv)

                 // Place user caret right before "world" (raw offset 26)
                 let worldRaw = (md as NSString).range(of: "world").location
                 tv.setSelectedRange(coord.storageRange(forRaw: NSRange(location: worldRaw, length: 0), in: tv))
                 pump(0.05)

                 // Agent inserts "dear " at raw offset 11 (before "Hello") and shows presence
                 let updated = (md as NSString).replacingCharacters(in: NSRange(location: 11, length: 0), with: "dear ")
                 _ = controller.applyAgentEdit(
                     newText: updated,
                     edits: [(range: NSRange(location: 11, length: 0), replacementLength: 5)],
                     actionName: "Insert Text"
                 )
                 let store = AgentCaretStore()
                 controller.agentCarets = store
                 store.set(AgentCaretInfo(id: "mcp:agent", name: "Agent"), anchor: 16, head: 16)
                 store.markChanges("mcp:agent", [NSRange(location: 11, length: 5)])
                 pump(0.1)

                 let userRawAfterAgentInsert = coord.rawRange(forStorage: tv.selectedRange(), in: tv)
                 let overlay = WritingPartnerOverlay.existing(in: tv)
                 let hasOverlayPresence = overlay?.hasExternalCarets == true
                 let overlayStage = !(store.caret("mcp:agent")?.changed.isEmpty ?? true)
                 let emptyCaretRect = WritingPartnerOverlay.caretRect(at: 0, in: tv) != nil

                 // User types "!" at their remapped cursor (before "world") -> triggers onUserRawEdit
                 var userEditCaptured: (range: NSRange, len: Int)?
                 controller.onUserRawEdit = { r, l, _ in
                     userEditCaptured = (r, l)
                 }
                 tv.insertText("!", replacementRange: tv.selectedRange())
                 pump(0.1)
                 controller.agentCarets = nil
                 let detached = overlay?.hasExternalCarets == false

                 log("agent-presence-and-remapping", md,
                     "userCaret=\(userRawAfterAgentInsert.location) expected=\(worldRaw + 5) presence=\(hasOverlayPresence) stageLanded=\(overlayStage) caretRect=\(emptyCaretRect) userEdit=\(userEditCaptured?.len ?? -1) detached=\(detached)",
                     expect: "userCaret=\(worldRaw + 5) expected=\(worldRaw + 5) presence=true stageLanded=true caretRect=true userEdit=1 detached=true")
             }

             defaults.removeObject(forKey: WritingPartnerDefaults.spelling)
             defaults.removeObject(forKey: WritingPartnerDefaults.doubledWords)
             if let savedMode { defaults.set(savedMode, forKey: WritingPartnerDefaults.mode) } else { defaults.removeObject(forKey: WritingPartnerDefaults.mode) }
             if let savedStats { defaults.set(savedStats, forKey: WritingPartnerDefaults.stats) } else { defaults.removeObject(forKey: WritingPartnerDefaults.stats) }
             if let savedChatStats { defaults.set(savedChatStats, forKey: WritingPartnerDefaults.chatStats) } else { defaults.removeObject(forKey: WritingPartnerDefaults.chatStats) }
             if let savedIntroShown { defaults.set(savedIntroShown, forKey: WritingPartnerDefaults.introShown) } else { defaults.removeObject(forKey: WritingPartnerDefaults.introShown) }
        }

        // Multi-agent external carets rendered with distinct colours and name tags in WritingPartnerOverlay (#152)
        do {
            let box = TextBox("Hello world and friends")
            let tv = makeEditor(box, styled: true)
            let coord = tv.delegate as! SwashTextView.Coordinator
            let store = AgentCaretStore()
            let overlay = WritingPartnerOverlay.overlay(for: tv)
            overlay.attachExternal(carets: store, coordinator: coord)
            store.set(AgentCaretInfo(id: "mcp:claude", name: "Claude", color: "#7c3aed"), anchor: 0, head: 5)
            store.set(AgentCaretInfo(id: "mcp:cursor", name: "Cursor", color: "#db2777"), anchor: 16, head: 16)
            store.markChanges("mcp:claude", [NSRange(location: 0, length: 5)])
            pump(0.1)
            let sublayers = overlay.layer?.sublayers ?? []
            let aboveLayers = sublayers.flatMap { $0.sublayers ?? [] }
            let tagTexts = aboveLayers.compactMap { layer -> String? in
                for sub in layer.sublayers ?? [] {
                    if let textLayer = sub as? CATextLayer, let attr = textLayer.string as? NSAttributedString {
                        return attr.string
                    }
                }
                return nil
            }.sorted()
            store.mapThroughEdit(range: NSRange(location: 0, length: 0), length: 4)
            let cursorHeadAfter = store.caret("mcp:cursor")?.head ?? -1
            store.clear()
            pump(0.1)
            let cleared = (overlay.layer?.sublayers ?? []).isEmpty
            log("multi-agent-overlay-carets", "Claude (0..5) + Cursor (16)",
                "tags=\(tagTexts.joined(separator: ",")) cursorMoved=\(cursorHeadAfter) cleared=\(cleared)",
                expect: "tags=Claude,Cursor cursorMoved=20 cleared=true")
        }

        // Writing Tools: uncommitted edits on window close, app termination, dismantle, and safety net (SWA-55)
        do {
            // 1. Deferred Publication during Writing Tools session
            let b1 = TextBox("Initial text")
            let tv1 = makeEditor(b1)
            let coord1 = tv1.delegate as! SwashTextView.Coordinator
            (tv1 as? SwashNSTextView)?.writingToolsActiveOverride = true
            if #available(macOS 15.0, *) {
                coord1.textViewWritingToolsWillBegin(tv1)
            }
            tv1.insertText(" rewritten", replacementRange: NSRange(location: (tv1.string as NSString).length, length: 0))
            pump(0.1)
            // While Writing Tools is active, parent.text should still have the old text
            log("writing-tools-deferred-publication", "Initial text", b1.text,
                "binding has not updated during active writing tools session",
                expect: "Initial text")

            // 2. Window close flush
            if let win1 = tv1.window {
                NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: win1)
                pump(0.1)
                log("writing-tools-window-close-flush", "Initial text", b1.text,
                    "window close flushes pending writing tools edits",
                    expect: "Initial text rewritten")
            }

            // 3. App termination flush
            let b2 = TextBox("App terminate test")
            let tv2 = makeEditor(b2)
            let coord2 = tv2.delegate as! SwashTextView.Coordinator
            (tv2 as? SwashNSTextView)?.writingToolsActiveOverride = true
            if #available(macOS 15.0, *) {
                coord2.textViewWritingToolsWillBegin(tv2)
            }
            tv2.insertText(" flushed", replacementRange: NSRange(location: (tv2.string as NSString).length, length: 0))
            pump(0.1)
            NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: NSApp)
            pump(0.1)
            log("writing-tools-app-terminate-flush", "App terminate test", b2.text,
                "app termination flushes pending writing tools edits",
                expect: "App terminate test flushed")

            // 4. Dismantle flush (e.g. view switching / rebuilds)
            let b3 = TextBox("Dismantle test")
            let tv3 = makeEditor(b3)
            let coord3 = tv3.delegate as! SwashTextView.Coordinator
            (tv3 as? SwashNSTextView)?.writingToolsActiveOverride = true
            if #available(macOS 15.0, *) {
                coord3.textViewWritingToolsWillBegin(tv3)
            }
            tv3.insertText(" dismantled", replacementRange: NSRange(location: (tv3.string as NSString).length, length: 0))
            pump(0.1)
            if let sv3 = tv3.enclosingScrollView {
                SwashTextView.dismantleNSView(sv3, coordinator: coord3)
                pump(0.1)
                log("writing-tools-dismantle-flush", "Dismantle test", b3.text,
                    "dismantleNSView flushes pending writing tools edits",
                    expect: "Dismantle test dismantled")
            }

            // 6. AppKit isWritingToolsActive == false safety net
            let b5 = TextBox("AppKit safety net")
            let tv5 = makeEditor(b5)
            let coord5 = tv5.delegate as! SwashTextView.Coordinator
            if #available(macOS 15.0, *) {
                coord5.textViewWritingToolsWillBegin(tv5)
            }
            // Writing Tools ended or crashed without didEnd, so tv5 reports isWritingToolsActive == false
            (tv5 as? SwashNSTextView)?.writingToolsActiveOverride = false
            tv5.insertText(" updated", replacementRange: NSRange(location: (tv5.string as NSString).length, length: 0))
            pump(0.1)
            log("writing-tools-appkit-state-safety-net", "AppKit safety net",
                "active=\(coord5.isWritingToolsActive) text=\(b5.text)",
                "AppKit inactive state clears isWritingToolsActive and flushes",
                expect: "active=false text=AppKit safety net updated")
        }

        // Writing Partner Introduction Sheet & Overlay Hit-Testing Regression Tests (SWA-81)
        do {
            let box = TextBox("Introduction Sheet Test")
            let tv = makeEditor(box, styled: true)
            let overlay = WritingPartnerOverlay.overlay(for: tv)
            guard let win = tv.window else {
                fatalError("Expected window for editor in SWA-81 test")
            }

            // 1. Overlay hit-testing on subviews (e.g. undoReminderView & suggestionPrompt)
            overlay.showUndoReminder(at: NSRect(x: 50, y: 50, width: 460, height: 42),
                                     onPause: {},
                                     onDismiss: {})
            pump(0.1)
            guard let reminder = overlay.undoReminderView else {
                fatalError("Expected undoReminderView to be present")
            }
            let pauseButton = reminder.pauseButton
            let pauseCenterInOverlay = NSPoint(x: reminder.frame.minX + pauseButton.frame.midX,
                                               y: reminder.frame.minY + pauseButton.frame.midY)
            // Hit test in superview coordinates (which is tv coordinates)
            let hitPause = overlay.hitTest(pauseCenterInOverlay)
            log("partner-overlay-hittest-reminder", "nil", "\(hitPause === pauseButton)",
                "hitTest returns reminder button instead of falling through",
                expect: "true")
            overlay.hideUndoReminder()

            // 2. Native macOS Sheet presentation attached to document window
            var chosenMode: WritingPartnerMode?
            overlay.showIntroduction(at: NSRect(x: 100, y: 100, width: 420, height: 146),
                                     onChooseMode: { mode in chosenMode = mode },
                                     onDismiss: {})
            pump(0.1)
            let sheetWindow = overlay.introductionSheetWindow
            let isSheetAttached = win.attachedSheet === sheetWindow
            log("partner-intro-sheet-attached", "false", "\(isSheetAttached)",
                "introduction appears as native attached sheet on document window",
                expect: "true")

            guard let introView = overlay.introductionView else {
                fatalError("Expected introductionView to be present")
            }

            // Verify HIG layout: Not now on left, Copyedit on right, Ghostwrite next to it
            let notNowOnLeft = introView.notNowButton.frame.minX < introView.ghostwriteButton.frame.minX
            let autoOnRight = introView.ghostwriteButton.frame.maxX < introView.copyeditButton.frame.minX
            let returnKey = introView.copyeditButton.keyEquivalent == "\r"
            let escapeKey = introView.notNowButton.keyEquivalent == "\u{1b}"
            log("partner-intro-sheet-hig-layout", "false",
                "left=\(notNowOnLeft) right=\(autoOnRight) return=\(returnKey) escape=\(escapeKey)",
                "sheet buttons follow macOS HIG layout and key equivalents",
                expect: "left=true right=true return=true escape=true")

            // Verify sheet button interaction (clicking dismisses sheet and invokes callbacks)
            introView.copyeditButton.performClick(nil)
            pump(0.1)
            let sheetDismissedAfterClick = (win.attachedSheet == nil && overlay.introductionSheetWindow == nil)
            let modeMatched = (chosenMode == .copyedit)
            log("partner-intro-sheet-button-click", "false",
                "dismissed=\(sheetDismissedAfterClick) mode=\(modeMatched)",
                "clicking sheet button dismisses sheet and chooses mode",
                expect: "dismissed=true mode=true")
        }

        // Find and replace (#271): Swash's own NSTextFinder client, driven as the find bar drives it
        func findClient(_ tv: NSTextView) -> EditorTextFinderClient? {
            (tv as? SwashNSTextView)?.textFinder.client as? EditorTextFinderClient
        }
        func replaceAll(_ query: String, with replacement: String, in tv: NSTextView) -> Bool {
            guard let client = findClient(tv) else { return false }
            let ranges = EditorFind.matches(of: query, in: tv.string as NSString, options: [])
            let values = ranges.map { NSValue(range: $0) }
            guard client.shouldReplaceCharacters(inRanges: values, with: Array(repeating: replacement, count: ranges.count)) else {
                client.didReplaceCharacters()
                return false
            }
            for range in ranges.reversed() { client.replaceCharacters(in: range, with: replacement) }
            client.didReplaceCharacters()
            return true
        }
        do { let b = TextBox("Text"); let tv = makeEditor(b)
             let swash = tv as? SwashNSTextView
             log("find-uses-swash-finder", "", "builtIn=\(tv.usesFindBar) client=\(findClient(tv) != nil) container=\(swash?.textFinder.findBarContainer === tv.enclosingScrollView)",
                 "the find bar is Swash's own NSTextFinder in the editor's scroll view",
                 expect: "builtIn=false client=true container=true") }
        do { let b = TextBox("Some **bold** text and bold again."); let tv = makeEditor(b)
             let replaced = replaceAll("bold**", with: "x", in: tv); pump()
             log("find-skips-hidden-marker", "Some **bold** text and bold again.", "\(replaced) \(b.text)",
                 "a match that takes in a hidden ** isn't replaced", expect: "false Some **bold** text and bold again.") }
        do { let b = TextBox("Some **bold** text and bold again."); let tv = makeEditor(b)
             _ = replaceAll("bold", with: "strong", in: tv); pump(0.3)
             let hidden = (tv.textStorage.map { s in (0..<s.length).filter { EditorFind.isHiddenMarker(at: $0, in: s) }.count }) ?? -1
             log("find-replace-restyles", "Some **bold** text and bold again.", "\(b.text) hidden=\(hidden)",
                 "replacing inside bold keeps it bold: the block restyles and the ** stay hidden",
                 expect: "Some **strong** text and strong again. hidden=4") }
        do { let original = "One cat.\n\n| cat | B |\n|---|---|\n| 1 | 2 |\n\nTwo cat.\n\n![cat](cat.png)\n\nLast cat."
             let b = TextBox(original); let tv = makeEditor(b)
             _ = replaceAll("cat", with: "dog", in: tv); pump(0.3)
             let afterReplace = b.text
             let actionName = tv.undoManager?.undoActionName ?? "-"
             tv.undoManager?.undo(); pump(0.3)
             log("find-replace-all-one-undo", original, "\(afterReplace == "One dog.\n\n| cat | B |\n|---|---|\n| 1 | 2 |\n\nTwo dog.\n\n![cat](cat.png)\n\nLast dog.") \(actionName) \(b.text == original)",
                 "Replace All leaves tables and images alone and one undo puts every match back",
                 expect: "true Replace All true") }
        do { let original = "Intro.\n\n| cat | B |\n|---|---|\n| 1 | 2 |\n\n![cat photo](cat.png)\n\nEnd."; let tv = makeEditor(TextBox(original))
             let counts = tv.textStorage.map { EditorFind.attachmentMatches(of: "cat", in: $0) }
             log("find-counts-attachment-matches", "", "tables=\(counts?.tables ?? -1) images=\(counts?.images ?? -1) visible=\(EditorFind.matches(of: "cat", in: tv.string as NSString).count)",
                 "matches inside the collapsed table and image are counted for the hint",
                 expect: "tables=1 images=2 visible=0") }
        do { let md = "Intro cat.\n\n| cat | B |\n|---|---|\n| 1 | 2 |\n\n![cat photo](cat.png)\n\nLast cat."
             let box = TextBox(md)
             let controller = SwashEditorController()
             let formattedBinding = Binding<String>(get: { box.text }, set: { box.text = $0 })
             let formattedHost = NSHostingView(rootView: SwashTextView(
                 text: formattedBinding, selectedRange: .constant(nil), selectionRect: .constant(nil),
                 isStyled: true, flavor: .github, controller: controller
             ).frame(width: 600, height: 600))
             formattedHost.frame = NSRect(x: 0, y: 0, width: 600, height: 600)
             let formattedWin = NSWindow(contentRect: formattedHost.frame, styleMask: [.titled], backing: .buffered, defer: false)
             formattedWin.contentView = formattedHost
             windows.append(formattedWin)
             formattedHost.layoutSubtreeIfNeeded()
             pump(0.3)

             FindPasteboard.setQuery("cat")
             controller.presentFindInNextEditor(query: "cat", showingReplace: false)

             let sourceBinding = Binding<String>(get: { box.text }, set: { box.text = $0 })
             let sourceHost = NSHostingView(rootView: SwashTextView(
                 text: sourceBinding, selectedRange: .constant(nil), selectionRect: .constant(nil),
                 isStyled: false, flavor: .github, controller: controller
             ).frame(width: 600, height: 600))
             sourceHost.frame = NSRect(x: 0, y: 0, width: 600, height: 600)
             let sourceWin = NSWindow(contentRect: sourceHost.frame, styleMask: [.titled], backing: .buffered, defer: false)
             sourceWin.contentView = sourceHost
             windows.append(sourceWin)
             sourceHost.layoutSubtreeIfNeeded()
             pump(0.4)

             let sourceTV = findTextView(in: sourceHost) as? SwashNSTextView
             let visible = sourceTV?.enclosingScrollView?.isFindBarVisible ?? false
             let matchCount = sourceTV?.textFinder.incrementalMatchRanges.count ?? -1
             let expectedCount = EditorFind.matches(of: "cat", in: md as NSString).count
             let firstMatch = (md as NSString).range(of: "cat")
             let selected = sourceTV?.selectedRange() ?? NSRange(location: NSNotFound, length: 0)
             log("find-show-in-source-match-count", md,
                 "visible=\(visible) count=\(matchCount)/\(expectedCount) selected=\(selected.location),\(selected.length)",
                 "Show in Source opens the Source find bar with the full match count and selects the first match",
                 expect: "visible=true count=\(expectedCount)/\(expectedCount) selected=\(firstMatch.location),\(firstMatch.length)") }
        do { let md = "First cat and second cat."
             let box = TextBox(md)
             let controller = SwashEditorController()
             let binding = Binding<String>(get: { box.text }, set: { box.text = $0 })
             let host = NSHostingView(rootView: SwashTextView(
                 text: binding, selectedRange: .constant(nil), selectionRect: .constant(nil),
                 isStyled: false, flavor: .github, controller: controller
             ).frame(width: 600, height: 600))
             host.frame = NSRect(x: 0, y: 0, width: 600, height: 600)
             let win = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
             win.contentView = host
             windows.append(win)
             host.layoutSubtreeIfNeeded()
             pump(0.3)

             controller.inlineFind.begin(query: "cat")
             controller.inlineFind.next()
             let expectedSelection = (md as NSString).range(of: "cat", options: .backwards)
             controller.inlineFind.showReplace()
             pump(0.4)

             let tv = findTextView(in: host) as? SwashNSTextView
             let visible = tv?.enclosingScrollView?.isFindBarVisible ?? false
             let matchCount = tv?.textFinder.incrementalMatchRanges.count ?? -1
             let selectedAfter = tv?.selectedRange() ?? NSRange(location: NSNotFound, length: 0)
             log("find-inline-handover-match-count", md,
                 "visible=\(visible) count=\(matchCount) keptSelection=\(selectedAfter == expectedSelection)",
                 "handing over from the inline search field to Replace refreshes the count and keeps the selected match",
                 expect: "visible=true count=2 keptSelection=true") }

        // Reading (READING_AND_WRITING_PLAN.md, PR 3): read-only but selectable, copies, ignores
        // typing, and becomes editable without moving when the document enters writing
        for styled in [true, false] {
            let label = styled ? "formatted" : "source"
            let md = "# Title\n\nSome **bold** words to copy.\n\n" + (1...60).map { "Paragraph \($0) of the document." }.joined(separator: "\n\n")
            let b = TextBox(md); let (tv, model, _) = makeReadingEditor(b, styled: styled)
            log("reading-\(label)-read-only", "", "editable=\(tv.isEditable) selectable=\(tv.isSelectable)",
                "a document being read has a read-only, selectable editor", expect: "editable=false selectable=true")

            let words = (tv.string as NSString).range(of: "words to copy")
            tv.setSelectedRange(words)
            NSPasteboard.general.clearContents()
            tv.copy(nil); pump()
            log("reading-\(label)-copies", "", NSPasteboard.general.string(forType: .string) ?? "-",
                "selecting and copying work while reading", expect: "words to copy")

            tv.insertText("typed", replacementRange: tv.selectedRange()); pump()
            log("reading-\(label)-ignores-typing", md, b.text == md ? "unchanged" : b.text,
                "a programmatic insertText doesn't edit a document being read (typed keys enter writing first)", expect: "unchanged")

            if let clip = tv.enclosingScrollView?.contentView {
                tv.layoutManager?.ensureLayout(for: tv.textContainer!)
                clip.scroll(to: NSPoint(x: 0, y: 400))
                tv.enclosingScrollView?.reflectScrolledClipView(clip)
            }
            tv.setSelectedRange(words); pump()
            let origin = tv.enclosingScrollView?.contentView.bounds.origin.y ?? -1
            let entered = model.enterWriting(.caret)
            let originAfter = tv.enclosingScrollView?.contentView.bounds.origin.y ?? -2
            log("reading-\(label)-enters-writing", "", "entered=\(entered) editable=\(tv.isEditable) selection=\(tv.selectedRange() == words) scrolled=\(origin > 100) moved=\(abs(originAfter - origin) > 0.5)",
                "entering writing makes the editor editable at once, keeping the selection and scroll position",
                expect: "entered=true editable=true selection=true scrolled=true moved=false")
            tv.insertText("!", replacementRange: NSRange(location: NSMaxRange(words), length: 0)); pump()
            log("reading-\(label)-writes-after-entering", "", b.text.contains("words to copy!") ? "edited" : b.text,
                "typing edits once the document is being written", expect: "edited")
        }
        do { let md = "Before\n\n| A | B |\n|---|---|\n| 1 | 2 |\n\nAfter"
             let b = TextBox(md); let (tv, model, _) = makeReadingEditor(b)
             pump(0.3)
             var cell: TableAttachmentCell?
             tv.textStorage?.enumerateAttribute(.attachment, in: NSRange(location: 0, length: tv.textStorage?.length ?? 0)) { value, _, _ in
                 if let table = value as? TableTextAttachment { cell = table.cell }
             }
             let afterIndex = (tv.string as NSString).range(of: "After").location
             func afterY() -> CGFloat {
                 guard let lm = tv.layoutManager, afterIndex != NSNotFound else { return -1 }
                 return lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: afterIndex), effectiveRange: nil).minY
             }
             let readingY = afterY()
             let readingEditable = cell?.isTableEditable ?? true
             let readingRoot = cell?.hostingView?.rootView.isEditable ?? true
             model.enterWriting(.tableCell); pump(0.3)
             tv.layoutManager?.ensureLayout(for: tv.textContainer!)
             log("reading-table-read-only-same-size", "",
                 "reading=\(readingEditable)/\(readingRoot) writing=\(cell?.isTableEditable ?? false)/\(cell?.hostingView?.rootView.isEditable ?? false) moved=\(abs(afterY() - readingY) > 0.5)",
                 "tables are read-only while reading and keep their size when writing starts",
                 expect: "reading=false/false writing=true/true moved=false") }

        // Reading to writing on the Mac (READING_AND_WRITING_PLAN.md section 1.2, PR 4)
        /// A click at `index`'s glyph (view coordinates), with the mouse-dragged and mouse-up events
        /// AppKit's tracking loop waits for queued first.
        func click(_ tv: NSTextView, at index: Int, dragTo dragIndex: Int? = nil, clickCount: Int = 1) -> NSPoint {
            guard let lm = tv.layoutManager, let tc = tv.textContainer else { return .zero }
            lm.ensureLayout(for: tc)
            func point(_ i: Int) -> NSPoint {
                let rect = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: NSRange(location: i, length: 1), actualCharacterRange: nil), in: tc)
                return NSPoint(x: rect.minX + rect.width * 0.3 + tv.textContainerOrigin.x, y: rect.midY + tv.textContainerOrigin.y)
            }
            let start = point(index)
            let end = dragIndex.map(point) ?? start
            let windowNumber = tv.window?.windowNumber ?? 0
            func event(_ type: NSEvent.EventType, _ p: NSPoint) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: tv.convert(p, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: windowNumber, context: nil, eventNumber: 0, clickCount: clickCount, pressure: type == .leftMouseUp ? 0 : 1)!
            }
            if dragIndex != nil {
                let mid = NSPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
                NSApp.postEvent(event(.leftMouseDragged, mid), atStart: false)
                NSApp.postEvent(event(.leftMouseDragged, end), atStart: false)
            }
            NSApp.postEvent(event(.leftMouseUp, end), atStart: false)
            tv.mouseDown(with: event(.leftMouseDown, start))
            pump()
            return start
        }
        func key(_ tv: NSTextView, _ characters: String, keyCode: UInt16, flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: tv.window!.windowNumber,
                             context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)!
        }
        func pasteEnabled(_ tv: NSTextView) -> Bool {
            let item = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
            return tv.validateUserInterfaceItem(item)
        }
        /// ⌘B the way `ContentView.handleFormatCommand` takes it: enter writing (focused, keeping
        /// the selection), then edit the live selection.
        let boldLikeContentView: (SwashEditorController, FormatCommand) -> Void = { controller, command in
            guard command == .bold, controller.enterWriting(.command, focus: true),
                  let selection = controller.currentRawSelection, let raw = controller.currentRawText else { return }
            let ns = raw as NSString
            let wrapped = ns.replacingCharacters(in: selection, with: "**" + ns.substring(with: selection) + "**")
            controller.apply(newText: wrapped, selection: NSRange(location: selection.location + 2, length: selection.length), actionName: "Bold")
        }
        let triggerText = "# Title\n\nSome plain words to read.\n\n- [ ] a task\n\n" + (1...60).map { "Paragraph \($0) of the document." }.joined(separator: "\n\n")

        do { let b = TextBox(triggerText); let (tv, model, _) = makeReadingEditor(b)
             let index = (tv.string as NSString).range(of: "words").location + 2
             let point = click(tv, at: index)
             let expected = tv.characterIndexForInsertion(at: point)
             log("reading-click-enters-writing", "", "writing=\(model.isWriting) editable=\(tv.isEditable) caret=\(tv.selectedRange() == NSRange(location: expected, length: 0)) near=\(abs(expected - index) <= 1) first=\(tv.window?.firstResponder === tv)",
                 "a plain click while reading enters writing with the caret at the click",
                 expect: "writing=true editable=true caret=true near=true first=true") }
        do { let b = TextBox(triggerText); let (tv, model, _) = makeReadingEditor(b)
             let ns = tv.string as NSString
             _ = click(tv, at: ns.range(of: "plain").location, dragTo: ns.range(of: "read.").location)
             log("reading-drag-selects", "", "writing=\(model.isWriting) editable=\(tv.isEditable) selected=\(tv.selectedRange().length > 0)",
                 "dragging selects and stays in reading", expect: "writing=false editable=false selected=true")
             _ = click(tv, at: ns.range(of: "words").location + 1, clickCount: 2)
             log("reading-double-click-selects", "", "writing=\(model.isWriting) selected=\((ns.substring(with: tv.selectedRange())))",
                 "a double click selects a word and stays in reading", expect: "writing=false selected=words") }
        do { let b = TextBox(triggerText); let (tv, model, _) = makeReadingEditor(b)
             let ns = tv.string as NSString
             NSPasteboard.general.clearContents(); NSPasteboard.general.setString("pasted", forType: .string)
             let enabled = pasteEnabled(tv)
             tv.setSelectedRange(ns.range(of: "words"))
             tv.paste(nil); pump(0.3)
             log("reading-paste-enters-writing", "", "enabled=\(enabled) writing=\(model.isWriting) text=\(b.text.contains("Some plain pasted to read."))",
                 "⌘V while reading is enabled, enters writing and pastes over the selection",
                 expect: "enabled=true writing=true text=true") }
        do { let b = TextBox(triggerText); let (tv, model, controller) = makeReadingEditor(b, onFormatCommand: boldLikeContentView)
             let ns = tv.string as NSString
             tv.setSelectedRange(ns.range(of: "words"))
             let handled = tv.performKeyEquivalent(with: key(tv, "b", keyCode: 11, flags: .command)); pump(0.3)
             let selected = controller.currentRawSelection.map { (b.text as NSString).substring(with: $0) } ?? "-"
             log("reading-format-command-enters-writing", "", "handled=\(handled) writing=\(model.isWriting) bold=\(b.text.contains("Some plain **words** to read.")) selection=\(selected)",
                 "a Format command while reading enters writing, formats the selection and keeps it",
                 expect: "handled=true writing=true bold=true selection=words") }
        do { let b = TextBox(triggerText); let (tv, model, _) = makeReadingEditor(b)
             let ns = tv.string as NSString
             tv.setSelectedRange(NSRange(location: ns.range(of: "words").location, length: 0))
             for (chars, code) in [("\u{F703}", UInt16(124)), ("\u{F701}", 125), ("\u{F72D}", 121), ("\u{F729}", 115)] { tv.keyDown(with: key(tv, chars, keyCode: code)) }
             tv.keyDown(with: key(tv, "c", keyCode: 8, flags: .command)); pump()
             let afterMoves = model.isWriting
             tv.keyDown(with: key(tv, "x", keyCode: 7)); pump(0.3)
             log("reading-keys", "", "moves=\(afterMoves) typed=\(model.isWriting) text=\(b.text == triggerText ? "unchanged" : "edited")",
                 "arrows, Page Down, Home and ⌘-shortcuts stay in reading; a printable key enters writing and types",
                 expect: "moves=false typed=true text=edited") }
        for (label, chars, code) in [("return", "\r", UInt16(36)), ("tab", "\t", 48), ("delete", "\u{7F}", 51)] {
            let b = TextBox("Alpha beta"); let (tv, model, _) = makeReadingEditor(b, styled: false)
            tv.setSelectedRange(NSRange(location: 5, length: 0))
            tv.keyDown(with: key(tv, chars, keyCode: code)); pump()
            log("reading-key-\(label)-enters-writing", "", "writing=\(model.isWriting) edited=\(b.text != "Alpha beta")",
                "\(label) while reading enters writing and edits", expect: "writing=true edited=true")
        }
        do { let b = TextBox(triggerText); let (tv, model, _) = makeReadingEditor(b, styled: false)
             tv.setSelectedRange(NSRange(location: 0, length: 0))
             tv.layoutManager?.ensureLayout(for: tv.textContainer!)
             if let clip = tv.enclosingScrollView?.contentView { clip.scroll(to: NSPoint(x: 0, y: 600)); tv.enclosingScrollView?.reflectScrolledClipView(clip) }
             pump()
             let origin = tv.enclosingScrollView?.contentView.bounds.origin.y ?? -1
             tv.keyDown(with: key(tv, "Z", keyCode: 6)); pump(0.3)
             let caret = tv.selectedRange().location
             let lineStart = (tv.string as NSString).lineRange(for: NSRange(location: max(0, caret - 1), length: 0)).location
             let moved = abs((tv.enclosingScrollView?.contentView.bounds.origin.y ?? -2) - origin) > 0.5
             log("reading-key-after-scrolling", "", "writing=\(model.isWriting) atTop=\(b.text.hasPrefix("Z")) lineStart=\(lineStart == caret - 1) moved=\(moved)",
                 "a key after only scrolling types at the start of the first fully visible line, without scrolling",
                 expect: "writing=true atTop=false lineStart=true moved=false") }
        do { let b = TextBox(triggerText); let (tv, model, _) = makeReadingEditor(b)
             let ns = tv.string as NSString
             let client = findClient(tv)
             let replaceOffered = client?.isEditable ?? false
             tv.setSelectedRange(ns.range(of: "words"))
             tv.scrollRangeToVisible(ns.range(of: "Paragraph 30")); pump()
             let found = EditorFind.matches(of: "Paragraph", in: ns, options: []).count
             log("reading-find-stays-reading", "", "writing=\(model.isWriting) found=\(found > 0) replaceOffered=\(replaceOffered)",
                 "finding and scrolling to matches stays in reading; the find bar still offers Replace",
                 expect: "writing=false found=true replaceOffered=true")
             let replaced = replaceAll("plain", with: "simple", in: tv); pump(0.3)
             log("reading-replace-enters-writing", "", "replaced=\(replaced) writing=\(model.isWriting) text=\(b.text.contains("Some simple words"))",
                 "Replace while reading enters writing first", expect: "replaced=true writing=true text=true") }
        do { let b = TextBox(triggerText); let (tv, model, controller) = makeReadingEditor(b)
             let words = (b.text as NSString).range(of: "words")
             tv.setSelectedRange((tv.string as NSString).range(of: "words"))
             clickCheckbox(tv, line: 0); pump()
             log("reading-checkbox-enters-writing", "", "writing=\(model.isWriting) ticked=\(b.text.contains("- [x] a task")) selection=\(controller.currentRawSelection == words)",
                 "ticking a task box while reading enters writing and leaves the selection",
                 expect: "writing=true ticked=true selection=true") }
        do { let md = "Before\n\n| A | B |\n|---|---|\n| 1 | 2 |\n\nAfter"
             let b = TextBox(md); let (tv, model, _) = makeReadingEditor(b); pump(0.3)
             var cell: TableAttachmentCell?
             tv.textStorage?.enumerateAttribute(.attachment, in: NSRange(location: 0, length: tv.textStorage?.length ?? 0)) { value, _, _ in
                 if let table = value as? TableTextAttachment { cell = table.cell } }
             let allowed = cell?.hostingView?.rootView.onRequestEditing?() ?? false
             log("reading-table-cell-enters-writing", "", "allowed=\(allowed) writing=\(model.isWriting) table=\(cell?.isTableEditable ?? false)",
                 "starting to edit a table cell while reading enters writing and makes the table editable",
                 expect: "allowed=true writing=true table=true") }
        do { let b = TextBox(triggerText); let (tv, model, controller) = makeReadingEditor(b)
             let other = NSTextField(); tv.window?.contentView?.addSubview(other); tv.window?.makeFirstResponder(other)
             let edited = controller.applyAgentEdit(newText: triggerText.replacingOccurrences(of: "plain", with: "agent"), actionName: "Agent Edit"); pump(0.3)
             log("reading-agent-edit-enters-writing", "", "edited=\(edited) writing=\(model.isWriting) text=\(b.text.contains("Some agent words")) focused=\(tv.window?.firstResponder === tv)",
                 "an agent's edit enters writing without focusing the editor",
                 expect: "edited=true writing=true text=true focused=false") }
        // PR 9: reading shows no spelling or grammar underlines; entering writing turns checking back on
        do { let md = "Thiss sentense has sevral mispelled wurds in it."
             // With the partner on and Suggestions on, its marks stand in for the system's (#315)
             let savedMode = UserDefaults.standard.object(forKey: WritingPartnerDefaults.mode)
             UserDefaults.standard.set(WritingPartnerMode.off.rawValue, forKey: WritingPartnerDefaults.mode)
             defer {
                 if let savedMode { UserDefaults.standard.set(savedMode, forKey: WritingPartnerDefaults.mode) }
                 else { UserDefaults.standard.removeObject(forKey: WritingPartnerDefaults.mode) }
             }
             let b = TextBox(md); let (tv, model, _) = makeReadingEditor(b); pump(0.5)
             func marked() -> Bool {
                 guard let lm = tv.layoutManager else { return false }
                 var found = false
                 let ns = tv.string as NSString
                 for word in ["Thiss", "sentense", "sevral", "mispelled", "wurds"] {
                     let r = ns.range(of: word)
                     guard r.location != NSNotFound else { continue }
                     if let state = lm.temporaryAttribute(.spellingState, atCharacterIndex: r.location, effectiveRange: nil) as? Int, state != 0 { found = true }
                 }
                 return found
             }
             let toggle = NSMenuItem(title: "Check Spelling While Typing", action: #selector(NSTextView.toggleContinuousSpellChecking(_:)), keyEquivalent: "")
             log("reading-spelling-off", "", "spelling=\(tv.isContinuousSpellCheckingEnabled) grammar=\(tv.isGrammarCheckingEnabled) marked=\(marked()) toggle=\((tv as? NSUserInterfaceValidations)?.validateUserInterfaceItem(toggle) ?? true)",
                 "while reading, the system's spelling and grammar checking is off, nothing is underlined and the menu toggle is disabled",
                 expect: "spelling=false grammar=false marked=false toggle=false")
             model.enterWriting(.caret); pump(0.5)
             log("reading-spelling-back-on-writing", "", "spelling=\(tv.isContinuousSpellCheckingEnabled) toggle=\((tv as? NSUserInterfaceValidations)?.validateUserInterfaceItem(toggle) ?? false)",
                 "entering writing turns the system's spelling checking back on as it was (grammar keeps the person's choice)",
                 expect: "spelling=true toggle=true") }
        // PR 9: an agent's edit enters writing but isn't the person's first edit, so the writing
        // partner's introduction waits for their own typing
        do { let defaults = UserDefaults.standard
             let saved = (defaults.object(forKey: WritingPartnerDefaults.introShown), defaults.object(forKey: WritingPartnerDefaults.mode))
             WritingPartnerDefaults.setIntroShown(false, defaults)
             defaults.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)
             let b = TextBox(triggerText); let (tv, model, controller) = makeReadingEditor(b); pump(0.3)
             let coordinator = tv.delegate as! SwashTextView.Coordinator
             controller.applyAgentEdit(newText: triggerText.replacingOccurrences(of: "plain words", with: "agent words"), actionName: "Agent Edit"); pump(0.3)
             let afterAgent = coordinator.writingPartner.hasActiveIntroduction
             tv.window?.makeFirstResponder(tv); caretAfter("Paragraph 1 of the document.", in: tv)
             tv.insertText(" so", replacementRange: tv.selectedRange()); pump(0.3)
             log("reading-agent-edit-no-introduction", "", "writing=\(model.isWriting) afterAgent=\(afterAgent) afterTyping=\(coordinator.writingPartner.hasActiveIntroduction)",
                 "an agent's edit isn't the person's first edit: the partner introduces itself on their own typing",
                 expect: "writing=true afterAgent=false afterTyping=true")
             _ = coordinator.writingPartner.dismissIntroduction()
             if let v = saved.0 { defaults.set(v, forKey: WritingPartnerDefaults.introShown) } else { defaults.removeObject(forKey: WritingPartnerDefaults.introShown) }
             if let v = saved.1 { defaults.set(v, forKey: WritingPartnerDefaults.mode) } else { defaults.removeObject(forKey: WritingPartnerDefaults.mode) } }
        do { let b = TextBox(triggerText); let (tv, model, _) = makeReadingEditor(b, canWrite: false, onFormatCommand: boldLikeContentView)
             let ns = tv.string as NSString
             _ = click(tv, at: ns.range(of: "words").location + 2)
             tv.keyDown(with: key(tv, "x", keyCode: 7))
             NSPasteboard.general.clearContents(); NSPasteboard.general.setString("pasted", forType: .string)
             let enabled = pasteEnabled(tv)
             tv.paste(nil)
             tv.setSelectedRange(ns.range(of: "words"))
             _ = tv.performKeyEquivalent(with: key(tv, "b", keyCode: 11, flags: .command))
             let replaced = replaceAll("plain", with: "simple", in: tv)
             clickCheckbox(tv, line: 0)
             let offered = findClient(tv)?.isEditable ?? true
             pump(0.3)
             log("read-only-ignores-triggers", "", "writing=\(model.isWriting) editable=\(tv.isEditable) paste=\(enabled) replace=\(replaced)/\(offered) text=\(b.text == triggerText ? "unchanged" : b.text)",
                 "a read-only document ignores clicks, keys, paste, Format commands, Replace and checkboxes",
                 expect: "writing=false editable=false paste=false replace=false/false text=unchanged") }

        // ReadingWritingSwitchTests (READING_AND_WRITING_PLAN.md section 3, PR 6): entering writing
        // with a click, scrolled to the middle of a long document with Focus and Typewriter on,
        // doesn't move the text. Typewriter's half-screen inset is matched by the scroll origin in
        // the same pass, the caret isn't centred on entry, and Focus dimming fades in.
        do {
            let b = TextBox((1...120).map { "Paragraph \($0) of a long document, with enough words to wrap onto a second line in a narrow window." }.joined(separator: "\n\n"))
            let (tv, model, _) = makeSwitchEditor(b)
            let clip = tv.enclosingScrollView!.contentView
            tv.layoutManager!.ensureLayout(for: tv.textContainer!)
            clip.scroll(to: NSPoint(x: 0, y: 3000)); tv.enclosingScrollView!.reflectScrolledClipView(clip); pump(0.3)
            /// The lines on screen: first character and frame in the clip view's visible coordinates.
            func visibleLines() -> [Int: NSRect] {
                let lm = tv.layoutManager!, origin = tv.textContainerOrigin
                let visible = clip.bounds.offsetBy(dx: -origin.x, dy: -origin.y)
                var lines: [Int: NSRect] = [:]
                lm.enumerateLineFragments(forGlyphRange: lm.glyphRange(forBoundingRect: visible, in: tv.textContainer!)) { rect, _, _, glyphs, _ in
                    lines[lm.characterIndexForGlyph(at: glyphs.location)] = rect.offsetBy(dx: origin.x - clip.bounds.minX, dy: origin.y - clip.bounds.minY)
                }
                return lines
            }
            let before = visibleLines()
            let textTopBefore = clip.bounds.minY - tv.textContainerOrigin.y
            // A line in the lower part of the view, which centring would have moved up
            let ns = tv.string as NSString
            let lowLine = before.filter { $0.value.minY > clip.bounds.height * 0.7 && $0.value.maxY < clip.bounds.height - 10 }.keys.min() ?? before.keys.max()!
            _ = click(tv, at: min(lowLine + 5, ns.length - 1))
            pump(0.5)
            let after = visibleLines()
            let textTopAfter = clip.bounds.minY - tv.textContainerOrigin.y
            let common = Set(before.keys).intersection(after.keys)
            let worst = common.map { k in max(abs(before[k]!.minY - after[k]!.minY), abs(before[k]!.minX - after[k]!.minX), abs(before[k]!.height - after[k]!.height)) }.max() ?? .infinity
            let inset = tv.textContainerInset.height
            var dimmed = false
            if let lm = tv.layoutManager { dimmed = lm.temporaryAttribute(.foregroundColor, atCharacterIndex: 0, effectiveRange: nil) != nil }
            log("reading-writing-switch-no-jump", "",
                "writing=\(model.isWriting) typewriter=\(inset > 100) dimmed=\(dimmed) offset=\(abs(textTopAfter - textTopBefore) <= 0.5) lines=\(common.count == before.count && worst <= 0.5)",
                "text offset \(textTopBefore) → \(textTopAfter); \(common.count)/\(before.count) lines kept, worst move \(worst) pt",
                expect: "writing=true typewriter=true dimmed=true offset=true lines=true")
            // Centring starts with the first caret move after entering, scrolling to the caret
            tv.moveDown(nil); pump(0.6)
            let lm = tv.layoutManager!
            let caretLine = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: tv.selectedRange().location), effectiveRange: nil)
            let caretMid = caretLine.midY + tv.textContainerOrigin.y - clip.bounds.minY
            log("reading-writing-switch-centres-after-move", "", "centred=\(abs(caretMid - clip.bounds.height / 2) <= caretLine.height)",
                "caret line at \(caretMid) of \(clip.bounds.height)", expect: "centred=true")
        }

        // Typed text goes in at its styled size: typing attributes follow each restyle, and a hidden
        // marker gives the font it had (a heading's), not the body font
        do {
            func fontSize(_ tv: NSTextView, _ i: Int) -> CGFloat { (tv.textStorage!.attribute(.font, at: i, effectiveRange: nil) as? NSFont)?.pointSize ?? 0 }
            for (id, text, expected) in [("empty-heading", "## ", "20"), ("heading", "# Title", "24"), ("paragraph", "Some text", "14"),
                                         ("after-bold", "Plain **bold**", "14 regular"), ("after-code-span", "Plain `code`", "14 regular")] {
                let b = TextBox(text); let tv = makeEditor(b)
                tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0)); pump()
                var sizes: [String] = []
                for ch in "abc" {
                    tv.insertText(String(ch), replacementRange: tv.selectedRange())
                    let at = tv.selectedRange().location - 1
                    let typed = fontSize(tv, at)
                    pump(0.05)
                    let font = tv.textStorage!.attribute(.font, at: at, effectiveRange: nil) as! NSFont
                    let styled = font.pointSize
                    let regular = !font.fontDescriptor.symbolicTraits.contains(.bold) && !font.fontDescriptor.symbolicTraits.contains(.monoSpace)
                    sizes.append(typed == styled ? "\(Int(styled))\(expected.hasSuffix("regular") ? (regular ? " regular" : " styled") : "")" : "\(Int(typed))→\(Int(styled))")
                }
                log("typing-keeps-styled-size-\(id)", text, Set(sizes).sorted().joined(separator: ","), "typed→styled size of each character", expect: expected)
            }
            // Return at the end of a heading: the new line is body text from its first character
            let b = TextBox("## Heading"); let tv = makeEditor(b)
            tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0)); pump()
            tv.doCommand(by: #selector(NSResponder.insertNewline(_:))); pump()
            tv.insertText("x", replacementRange: tv.selectedRange())
            let at = tv.selectedRange().location - 1
            let typed = fontSize(tv, at); pump()
            log("typing-after-heading-return", "## Heading", "\(Int(typed))→\(Int(fontSize(tv, at)))", expect: "14→14")
        }

        // Code block text follows the appearance at draw time, whatever appearance was current when it
        // was styled: frozen to the light appearance it was black in dark mode
        do {
            func resolved(_ color: NSColor?, _ name: NSAppearance.Name) -> String {
                var white: CGFloat = -1
                NSAppearance(named: name)!.performAsCurrentDrawingAppearance { white = color?.usingColorSpace(.genericGray)?.whiteComponent ?? -1 }
                return white > 0.5 ? "light" : "dark"
            }
            for styledUnder in [NSAppearance.Name.aqua, .darkAqua] {
                let saved = NSAppearance.current
                NSAppearance.current = NSAppearance(named: styledUnder)
                let b = TextBox("Intro\n\n```\nplain text\n```\n\n```\n```"); let tv = makeEditor(b)
                NSAppearance.current = saved
                let at = (tv.string as NSString).range(of: "plain").location
                let color = tv.textStorage!.attribute(.foregroundColor, at: at, effectiveRange: nil) as? NSColor
                // Typing in an empty block
                let empty = (tv.string as NSString).range(of: "```\n```").location + 4
                tv.setSelectedRange(NSRange(location: empty, length: 0)); pump()
                tv.insertText("z", replacementRange: tv.selectedRange())
                let z = tv.selectedRange().location - 1
                let typed = tv.textStorage!.attribute(.foregroundColor, at: z, effectiveRange: nil) as? NSColor
                pump()
                let restyled = tv.textStorage!.attribute(.foregroundColor, at: z, effectiveRange: nil) as? NSColor
                log("code-block-typed-text-follows-appearance-\(styledUnder == .aqua ? "styled-light" : "styled-dark")", "",
                    "light:\(resolved(restyled, .aqua)) dark:\(resolved(restyled, .darkAqua)) typing-dark:\(resolved(tv.typingAttributes[.foregroundColor] as? NSColor, .darkAqua))",
                    expect: "light:dark dark:light typing-dark:light")
                log("code-block-text-follows-appearance-\(styledUnder == .aqua ? "styled-light" : "styled-dark")", "",
                    "light:\(resolved(color, .aqua)) dark:\(resolved(color, .darkAqua)) typed-light:\(resolved(typed, .aqua)) typed-dark:\(resolved(typed, .darkAqua))",
                    "text colour resolved in each appearance (light = light-coloured text)",
                    expect: "light:dark dark:light typed-light:dark typed-dark:light")
            }
            log("preview-code-block-text", "", "light:\(resolved(CodeBlockView.plainTextColor(dark: false), .darkAqua)) dark:\(resolved(CodeBlockView.plainTextColor(dark: true), .aqua))",
                "Preview colour for each scheme, resolved under the other appearance", expect: "light:dark dark:light")
        }

        // SWA-82: Partner style settings section should not render the redundant treatment description footer
        do {
            let sectionHost = NSHostingView(rootView: Form { WritingPartnerStyleSection(level: .copyedit) }
                .formStyle(.grouped)
                .frame(width: 480))
            sectionHost.layoutSubtreeIfNeeded()
            let sectionHeight = sectionHost.fittingSize.height

            let referenceHost = NSHostingView(rootView: Form {
                Section {
                    Picker("Partner style", selection: .constant(WritingPartnerDefaults.defaultStyle)) {
                        Text("Default").tag(WritingPartnerDefaults.defaultStyle)
                    }
                    Color.clear.frame(height: 64)
                }
            }
            .formStyle(.grouped)
            .frame(width: 480))
            referenceHost.layoutSubtreeIfNeeded()
            let referenceHeight = referenceHost.fittingSize.height

            let hasExtraFooterHeight = sectionHeight > referenceHeight + 8
            log("partner-style-no-redundant-footer", "", "extraFooter=\(hasExtraFooterHeight)",
                "Partner style section height (\(Int(sectionHeight))pt) matches footerless reference (\(Int(referenceHeight))pt)",
                expect: "extraFooter=false")
        }

        // Typing shortcuts and bare block markers (Formatted)
        func typeEach(_ s: String, into tv: NSTextView) {
            for ch in s { tv.insertText(String(ch), replacementRange: tv.selectedRange()); pump(0.05) }
            pump()
        }
        /// Characters drawn tiny (hidden), and characters carrying a drawn list marker
        func hiddenAndMarked(_ tv: NSTextView) -> String {
            guard let storage = tv.textStorage else { return "" }
            var hidden = 0, marked = 0
            for i in 0..<storage.length {
                if let font = storage.attribute(.font, at: i, effectiveRange: nil) as? NSFont, font.pointSize < 1 { hidden += 1 }
                if storage.attribute(.listMarker, at: i, effectiveRange: nil) != nil { marked += 1 }
            }
            return "hidden=\(hidden) marked=\(marked)"
        }
        let bodySize: CGFloat = {
            let tv = makeEditor(TextBox("plain")); pump()
            return (tv.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize ?? 0
        }()
        for typed in ["#", "##", ">", "-", "*", "+", "1.", "Foo\n-", "Foo\n=", "> -", "#item"] {
            let b = TextBox(""); let tv = makeEditor(b)
            typeEach(typed, into: tv)
            let size = (tv.textStorage?.attribute(.font, at: (tv.string as NSString).length - 1, effectiveRange: nil) as? NSFont)?.pointSize ?? 0
            let state = hiddenAndMarked(tv) + (size == bodySize ? "" : " size=\(size)")
            // `> -`: the quote's `> ` is hidden (it has its space), the `-` is not
            log("bare-marker-stays-literal \(typed.debugDescription)", typed, b.text + " | " + state,
                expect: typed + " | " + (typed == "> -" ? "hidden=2 marked=0" : "hidden=0 marked=0"))
        }
        for typed in ["# ", "- ", "> "] {
            let b = TextBox(""); let tv = makeEditor(b)
            typeEach(typed + "x", into: tv)
            log("marker-with-space-hides \(typed.debugDescription)", typed, hiddenAndMarked(tv),
                expect: typed == "- " ? "hidden=2 marked=2" : "hidden=2 marked=0")
        }
        for (typed, expected) in [("-[] task", "- [ ] task"), ("-[x] done", "- [x] done"), ("[] task", "- [ ] task"),
                                  ("* [] a", "* [] a"), ("*[X] b", "* [x] b"), ("> -[] q", "> - [ ] q"), ("  -[] n", "  - [ ] n"),
                                  ("9 -[] b", "9 -[] b")] {
            let b = TextBox(""); let tv = makeEditor(b)
            typeEach(typed, into: tv)
            log("task-box-as-typed \(typed.debugDescription)", typed, b.text, expect: expected)
        }
        do { let md = "```\n\n```"; let b = TextBox(md); let tv = makeEditor(b)
             tv.setSelectedRange(NSRange(location: 4, length: 0)); pump()
             typeEach("-[] code", into: tv)
             log("task-box-not-in-code", md, b.text, expect: "```\n-[] code\n```") }
        do { let md = "### Surfaces\n\n- [ ]\nnext"
             let b = TextBox(md); let tv = makeEditor(b); pump()
             let lineStart = (md as NSString).range(of: "- [ ]").location
             let newline = lineStart + 5
             let newlineHidden = (tv.textStorage?.attribute(.font, at: newline, effectiveRange: nil) as? NSFont).map { $0.pointSize < 1 } ?? true
             tv.setSelectedRange(NSRange(location: lineStart, length: 0)); pump()
             let snapped = tv.selectedRange().location
             // A click to the right of the empty task's checkbox lands on its line, not the next one
             tv.setSelectedRange(NSRange(location: 0, length: 0)); pump()
             var clicked = -1
             if let lm = tv.layoutManager, let tc = tv.textContainer {
                 lm.ensureLayout(for: tc)
                 let rect = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: newline), effectiveRange: nil)
                 let p = NSPoint(x: 300 + tv.textContainerOrigin.x, y: rect.midY + tv.textContainerOrigin.y)
                 func event(_ type: NSEvent.EventType) -> NSEvent {
                     NSEvent.mouseEvent(with: type, location: tv.convert(p, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: tv.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
                 }
                 NSApp.postEvent(event(.leftMouseUp), atStart: false)
                 tv.mouseDown(with: event(.leftMouseDown)); pump()
                 clicked = tv.selectedRange().location
             }
             typeEach("item", into: tv)
             log("caret-rests-on-empty-task", md, "newlineHidden=\(newlineHidden) snapped=\(snapped) clicked=\(clicked) | " + b.text,
                 expect: "newlineHidden=false snapped=\(newline) clicked=\(newline) | ### Surfaces\n\n- [ ] item\nnext") }
        for (typed, expected, caretLine) in [("```", "```\n\n```", 1), ("> ```", "> ```\n> \n> ```", 1), ("- ```", "- ```\n  \n  ```", 1),
                                             ("1. ```", "1. ```\n   \n   ```", 1), ("9 ```", "9 ```", 0)] {
            let b = TextBox(""); let tv = makeEditor(b)
            typeEach(typed, into: tv)
            let raw = b.text as NSString
            typeEach("x", into: tv)
            // The caret is on the empty middle line: what's typed next goes there
            let lines = b.text.components(separatedBy: "\n")
            log("fence-closes-as-typed \(typed.debugDescription)", typed, (raw as String) + " | x on line \(lines.firstIndex(where: { $0.hasSuffix("x") }) ?? -1)",
                expect: expected + " | x on line \(caretLine)")
        }
        do { let md = "```\ncode\n"; let b = TextBox(md); let tv = makeEditor(b)
             tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0)); pump()
             typeEach("```", into: tv)
             log("fence-inside-code-closes-it", md, b.text, expect: "```\ncode\n```") }
        do { let md = "\nafter"; let b = TextBox(md); let tv = makeEditor(b)
             tv.setSelectedRange(NSRange(location: 0, length: 0)); pump()
             typeEach("```", into: tv)
             log("fence-before-text-closes", md, b.text, expect: "```\n\n```\nafter") }
        do { let b = TextBox(""); let tv = makeEditor(b, styled: false)
             typeEach("```", into: tv); typeEach("-[] a", into: tv)
             log("shortcuts-off-in-source-mode", "", b.text, expect: "```-[] a") }

        try? out.write(toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8)
        print(out)
        print(failures.isEmpty ? "INTERACTION: all expectations passed" : "INTERACTION FAILURES:\n" + failures.joined(separator: "\n"))
        exit(failures.isEmpty ? 0 : 1)
    }
}
