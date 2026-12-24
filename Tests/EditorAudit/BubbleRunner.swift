import Foundation
import SwiftUI
import AppKit

// Hosts the real ContentView (Edit Text mode is the default .preview ViewMode),
// drives selection on the NSTextView, then invokes the bubble menu's own action closures
// (captured via TestHooks injected by run_audit.sh) and records the resulting markdown.
// SwiftUI does not populate its accessibility tree in-process, and System Events UI
// scripting needs assistive access, so this is the reliable way to exercise the menu.

final class DocBox: ObservableObject { @Published var doc: SwashDocument; init(_ d: SwashDocument) { doc = d } }
struct Root: View {
    @ObservedObject var box: DocBox
    var body: some View { ContentView(document: $box.doc) }
}

func pump(_ s: Double = 0.2) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
func findTextView(in v: NSView) -> NSTextView? {
    if let tv = v as? NSTextView, tv.isEditable, tv.enclosingScrollView?.frame.width ?? 0 > 300 { return tv }
    for s in v.subviews { if let f = findTextView(in: s) { return f } }
    return nil
}

/// What happened to a case's selection, for the failure message: a press that leaves the text alone
/// is either a menu of another document or a selection that went away, and the menu's state (drawn
/// earlier) looks right in both.
final class SelectionTrace {
    private var lines: [String] = []
    private var observers: [NSObjectProtocol] = []
    private let start = Date()
    init(_ textView: NSTextView) {
        let center = NotificationCenter.default
        // Both are posted synchronously, so the stack is that of whatever changed the selection
        observers.append(center.addObserver(forName: NSTextView.didChangeSelectionNotification, object: textView, queue: nil) { [weak self, weak textView] _ in
            MainActor.assumeIsolated {
                guard let self, let textView else { return }
                self.note("selection \(textView.selectedRange())", stack: true)
            }
        })
        observers.append(center.addObserver(forName: .cellSelectionDidChange, object: nil, queue: nil) { [weak self] notification in
            let isCell = notification.userInfo?.isEmpty == false
            MainActor.assumeIsolated {
                self?.note("table cell selection posted (\(isCell ? "a cell" : "none"))", stack: true)
            }
        })
    }
    func note(_ text: String, stack: Bool = false) {
        var line = String(format: "    +%.3fs ", Date().timeIntervalSince(start)) + text
        if stack {
            // This program's own frames, without the trace's
            let program = ProcessInfo.processInfo.processName
            let frames = Thread.callStackSymbols.compactMap { symbol -> String? in
                let parts = symbol.split(separator: " ", omittingEmptySubsequences: true)
                guard parts.count > 3, parts[1] == program, !parts[3].contains("SelectionTrace"),
                      !parts[3].contains("assumeIsolated"), !parts[3].hasSuffix("TR") else { return nil }
                return String(parts[3])
            }
            line += " from " + frames.prefix(6).joined(separator: " < ")
        }
        lines.append(line)
    }
    func stop() -> String {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        return lines.joined(separator: "\n")
    }
}

/// The hooks' document, and the editor's selection and focus, at one moment.
func pressState(of tv: NSTextView, in win: NSWindow) -> String {
    let responder = win.firstResponder === tv ? "editor" : win.firstResponder.map { String(describing: type(of: $0)) } ?? "none"
    let menu = (tv as? SwashNSTextView)?.bubbleMenuFrame == nil ? "gone" : "shown"
    let openingFocus = DocumentActivityModel.openDocuments.last?.wantsOpeningFocus == true ? "pending" : "taken"
    return "openingFocus=\(openingFocus) hooks=\(TestHooks.document) registrations=\(TestHooks.registrations) menu=\(menu) selection=\(tv.selectedRange()) firstResponder=\(responder) keyWindow=\(win.isKeyWindow)"
}

func snapshot(_ win: NSWindow, _ url: URL) {
    guard let v = win.contentView?.superview ?? win.contentView else { return }
    v.layoutSubtreeIfNeeded(); pump(0.1)
    guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
    v.cacheDisplay(in: v.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: url)
}

var out = ""
let outDir = URL(fileURLWithPath: CommandLine.arguments[1])

struct Case { let id: String; let md: String; let select: String; let press: String?; var arg: String? = nil; var expect: String? = nil; var expectUndo: String? = nil; var caret = false }
var failures: [String] = []

let cases: [Case] = [
    Case(id: "undo-bold", md: "Plain beta gamma.", select: "beta", press: "bold", expectUndo: "Plain beta gamma."),
    Case(id: "undo-bold-after-table", md: "| A | B |\n|---|---|\n| 1 | 2 |\n\nSelect target word here.", select: "target", press: "bold", expectUndo: "| A | B |\n|---|---|\n| 1 | 2 |\n\nSelect target word here."),
    Case(id: "undo-link-after-image", md: "![i](x.png) add link here", select: "link", press: "LINK", arg: "https://c.com", expectUndo: "![i](x.png) add link here"),
    Case(id: "undo-heading", md: "Plain beta gamma.", select: "beta", press: "H", arg: "2", expectUndo: "Plain beta gamma."),

    Case(id: "ctx-plain", md: "Plain paragraph with alpha beta gamma.", select: "beta", press: nil),
    Case(id: "bold-plain", md: "Plain paragraph with alpha beta gamma.", select: "beta", press: "bold", expect: "Plain paragraph with alpha **beta** gamma."),
    Case(id: "bold-toggle-off", md: "Plain **beta** gamma.", select: "beta", press: "bold", expect: "Plain beta gamma."),
    Case(id: "bold-after-image", md: "![logo](missing.png) Select target word here.", select: "target", press: "bold", expect: "![logo](missing.png) Select **target** word here."),
    Case(id: "bold-after-table", md: "| A | B |\n|---|---|\n| 1 | 2 |\n\nSelect target word here.", select: "target", press: "bold", expect: "| A | B |\n|---|---|\n| 1 | 2 |\n\nSelect **target** word here."),
    Case(id: "bold-after-link", md: "A [link](https://example.com/long/path) then target word.", select: "target", press: "bold", expect: "A [link](https://example.com/long/path) then **target** word."),
    Case(id: "italic-on-bold", md: "Plain **beta** gamma.", select: "beta", press: "italic"),
    Case(id: "italic-detect-underscore", md: "an _emph_ word", select: "emph", press: "italic", expect: "an emph word"),
    Case(id: "bold-partial-overlap", md: "**bold text** plain", select: "text pl", press: "bold"),
    Case(id: "bold-multiline", md: "line one\nline two", select: "one\nline", press: "bold", expect: "line **one**\n**line** two"),
    Case(id: "bold-with-trailing-space", md: "double click word then", select: "word ", press: "bold", expect: "double click **word** then"),
    Case(id: "ctx-list", md: "- list item one\n- list item two", select: "item one", press: nil),
    Case(id: "numbered-from-bullets", md: "- list item one\n- list item two", select: "item one\n- list item", press: "numberedList", expect: "1. list item one\n2. list item two"),
    Case(id: "bullet-off", md: "- list item one", select: "item", press: "bulletList", expect: "list item one"),
    Case(id: "ctx-heading", md: "## Heading Here", select: "Heading", press: nil),
    Case(id: "heading-level-change", md: "## Heading Here", select: "Heading", press: "H", arg: "4", expect: "#### Heading Here"),
    Case(id: "heading-toggle-off", md: "## Heading Here", select: "Heading", press: "heading", expect: "Heading Here"),
    Case(id: "heading-on-list", md: "- list item one", select: "item", press: "heading"),
    Case(id: "quote-on-heading", md: "## Heading Here", select: "Heading", press: "quote", expect: "> ## Heading Here"),
    Case(id: "ctx-quote", md: "> quoted line here", select: "quoted", press: nil),
    Case(id: "quote-off", md: "> quoted line here", select: "quoted", press: "quote"),
    Case(id: "bullet-in-quote", md: "> quoted line here", select: "quoted", press: "bulletList", expect: "> - quoted line here"),
    Case(id: "ctx-task", md: "- [ ] task item", select: "task", press: nil),
    Case(id: "bullet-on-task", md: "- [ ] task item", select: "task", press: "bulletList", expect: "- task item"),
    Case(id: "numbered-on-task", md: "- [ ] task item", select: "task", press: "numberedList"),
    Case(id: "ctx-ordered-paren", md: "1) first item", select: "first", press: nil),
    Case(id: "ctx-alert", md: "> [!NOTE]\n> alert body", select: "alert", press: nil),
    Case(id: "ctx-code-block", md: "```swift\nlet x = 1\n```", select: "let", press: nil),
    Case(id: "code-lang-change", md: "```swift\nlet x = 1\n```", select: "let", press: "CODE", arg: "python", expect: "```python\nlet x = 1\n```"),
    Case(id: "code-block-off", md: "```swift\nlet x = 1\n```", select: "let", press: "code", expect: "let x = 1"),
    Case(id: "ctx-tilde-code-block", md: "~~~swift\nlet x = 1\n~~~", select: "let", press: nil),
    Case(id: "ctx-unknown-lang", md: "```rust\nfn main() {}\n```", select: "main", press: nil),
    Case(id: "ctx-inline-code", md: "call `foo()` now", select: "foo()", press: nil),
    Case(id: "inline-code-to-block", md: "call `foo()` now", select: "foo()", press: "CODE", arg: "swift", expect: "call \n```swift\nfoo()\n```\n now"),
    Case(id: "code-multiline-inline", md: "line one\nline two", select: "one\nline", press: "code", expect: "line \n```\none\nline\n```\n two"),
    Case(id: "ctx-link", md: "see [docs](https://a.com) here", select: "docs", press: nil),
    Case(id: "link-edit", md: "see [docs](https://a.com) here", select: "docs", press: "LINK", arg: "https://b.com", expect: "see [docs](https://b.com) here"),
    Case(id: "link-add-after-image", md: "![i](x.png) add link here", select: "link", press: "LINK", arg: "https://c.com", expect: "![i](x.png) add [link](https://c.com) here"),
    Case(id: "ctx-pipe-text", md: "Use a | b for OR", select: "OR", press: nil),
    Case(id: "table-from-text", md: "Name  Age\nBob  30", select: "Name  Age\nBob  30", press: "table"),
    Case(id: "bold-merge-overlap", md: "**bold text** plain", select: "text** pl", press: "bold", expect: "**bold text pl**ain"),
    Case(id: "bold-off-inside-italic", md: "*italic with **bold** inside*", select: "bold", press: "bold", expect: "*italic with bold inside*"),
    Case(id: "italic-on-bold-partial", md: "**bold words here**", select: "words", press: "italic", expect: "**bold *words* here**"),
    Case(id: "link-edit-reference", md: "[full][ref]\n\n[ref]: https://a.com", select: "full", press: "LINK", arg: "https://b.com", expect: "[full](https://b.com)\n\n[ref]: https://a.com"),
    Case(id: "ctx-list-in-quote", md: "> - item in quote", select: "item", press: nil),
    Case(id: "ctx-heading-in-quote", md: "> ## Heading", select: "Heading", press: nil),
    Case(id: "ctx-alert-body", md: "> [!TIP]\n> tip body", select: "body", press: nil),
    Case(id: "callout-quote-off", md: "> [!NOTE]\n> alert body", select: "alert body", press: "quote", expect: "alert body"),
    Case(id: "ctx-image", md: "Before ![logo](missing.png) after", select: "\u{FFFC}", press: nil),
    Case(id: "heading-in-list-item", md: "- list item", select: "list", press: "H", arg: "2", expect: "## list item"),
    // Keyboard shortcuts (key events sent to the editor like real key presses)
    Case(id: "key-bold", md: "Plain beta gamma.", select: "beta", press: "KEY", arg: "b:11:cmd", expect: "Plain **beta** gamma."),
    Case(id: "key-italic-off", md: "an *emph* word", select: "emph", press: "KEY", arg: "i:34:cmd", expect: "an emph word"),
    Case(id: "key-code", md: "call foo now", select: "foo", press: "KEY", arg: "e:14:cmd", expect: "call `foo` now"),
    Case(id: "key-strike", md: "remove this", select: "this", press: "KEY", arg: "x:7:cmd+shift", expect: "remove ~~this~~"),
    Case(id: "key-heading-caret", md: "Title line", select: "Title", press: "KEY", arg: "1:18:cmd+opt", expect: "# Title line", caret: true),
    Case(id: "key-paragraph", md: "## Heading", select: "Heading", press: "KEY", arg: "0:29:cmd+opt", expect: "Heading", caret: true),
    Case(id: "key-bullet-caret", md: "a line", select: "line", press: "KEY", arg: "*:28:cmd+shift", expect: "- a line", caret: true),
    Case(id: "key-numbered", md: "a line", select: "line", press: "KEY", arg: "&:26:cmd+shift", expect: "1. a line", caret: true),
    Case(id: "key-task", md: "a line", select: "line", press: "KEY", arg: "(:25:cmd+shift", expect: "- [ ] a line", caret: true),
    Case(id: "key-quote", md: "a line", select: "line", press: "KEY", arg: ">:47:cmd+shift", expect: "> a line", caret: true),
    Case(id: "key-code-block", md: "let x = 1", select: "let x = 1", press: "KEY", arg: "c:8:cmd+opt", expect: "```\nlet x = 1\n```"),
    Case(id: "key-plain-copy-untouched", md: "keep me", select: "keep", press: "KEY", arg: "c:8:cmd", expect: "keep me"),
    Case(id: "strike-plain", md: "remove this text", select: "this", press: "strikethrough", expect: "remove ~~this~~ text"),
]

@main
struct BubbleRunner {
    static func main() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        for c in cases where CommandLine.arguments.count < 3 || c.id.hasPrefix(CommandLine.arguments[2]) {
            let box = DocBox(SwashDocument(text: c.md, flavor: .github))
            let host = NSHostingView(rootView: Root(box: box).environment(\.auditDocument, c.id))
            let win = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 800, height: 500), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            win.contentView = host
            win.makeKeyAndOrderFront(nil)
            pump(0.6)
            guard let tv = findTextView(in: host) else { out += "## \(c.id)\nno text view\n\n"; continue }
            win.makeFirstResponder(tv)
            var r = (tv.string as NSString).range(of: c.select)
            // An image takes its place in the text (U+FFFC) once it has been looked up, which a busy
            // Mac can still be doing
            if c.select == "\u{FFFC}", r.location == NSNotFound {
                let began = Date()
                while r.location == NSNotFound && Date().timeIntervalSince(began) < 5 {
                    pump(0.05)
                    r = (tv.string as NSString).range(of: c.select)
                }
                print(String(format: "NOTE: \(c.id): the text to select took %.2fs more to appear", Date().timeIntervalSince(began)))
                if r.location == NSNotFound {
                    failures.append("\(c.id): \(c.select.debugDescription) never appeared in the editor (\(tv.string.debugDescription))")
                    win.orderOut(nil); win.contentView = nil; pump(0.05)
                    continue
                }
            }
            let trace = SelectionTrace(tv)
            TestHooks.reset()
            tv.setSelectedRange(c.caret ? NSRange(location: r.location, length: 0) : r)
            NotificationCenter.default.post(name: NSTextView.didChangeSelectionNotification, object: tv)
            let menuDeadline = Date().addingTimeInterval(3.0)
            let needsAction = c.press != nil && c.press != "KEY"
            while Date() < menuDeadline {
                pump(0.05)
                if TestHooks.state != "NO MENU" && (!needsAction || TestHooks.onAction != nil) {
                    break
                }
            }
            trace.note("menu seen: \(pressState(of: tv, in: win))")
            snapshot(win, outDir.appendingPathComponent("\(c.id)-menu.png"))
            out += "## \(c.id)\nINPUT: \(c.md.debugDescription)  SELECT: \(c.select.debugDescription) (storage range \(r))\n"
            out += "STATE: \(TestHooks.state)\n"
            let expectedContexts = ["ctx-tilde-code-block": "context=codeBlock", "ctx-ordered-paren": "context=listItem", "ctx-pipe-text": "context=standard", "ctx-task": "context=listItem", "ctx-inline-code": "code=inline",
                                    "ctx-list-in-quote": "context=listItem", "ctx-heading-in-quote": "context=heading", "ctx-alert-body": "context=callout(", "ctx-image": "context=image", "ctx-quote": "context=blockquote", "ctx-heading": "heading=H2", "ctx-link": "link=https://a.com", "ctx-plain": "context=standard"]
            if let ctx = expectedContexts[c.id], !TestHooks.state.contains(ctx) {
                failures.append("\(c.id): expected \(ctx), got \(TestHooks.state)\n\(trace.stop())")
            }
            if let press = c.press {
                let actions: [String: FormatAction] = ["bold": .bold, "italic": .italic, "code": .code, "strikethrough": .strikethrough, "heading": .heading, "quote": .quote, "bulletList": .bulletList, "numberedList": .numberedList, "table": .table]
                let atPress = pressState(of: tv, in: win)
                trace.note("press")
                if press == "KEY" {
                    // "chars:keyCode:modifiers"
                    let parts = c.arg!.components(separatedBy: ":")
                    var flags: NSEvent.ModifierFlags = []
                    if parts[2].contains("cmd") { flags.insert(.command) }
                    if parts[2].contains("shift") { flags.insert(.shift) }
                    if parts[2].contains("opt") { flags.insert(.option) }
                    let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                                 windowNumber: win.windowNumber, context: nil, characters: parts[0],
                                                 charactersIgnoringModifiers: parts[0], isARepeat: false, keyCode: UInt16(parts[1])!)!
                    _ = tv.performKeyEquivalent(with: event)
                } else if press == "H" { TestHooks.onHeading?(Int(c.arg!)!) }
                else if press == "CODE" { TestHooks.onCode?(CodeFormat.allCases.first { $0.languageSignifier == c.arg } ?? .inline) }
                else if press == "LINK" { TestHooks.onLink?(c.arg!) }
                else if let a = actions[press] { TestHooks.onAction?(a) }
                if let expected = c.expect {
                    let resultDeadline = Date().addingTimeInterval(2.0)
                    while Date() < resultDeadline && box.doc.text != expected {
                        pump(0.05)
                    }
                } else {
                    pump(0.6)
                }
                out += "PRESSED \(press)\(c.arg.map { "(" + $0 + ")" } ?? "") → RESULT: \(box.doc.text.debugDescription)\n"
                if let expected = c.expect, box.doc.text != expected {
                    failures.append("\(c.id): expected \(expected.debugDescription), got \(box.doc.text.debugDescription) (state=\(TestHooks.state), hasAction=\(TestHooks.onAction != nil))\n  at press: \(atPress)\n\(trace.stop())")
                }
                snapshot(win, outDir.appendingPathComponent("\(c.id)-after.png"))
                if c.id.hasPrefix("undo-") {
                    win.makeFirstResponder(tv)
                    let canUndo = tv.undoManager?.canUndo ?? false
                    tv.undoManager?.undo(); pump(0.5)
                    out += "UNDO (canUndo=\(canUndo)) → \(box.doc.text.debugDescription)\n"
                    if let expected = c.expectUndo, box.doc.text != expected {
                        failures.append("\(c.id): undo expected \(expected.debugDescription), got \(box.doc.text.debugDescription)")
                    }
                }
            }
            out += "\n"
            // Take the window's views down, not just hide it: a hidden window's bubble menu still
            // redraws, and each redraw registers its buttons in TestHooks, so on CI a press went to the
            // previous case's document (three of them follow a case with the same text)
            _ = trace.stop()
            win.orderOut(nil)
            win.contentView = nil
            pump(0.05)
        }
        // Selecting text before the new document has taken its opening focus, which comes late on a
        // busy Mac: the focus used to move the caret to the end, dropping the selection and the menu's
        // next press (GOTCHAS #223)
        if CommandLine.arguments.count < 3 || "select-before-opening-focus".hasPrefix(CommandLine.arguments[2]) {
            let box = DocBox(SwashDocument(text: "Plain beta gamma.", flavor: .github))
            let host = NSHostingView(rootView: Root(box: box).environment(\.auditDocument, "select-before-opening-focus"))
            let win = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 800, height: 500), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            win.contentView = host
            win.makeKeyAndOrderFront(nil)
            host.layoutSubtreeIfNeeded()
            func openingFocusPending() -> Bool { DocumentActivityModel.openDocuments.last?.wantsOpeningFocus == true }
            if let tv = findTextView(in: host), openingFocusPending() {
                let word = (tv.string as NSString).range(of: "beta")
                win.makeFirstResponder(tv)
                TestHooks.reset()
                tv.setSelectedRange(word)
                let deadline = Date().addingTimeInterval(5)
                while Date() < deadline && (openingFocusPending() || TestHooks.onAction == nil) { pump(0.05) }
                let state = pressState(of: tv, in: win)
                if tv.selectedRange() != word { failures.append("select-before-opening-focus: the selection moved (\(state))") }
                TestHooks.onAction?(.bold)
                pump(0.3)
                if box.doc.text != "Plain **beta** gamma." {
                    failures.append("select-before-opening-focus: bold gave \(box.doc.text.debugDescription) (\(state))")
                }
            } else {
                failures.append("select-before-opening-focus: couldn't select before the opening focus was taken, so nothing was checked")
            }
            win.orderOut(nil)
            win.contentView = nil
            pump(0.05)
        }
        // Toolbar customization and reading-mode Find verification
        do {
            let box = DocBox(SwashDocument(text: "# Title\n\nFind this target word in reading mode.\n"))
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                               styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            win.contentView = NSHostingView(rootView: Root(box: box))
            win.makeKeyAndOrderFront(nil)
            pump(0.6)
            if let toolbar = win.toolbar {
                let defaultIDs = Set(toolbar.items.map(\.itemIdentifier.rawValue))
                let allowedIDs = Set((toolbar.delegate?.toolbarAllowedItemIdentifiers?(toolbar) ?? []).map(\.rawValue))
                let expectedOptInIDs = [
                    "viewMode", "focusMode", "typewriterScrolling", "distractionFree", "writingPartnerEdits",
                    "findAndReplace", "bold", "italic", "link", "heading",
                    "insertTable", "insertImage", "insertCallout", "insertCodeBlock", "insertFootnote", "insertTableOfContents",
                    "exportPDF", "exportHTML", "print", "copyRichText", "copyHTML",
                    "statistics", "markdownFlavor"
                ]
                // The search field is in the default toolbar, at the trailing end (#394)
                if !defaultIDs.contains("find") {
                    failures.append("toolbar: 'find' should be in default toolbar items")
                }
                for id in expectedOptInIDs {
                    if !allowedIDs.contains(id) {
                        failures.append("toolbar: missing allowedItemIdentifier '\(id)'")
                    }
                    if defaultIDs.contains(id) {
                        failures.append("toolbar: opt-in item '\(id)' should not be in default toolbar items")
                    }
                }
                if !defaultIDs.contains("outline") || !defaultIDs.contains("share") {
                    failures.append("toolbar: default items missing outline or share (\(defaultIDs))")
                }
            } else {
                failures.append("toolbar: win.toolbar is nil")
            }

            // Verify Find opens from a read-only text view when window is first responder
            func findAnyTextView(in v: NSView) -> SwashNSTextView? {
                if let tv = v as? SwashNSTextView { return tv }
                for s in v.subviews { if let f = findAnyTextView(in: s) { return f } }
                return nil
            }
            if let tv = findAnyTextView(in: win.contentView!) {
                tv.isEditable = false
                win.makeFirstResponder(win)
                pump(0.1)
                let controller = SwashEditorController()
                controller.textView = tv
                controller.presentFind(showingReplace: false)
                pump(0.2)
                if tv.enclosingScrollView?.isFindBarVisible != true {
                    failures.append("toolbar-find: expected find bar visible in reading mode")
                }
            } else {
                failures.append("toolbar-find: SwashNSTextView not found")
            }
            win.orderOut(nil)
        }
        try? out.write(to: outDir.appendingPathComponent("bubble.md"), atomically: true, encoding: .utf8)
        print(out)
        print(failures.isEmpty ? "BUBBLE: all expectations passed" : "BUBBLE FAILURES:\n" + failures.joined(separator: "\n"))
        exit(failures.isEmpty ? 0 : 1)
    }
}
