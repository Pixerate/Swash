//
//  main.swift
//  Tests/NewDocumentSeed
//
//  Tests that NewDocumentSeed delivers initial text exclusively to the window
//  and document instance created for it, preventing concurrent ⌘N or restored
//  windows from intercepting seeded text.
//

import AppKit

var failures = 0
func check(_ name: String, _ condition: Bool, _ message: String = "") {
    print("\(condition ? "PASS" : "FAIL") \(name)\(condition ? "" : " — \(message)")")
    if !condition { failures += 1 }
}

final class MockDocument: NSDocument {}

@MainActor
func createMockWindowAndDocument() -> (NSWindow, NSDocument) {
    let doc = MockDocument()
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
        styleMask: [.titled, .closable],
        backing: .buffered,
        defer: false
    )
    let wc = NSWindowController(window: window)
    doc.addWindowController(wc)
    return (window, doc)
}

@MainActor
func runTests() {
    print("=== Testing NewDocumentSeed Window & Document Binding ===")

    // Test 1: Window-specific claiming prevents other windows from intercepting
    do {
        NewDocumentSeed.clearForTesting()
        let (windowA, docA) = createMockWindowAndDocument()
        let (windowB, _) = createMockWindowAndDocument()

        NewDocumentSeed.registerForTesting(text: "# Note A", document: docA, window: windowA)

        // Window B (e.g. concurrent ⌘N or restored untitled window) tries to claim
        let claimedByB = NewDocumentSeed.take(for: windowB)
        check("Window B cannot claim Window A's seed", claimedByB == nil, "got: \(String(describing: claimedByB))")

        // Window A claims its seed
        let claimedByA = NewDocumentSeed.take(for: windowA)
        check("Window A claims its own seed", claimedByA == "# Note A", "got: \(String(describing: claimedByA))")

        // Window A claims again (should be nil since consumed)
        let secondClaimA = NewDocumentSeed.take(for: windowA)
        check("Window A seed is consumed on take", secondClaimA == nil, "got: \(String(describing: secondClaimA))")
    }

    // Test 2: Fallback to document object identity when window wasn't known at registration
    do {
        NewDocumentSeed.clearForTesting()
        let (windowA, docA) = createMockWindowAndDocument()
        let (windowB, _) = createMockWindowAndDocument()

        // Registered only by document (e.g. window was created after openUntitledDocumentAndDisplay returned)
        NewDocumentSeed.registerForTesting(text: "Document-only seed", document: docA, window: nil as NSWindow?)

        // Window B (unrelated document) tries to claim
        let claimedByB = NewDocumentSeed.take(for: windowB)
        check("Window B with different document gets nil", claimedByB == nil)

        // Window A (associated with docA) claims
        let claimedByA = NewDocumentSeed.take(for: windowA)
        check("Window A claims seed keyed by its document", claimedByA == "Document-only seed")

        // Consumed check
        let secondClaimA = NewDocumentSeed.take(for: windowA)
        check("Document-only seed is consumed on take", secondClaimA == nil)
    }

    // Test 3: Multiple concurrent seeded documents
    do {
        NewDocumentSeed.clearForTesting()
        let (window1, doc1) = createMockWindowAndDocument()
        let (window2, doc2) = createMockWindowAndDocument()
        let (windowPlain, _) = createMockWindowAndDocument()

        NewDocumentSeed.registerForTesting(text: "Seed 1", document: doc1, window: window1)
        NewDocumentSeed.registerForTesting(text: "Seed 2", document: doc2, window: window2)

        // Plain window gets nothing
        check("Plain window gets nil", NewDocumentSeed.take(for: windowPlain) == nil)

        // Window 2 claims first
        check("Window 2 claims Seed 2", NewDocumentSeed.take(for: window2) == "Seed 2")

        // Plain window still gets nothing
        check("Plain window still gets nil", NewDocumentSeed.take(for: windowPlain) == nil)

        // Window 1 claims
        check("Window 1 claims Seed 1", NewDocumentSeed.take(for: window1) == "Seed 1")

        // Both are now empty
        check("Window 1 empty after take", NewDocumentSeed.take(for: window1) == nil)
        check("Window 2 empty after take", NewDocumentSeed.take(for: window2) == nil)
    }

    // Test 4: A seed whose window closes before claiming it is dropped, not left for a later window
    do {
        NewDocumentSeed.clearForTesting()
        let (windowA, docA) = createMockWindowAndDocument()
        let (windowB, docB) = createMockWindowAndDocument()
        NewDocumentSeed.registerForTesting(text: "Closed early", document: docA, window: windowA)
        NewDocumentSeed.registerForTesting(text: "Document only", document: docB, window: nil)

        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: windowA)
        check("Closing window A drops its seed", NewDocumentSeed.pendingCountForTesting == 1,
              "pending: \(NewDocumentSeed.pendingCountForTesting)")
        check("Closed window A gets nil", NewDocumentSeed.take(for: windowA) == nil)

        // A seed registered only by document is dropped when that document's window closes
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: windowB)
        check("Closing document B's window drops its document-only seed", NewDocumentSeed.pendingCountForTesting == 0,
              "pending: \(NewDocumentSeed.pendingCountForTesting)")
        check("Window B gets nil after closing", NewDocumentSeed.take(for: windowB) == nil)
    }

    // Test 5: A seed whose document was deallocated unclaimed is pruned, so no later object reusing
    // its address (and so its ObjectIdentifier) can inherit it
    do {
        NewDocumentSeed.clearForTesting()
        weak var released: NSDocument?
        autoreleasepool {
            let doc = MockDocument()
            released = doc
            NewDocumentSeed.registerForTesting(text: "Stale seed", document: doc, window: nil)
        }
        check("Unclaimed document was deallocated", released == nil)
        check("Seed of a deallocated document is pruned", NewDocumentSeed.pendingCountForTesting == 0,
              "pending: \(NewDocumentSeed.pendingCountForTesting)")
        var leaked = 0
        for _ in 0..<32 {
            let (window, _) = createMockWindowAndDocument()
            if NewDocumentSeed.take(for: window) != nil { leaked += 1 }
        }
        check("No later window inherits the stale seed", leaked == 0, "leaked to \(leaked) window(s)")
    }

    // Test 6: A seeded untitled document opens for writing, and its editor takes the keyboard with
    // the caret at the end of the seeded text (READING_AND_WRITING_PLAN.md section 1.3)
    do {
        NewDocumentSeed.clearForTesting()
        let (window, doc) = createMockWindowAndDocument()
        NewDocumentSeed.registerForTesting(text: "# Quick note\n\nSeeded text", document: doc, window: window)
        // `ContentView` claims the seed into the untitled document before its editor shows it
        let seed = NewDocumentSeed.take(for: window) ?? ""
        let isNew = DocumentCreation.claim(nil)
            || DocumentActivityModel.isNewDocument(text: seed, fileURL: nil)
        let model = DocumentActivityModel.opening(isNew: isNew)
        check("Seeded untitled document opens for writing", model.activity == .writing)
        check("Seeded untitled document wants the keyboard", model.wantsOpeningFocus)

        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        textView.string = seed
        textView.isEditable = model.isWriting
        window.contentView = textView
        check("Editor takes focus", textView.takeFocusAsNewDocument())
        model.openingFocusTaken()
        check("Editor is first responder", window.firstResponder === textView)
        let end = (seed as NSString).length
        check("Caret is at the end of the seeded text", textView.selectedRange() == NSRange(location: end, length: 0),
              "selection: \(textView.selectedRange())")
        check("Focus is taken once", !model.wantsOpeningFocus)
    }

    // Test 6b: Opening focus that comes late keeps what the person did meanwhile (GOTCHAS #222)
    do {
        let (window, _) = createMockWindowAndDocument()
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        textView.string = "Plain beta gamma."
        window.contentView = textView
        let word = NSRange(location: 6, length: 4)
        textView.setSelectedRange(word)
        check("Late opening focus is taken with text selected", textView.takeFocusAsNewDocument() && window.firstResponder === textView)
        check("Late opening focus keeps the selected text", textView.selectedRange() == word, "selection: \(textView.selectedRange())")
        let caret = NSRange(location: 6, length: 0)
        textView.setSelectedRange(caret)
        check("Late opening focus keeps a caret in the focused editor", textView.takeFocusAsNewDocument() && textView.selectedRange() == caret,
              "selection: \(textView.selectedRange())")
    }

    // Test 7: An existing document with text opens for reading and doesn't take the keyboard; an
    // empty one opens for writing and does
    do {
        let file = URL(fileURLWithPath: "/tmp/Existing.md")
        let existing = DocumentActivityModel.opening(isNew: DocumentActivityModel.isNewDocument(text: "# Notes", fileURL: file))
        check("Existing document opens for reading", existing.activity == .reading)
        check("Existing document doesn't want the keyboard", !existing.wantsOpeningFocus)
        let empty = DocumentActivityModel.opening(isNew: DocumentActivityModel.isNewDocument(text: "\n", fileURL: file))
        check("Empty existing document opens for writing", empty.activity == .writing)
        check("Empty existing document wants the keyboard", empty.wantsOpeningFocus)
        let locked = DocumentActivityModel.opening(isNew: true, canWrite: false)
        check("Read-only new document stays in reading without focus", locked.activity == .reading && !locked.wantsOpeningFocus)

        let reading = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        reading.isEditable = false
        let (window, _) = createMockWindowAndDocument()
        window.contentView = reading
        check("A read-only editor doesn't take focus as a new document", !reading.takeFocusAsNewDocument())
    }

    // Test 8: A folder window's new file is claimed once by its `documentID`, and opens for writing
    do {
        DocumentCreation.clearForTesting()
        let file = URL(fileURLWithPath: "/tmp/Folder/Untitled.md")
        DocumentCreation.register(file)
        check("Created file is claimed", DocumentCreation.claim(URL(fileURLWithPath: "/tmp/Folder/./Untitled.md")))
        check("Created file is claimed once", !DocumentCreation.claim(file))
    }

    print("=== Finished NewDocumentSeed Tests ===")
}

MainActor.assumeIsolated {
    runTests()
    if failures > 0 {
        print("\n\(failures) test(s) failed.")
        exit(1)
    } else {
        print("\nAll NewDocumentSeed tests passed successfully.")
    }
}
