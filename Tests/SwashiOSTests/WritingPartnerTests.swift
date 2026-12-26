//
//  WritingPartnerTests.swift
//  SwashiOSTests
//
//  The writing partner on iPhone and iPad (#109): typing a sentence in the real Edit Text editor,
//  undoing a fix, pausing for one document, the pause tier falling back to the on-device partner
//  when Pixerate can't be reached, and the NaturalLanguage word classes some rules need.
//

import NaturalLanguage
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import XCTest
import PixerateCore
import PixerateMarkdown
@testable import Swash

@MainActor
final class WritingPartnerTests: XCTestCase {
    private var harnesses: [EditorHarness] = []
    private var savedDefaults: [String: Any?] = [:]
    private var savedCopyeditAvailable = WritingBandleaderFactory.isCopyeditAvailable
    private let keys = [WritingPartnerDefaults.mode, WritingPartnerDefaults.spelling, WritingPartnerDefaults.stats,
                        WritingPartnerDefaults.introShown, WritingPartnerDefaults.undoReminderShown]

    override func setUp() async throws {
        try await super.setUp()
        let defaults = UserDefaults.standard
        for key in keys { savedDefaults[key] = defaults.object(forKey: key) }
        defaults.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)
        // What the system spell checker corrects depends on the device (GOTCHAS #78)
        defaults.set(false, forKey: WritingPartnerDefaults.spelling)
        defaults.removeObject(forKey: WritingPartnerDefaults.stats)
        WritingPartnerDefaults.setIntroShown(true, defaults)
        WritingPartnerDefaults.setUndoReminderShown(true, defaults)
        // The app switches Copyedit off without Apple Intelligence or Swash Pro, which would make
        // these tests depend on the Mac running the simulator
        savedCopyeditAvailable = WritingBandleaderFactory.isCopyeditAvailable
        WritingBandleaderFactory.isCopyeditAvailable = { true }
    }

    override func tearDown() async throws {
        for harness in harnesses { harness.tearDown() }
        harnesses.removeAll()
        WritingBandleaderFactory.isCopyeditAvailable = savedCopyeditAvailable
        let defaults = UserDefaults.standard
        for (key, value) in savedDefaults {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        try await super.tearDown()
    }

    private func editor(_ markdown: String = "", file: StaticString = #filePath, line: UInt = #line) throws -> EditorHarness {
        let harness = try EditorHarness(markdown, file: file, line: line)
        harnesses.append(harness)
        return harness
    }

    /// Runs the loop until the partner has played every fix, then a turn more for the restyle.
    private func waitForPartner(_ harness: EditorHarness, limit: TimeInterval = 10) {
        let deadline = Date().addingTimeInterval(limit)
        harness.pump(0.05)
        while Date() < deadline, !harness.coordinator.writingPartner.isIdle { harness.pump(0.02) }
        harness.pump(0.1)
    }

    private func type(_ text: String, in harness: EditorHarness) {
        for character in text { harness.type(String(character)) }
    }

    // MARK: Typing

    func testFixesASentenceAsItIsTyped() throws {
        let harness = try editor()
        harness.textView.becomeFirstResponder()
        type("so i dont know ", in: harness)
        waitForPartner(harness)
        XCTAssertEqual(harness.text, "So I don't know ")
        // The caret stays where the person was typing
        XCTAssertEqual(harness.coordinator.rawRange(forStorage: harness.textView.selectedRange, in: harness.textView).location,
                       (harness.text as NSString).length)
    }

    func testLeavesTheTextAloneWhenOff() throws {
        UserDefaults.standard.set(WritingPartnerMode.off.rawValue, forKey: WritingPartnerDefaults.mode)
        let harness = try editor()
        type("so i dont know ", in: harness)
        waitForPartner(harness)
        XCTAssertEqual(harness.text, "so i dont know ")
    }

    func testTurnsOffInlinePredictionsButKeepsQuickTypeWhileOn() throws {
        let harness = try editor()
        type("so ", in: harness)
        waitForPartner(harness)
        XCTAssertEqual(harness.textView.inlinePredictionType, .no)
        XCTAssertNotEqual(harness.textView.autocorrectionType, .no, "autocorrection off would hide the QuickType suggestions")
    }

    // MARK: Undo

    func testUndoTakesBackOneFixAndCountsAgainstItsRule() throws {
        let harness = try editor()
        harness.textView.becomeFirstResponder()
        // End on the partner's fix: typing from code isn't an undoable change, and UIKit clears
        // the undo history when it happens (GOTCHAS #68), so text typed after a fix would wipe it
        type("so i dont ", in: harness)
        waitForPartner(harness)
        XCTAssertEqual(harness.text, "So I don't ")
        let undoManager = try XCTUnwrap(harness.textView.undoManager)
        XCTAssertTrue(undoManager.canUndo)
        XCTAssertEqual(undoManager.undoActionName, WritingPartnerDefaults.actionName)
        undoManager.undo()
        harness.pump(0.2)
        // Each word the partner changed is its own undo step: the newest goes
        XCTAssertEqual(harness.text, "So I dont ")
        // The caret goes back to where the person was typing, not onto the restored word
        XCTAssertEqual(harness.coordinator.rawRange(forStorage: harness.textView.selectedRange, in: harness.textView).location,
                       (harness.text as NSString).length)
        let stats = WritingPartnerStats.load(voice: .punctuate)
        XCTAssertFalse(stats.rules.isEmpty, "undoing a fix should be recorded against its rule")
    }

    // MARK: Edit Layers (#229) & Overlay

    func testCopyeditLayerRevertsWithoutTouchingLaterTyping() throws {
        let harness = try editor()
        harness.textView.becomeFirstResponder()
        type("dont ", in: harness)
        waitForPartner(harness)
        XCTAssertEqual(harness.text, "Don't ")
        type("go", in: harness)
        let partner = harness.coordinator.writingPartner
        let host = try XCTUnwrap(harness.coordinator.partnerHost)
        let edits = partner.currentLayers(in: host).edits
        XCTAssertEqual(edits.map(\.layer), [.copyedit])
        XCTAssertEqual(edits.first?.original, "dont")

        // Reverting the Copyedit layer puts back what was typed and keeps "go"
        XCTAssertEqual(partner.revertLayer(.copyedit, in: host), 1)
        XCTAssertEqual(harness.text, "dont go")
        XCTAssertTrue(partner.currentLayers(in: host).isEmpty)
        let stats = WritingPartnerStats.load(voice: .punctuate)
        XCTAssertFalse(stats.rules.isEmpty, "reverting a fix counts against its rules like an undo")
    }

    func testOverlayDrawsGhostAndCaretDuringPreview() throws {
        let savedStyle = UserDefaults.standard.object(forKey: WritingPartnerDefaults.style)
        UserDefaults.standard.set("soft-sweep", forKey: WritingPartnerDefaults.style)
        defer { UserDefaults.standard.set(savedStyle, forKey: WritingPartnerDefaults.style) }
        let harness = try editor("dont know")
        let host = try XCTUnwrap(harness.coordinator.partnerHost)
        let overlay = try XCTUnwrap(host.partnerCanvas as? IOSWritingPartnerOverlay)
        let target = WritingPartnerTarget(host: host)
        let store = AgentCaretStore()
        overlay.attach(carets: store, target: target)
        target.onGhostChange = { [weak overlay] in overlay?.renderPartner() }

        target.previewAgentTyping(in: NSRange(location: 0, length: 4), with: "don't")
        store.set(WritingPartnerSession.agent, anchor: 5, head: 5)
        overlay.renderPartner()

        XCTAssertTrue(overlay.isShowingGhost)
        XCTAssertEqual(overlay.ghostText, "don't")
        XCTAssertTrue(overlay.isShowingCaret)
        // Drawn as the chosen Partner style, as on the Mac
        XCTAssertTrue(overlay.isDrawingTreatment)
        XCTAssertEqual(overlay.treatmentID, "soft-sweep")

        target.clearGhost()
        store.clear(WritingPartnerSession.agent.id)
        overlay.renderPartner()
        XCTAssertFalse(overlay.isShowingGhost)
        XCTAssertFalse(overlay.isShowingCaret)
    }

    func testNoteFlipsAboveCaretWhenKeyboardCoversBottom() throws {
        let harness = try editor("First line\nSecond line")
        let host = try XCTUnwrap(harness.coordinator.partnerHost)
        let overlay = try XCTUnwrap(host.partnerCanvas as? IOSWritingPartnerOverlay)

        // Simulate a software keyboard occupying the bottom 360 pt of the 800 pt editor
        harness.textView.contentInset.bottom = 360
        let caretNearKeyboard = CGRect(x: 20, y: 400, width: 2, height: 20)
        overlay.showUndoReminder(at: caretNearKeyboard, text: host.partnerUndoReminderText, onPause: {}, onDismiss: {})
        let note = try XCTUnwrap(overlay.activeNoteView)
        XCTAssertLessThan(note.frame.maxY, caretNearKeyboard.minY, "note should flip above the caret when the keyboard covers the space below")
        overlay.hideUndoReminder()
        XCTAssertNil(overlay.activeNoteView)
    }

    func testControllerUpdatesActiveVoiceFlavor() {
        let controller = IOSEditorController()
        controller.flavor = .slack
        XCTAssertEqual(WritingPartnerActiveVoice.shared.documentFlavor, .slack)
        controller.flavor = .github
        XCTAssertEqual(WritingPartnerActiveVoice.shared.documentFlavor, .github)
    }

    // MARK: Formatting & Broken Lists

    func testBrokenListItemsTidyAfterLeavingTheList() throws {
        let harness = try editor()
        harness.textView.becomeFirstResponder()
        type("1.First\n2.Second\n\nDone", in: harness)
        waitForPartner(harness)
        XCTAssertEqual(harness.text, "1. First\n2. Second\n\nDone")
    }

    func testDanglingListMarkerJoinsAfterLeavingTheList() throws {
        // Start from the dangling marker: Return straight after `1.` ends an empty list item
        // (removing the marker) before the partner sees it
        let harness = try editor("1.\nFirst item")
        harness.textView.becomeFirstResponder()
        harness.caret(after: "First item")
        type("\n\nDone", in: harness)
        waitForPartner(harness)
        XCTAssertEqual(harness.text, "1. First item\n\nDone")
    }

    func testSplitListSuggestionCardShowsFixListAndAcceptsOnCopyeditLayer() throws {
        let initial = "1. First\n\nSecond\n\n3. Third"
        let harness = try editor(initial)
        let host = try XCTUnwrap(harness.coordinator.partnerHost)
        let overlay = try XCTUnwrap(host.partnerCanvas as? IOSWritingPartnerOverlay)
        let suggestion = JazzTextSuggestion(
            id: "ios-fix-split-list",
            kind: .list,
            range: JazzTextRange(start: 0, end: (initial as NSString).length),
            replacement: "1. First\n2. Second\n3. Third",
            why: "Merge split list items"
        )
        let stub = StubWritingBandleader(handler: { _ in
            JazzTextLeadResponse(
                genre: .list,
                palette: [JazzTextVoice(voice: .punctuate, strength: 1.0)],
                suggestions: [suggestion],
                why: "Split ordered list"
            )
        })
        let partner = harness.coordinator.writingPartner
        let detector = WritingPauseDetector(pauseDelay: 0)
        detector.noteTyping(
            character: 0x0A,
            paragraph: initial,
            range: NSRange(location: 0, length: (initial as NSString).length),
            caret: (initial as NSString).length,
            enterEndedSentence: true
        )
        partner.setBandleaderForTesting(stub)
        partner.setPauseDetectorForTesting(detector)
        partner.triggerPauseCheckForTesting(in: host)
        waitForPartner(harness)

        XCTAssertTrue(partner.hasActiveSuggestion)
        XCTAssertNotNil(overlay.activeNoteView)
        XCTAssertEqual(suggestion.promptTitle(replacing: initial), "Fix list")

        XCTAssertTrue(harness.textView.acceptPartnerSuggestionAtCaret())
        waitForPartner(harness)
        XCTAssertEqual(harness.text, "1. First\n2. Second\n3. Third")
        let layers = partner.currentLayers(in: host).edits
        XCTAssertEqual(layers.map(\.layer), [.copyedit])
        partner.setBandleaderForTesting(nil)
    }

    // MARK: Unchanged Bandleader Answers (Pixerate/pixerate#858)

    func testUnchangedAnswerKeepsThePoemsVoiceSettings() throws {
        let initial = "roses are red\nviolets are blue"
        let harness = try editor(initial)
        let host = try XCTUnwrap(harness.coordinator.partnerHost)
        let partner = harness.coordinator.writingPartner
        final class Turns: @unchecked Sendable { var count = 0 }
        let turns = Turns()
        let stub = StubWritingBandleader(handler: { _ in
            turns.count += 1
            if turns.count == 1 {
                return JazzTextLeadResponse(
                    genre: .poem,
                    palette: [JazzTextVoice(voice: .punctuate, strength: 0, disabledRules: ["sentence-case"])],
                    why: "Verse"
                )
            }
            // What the server answers when it skips its model call
            return JazzTextLeadResponse(genre: .prose, palette: [], suggestions: [], why: "", unchanged: true)
        })
        let length = (initial as NSString).length
        let detector = WritingPauseDetector(pauseDelay: 0)
        partner.setBandleaderForTesting(stub)
        partner.setPauseDetectorForTesting(detector)
        defer { partner.setBandleaderForTesting(nil) }

        detector.noteTyping(character: 0x20, paragraph: initial, range: NSRange(location: 0, length: length),
                            caret: length, enterEndedSentence: true)
        partner.triggerPauseCheckForTesting(in: host)
        waitForPartner(harness)
        let poem = try XCTUnwrap(partner.paragraphVoiceSettingsForTesting)
        XCTAssertEqual(poem.genre, .poem)
        XCTAssertTrue(poem.isPunctuateDisabled)

        // The next pause in the same paragraph gets an unchanged answer
        detector.noteTyping(character: 0x20, paragraph: initial + " ", range: NSRange(location: 0, length: length),
                            caret: length, enterEndedSentence: true)
        partner.triggerPauseCheckForTesting(in: host)
        waitForPartner(harness)

        XCTAssertEqual(turns.count, 2)
        XCTAssertEqual(stub.requests.map(\.acceptsUnchanged), [true, true], "The pause tier says it understands unchanged answers")
        let kept = try XCTUnwrap(partner.paragraphVoiceSettingsForTesting)
        XCTAssertEqual(kept.genre, .poem, "An unchanged answer keeps the genre")
        XCTAssertTrue(kept.isPunctuateDisabled, "An unchanged answer doesn't turn punctuation back on")
        XCTAssertEqual(kept.disabledRules, poem.disabledRules)
        XCTAssertFalse(partner.hasActiveSuggestion)
        XCTAssertEqual(harness.text, initial)
    }

    // MARK: Pause

    func testPausingTheDocumentStopsFixes() throws {
        let harness = try editor()
        harness.controller.setPartnerPaused(true)
        XCTAssertTrue(harness.coordinator.writingPartner.isPaused)
        type("so i dont know ", in: harness)
        waitForPartner(harness)
        XCTAssertEqual(harness.text, "so i dont know ")
    }

    // MARK: Paste continuation (SWA-84)

    func testPasteHTMLListOntoBulletItemContinuesImmediatelyAndUndoesInTwoSteps() throws {
        let general = UIPasteboard.general
        let saved = general.items
        defer { general.items = saved }

        let harness = try editor("- ")
        harness.textView.becomeFirstResponder()
        harness.caret(after: "- ")
        general.setItems([[
            UTType.html.identifier: Data("<ul><li>Alpha</li><li>Beta</li></ul>".utf8),
            UTType.utf8PlainText.identifier: "Alpha\nBeta",
        ]])
        harness.textView.paste(nil)
        waitForPartner(harness)
        XCTAssertEqual(harness.text, "- Alpha\n- Beta")

        let host = try XCTUnwrap(harness.coordinator.partnerHost)
        let layers = harness.coordinator.writingPartner.currentLayers(in: host).edits
        XCTAssertEqual(layers.map(\.layer), [.copyedit])

        let undoManager = try XCTUnwrap(harness.textView.undoManager)
        XCTAssertEqual(undoManager.undoActionName, WritingPartnerDefaults.formattingActionName)
        undoManager.undo()
        harness.pumpUntilStyled()
        XCTAssertEqual(harness.text, "- - Alpha\n- Beta")
        undoManager.undo()
        harness.pumpUntilStyled()
        XCTAssertEqual(harness.text, "- ")
    }

    func testPasteMultiLinePlainProseIntoOrderedListPreservesCaretAndSupportsTwoStepUndo() throws {
        let general = UIPasteboard.general
        let saved = general.items
        defer { general.items = saved }

        let initial = "1. First\n2. \n3. Fourth"
        let harness = try editor(initial)
        harness.textView.becomeFirstResponder()
        harness.caret(after: "2. ")
        general.string = "Second\nThird"
        harness.textView.paste(nil)
        waitForPartner(harness)
        XCTAssertEqual(harness.text, "1. First\n2. Second\n3. Third\n4. Fourth")
        let expectedCaret = ("1. First\n2. Second\n3. Third" as NSString).length
        XCTAssertEqual(harness.coordinator.rawRange(forStorage: harness.textView.selectedRange, in: harness.textView).location,
                       expectedCaret)

        let undoManager = try XCTUnwrap(harness.textView.undoManager)
        XCTAssertEqual(undoManager.undoActionName, WritingPartnerDefaults.formattingActionName)
        undoManager.undo()
        harness.pumpUntilStyled()
        XCTAssertEqual(harness.text, "1. First\n2. Second\nThird\n3. Fourth")
        undoManager.undo()
        harness.pumpUntilStyled()
        XCTAssertEqual(harness.text, initial)
    }

    func testPasteLeavesTextUntouchedWhenPartnerIsOffOrPaused() throws {
        let general = UIPasteboard.general
        let saved = general.items
        defer { general.items = saved }

        general.string = "one\ntwo"
        let paused = try editor("- ")
        paused.controller.setPartnerPaused(true)
        paused.caret(after: "- ")
        paused.textView.paste(nil)
        waitForPartner(paused)
        XCTAssertEqual(paused.text, "- one\ntwo")

        UserDefaults.standard.set(WritingPartnerMode.off.rawValue, forKey: WritingPartnerDefaults.mode)
        let off = try editor("- ")
        off.caret(after: "- ")
        off.textView.paste(nil)
        waitForPartner(off)
        XCTAssertEqual(off.text, "- one\ntwo")
    }

    func testSourceEditorPasteOntoListItemContinuesImmediately() throws {
        let general = UIPasteboard.general
        let saved = general.items
        defer { general.items = saved }

        let box = EditorHarness.TextBox("- ")
        let controller = IOSEditorController()
        let binding = Binding(get: { box.text }, set: { box.text = $0 })
        let hostVC = UIHostingController(rootView: SourceTextView(text: binding, controller: controller))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
        window.rootViewController = hostVC
        window.isHidden = false
        window.layoutIfNeeded()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        let tv = try XCTUnwrap(EditorHarness.find(MarkdownEditingTextView.self, in: hostVC.view))
        tv.becomeFirstResponder()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        tv.selectedRange = NSRange(location: 2, length: 0)
        general.string = "alpha\nbeta"
        tv.paste(nil)

        let deadline = Date().addingTimeInterval(10)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        while Date() < deadline, !(tv.writingPartner?.isIdle ?? true) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(box.text, "- alpha\n- beta")
    }

    // MARK: Fallback

    func testThePauseTierFallsBackToTheDeviceAndBack() async throws {
        let saved = (WritingBandleaderFactory.makePixerateBandleader, WritingBandleaderFactory.isOnDeviceAvailable,
                     WritingBandleaderFactory.makeOnDeviceBandleader)
        defer {
            WritingBandleaderFactory.makePixerateBandleader = saved.0
            WritingBandleaderFactory.isOnDeviceAvailable = saved.1
            WritingBandleaderFactory.makeOnDeviceBandleader = saved.2
        }
        let pixerate = StubBandleader(provider: .pixerate, fails: true)
        WritingBandleaderFactory.makePixerateBandleader = { pixerate }
        WritingBandleaderFactory.isOnDeviceAvailable = { true }
        WritingBandleaderFactory.makeOnDeviceBandleader = { StubBandleader(provider: .onDevice, fails: false) }
        let request = JazzTextLeadRequest(paragraph: "So I dont know")

        // The connection drops: the on-device partner takes the pause, with no error
        let offlineResult = await WritingBandleaderFactory.leadWithFallback(request: request, provider: .pixerate)
        let offline = try XCTUnwrap(offlineResult)
        XCTAssertEqual(offline.bandleader.provider, .onDevice)

        // It comes back: the next pause goes to Pixerate again, though the on-device one is active
        pixerate.fails = false
        let onlineResult = await WritingBandleaderFactory.leadWithFallback(request: request, provider: .pixerate,
                                                                           existing: offline.bandleader)
        let online = try XCTUnwrap(onlineResult)
        XCTAssertEqual(online.bandleader.provider, .pixerate)
    }

    func testPauseRequestsTimeOutQuickly() {
        // A dropped connection must reach the fallback in seconds, not URLSession's minute
        XCTAssertLessThanOrEqual(PixerateWritingBandleader.leadTimeout, 10)
        XCTAssertLessThanOrEqual(PixerateWritingBandleader.ghostwriteLeadTimeout, 10)
    }

    func testLeavingParagraphToEmptyLineTriggersPauseAndModeSwitchResets() throws {
        let suiteName = "ios-pause-empty-\(UUID().uuidString)"
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { suite.removePersistentDomain(forName: suiteName) }
        WritingPartnerDefaults.setIntroShown(true, suite)
        suite.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)

        let session = WritingPartnerSession(defaults: suite)
        let detector = WritingPauseDetector(pauseDelay: 0, clock: { Date(timeIntervalSince1970: 5000) })
        session.setPauseDetectorForTesting(detector)
        session.setBandleaderForTesting(StubBandleader(provider: .pixerate, fails: false), hasPro: true)

        let textView = MarkdownEditingTextView()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        window.addSubview(textView)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let host = IOSWritingPartnerHost(textView: textView, isStyled: false)
        var raw = "met sam today."
        host.rawText = { raw }
        host.apply = { newText, sel, _ in raw = newText; textView.selectedRange = sel }

        textView.text = raw
        textView.selectedRange = NSRange(location: (raw as NSString).length, length: 0)
        session.willType(".", inRaw: NSRange(location: (raw as NSString).length - 1, length: 0), host: host)
        session.didChange(in: host)

        raw = "met sam today.\n\n"
        textView.text = raw
        textView.selectedRange = NSRange(location: (raw as NSString).length, length: 0)
        session.didChange(in: host)

        XCTAssertTrue(detector.isScheduled)
        XCTAssertEqual(detector.checkPause()?.paragraph, "met sam today.")

        detector.noteTyping(character: 0x2E, paragraph: "met sam today.", range: NSRange(location: 0, length: 14), caret: 14)
        XCTAssertNil(detector.checkPause())
        suite.set(WritingPartnerMode.ghostwrite.rawValue, forKey: WritingPartnerDefaults.mode)
        session.modeDidChange(in: host)
        detector.noteTyping(character: 0x2E, paragraph: "met sam today.", range: NSRange(location: 0, length: 14), caret: 14)
        XCTAssertEqual(detector.checkPause()?.paragraph, "met sam today.")
    }

    // MARK: Spelling

    func testSpellingOnlyTakesCloseGuesses() {
        XCTAssertEqual(IOSWritingPartnerHost.editDistance("teh", "the"), 2)
        XCTAssertEqual(IOSWritingPartnerHost.editDistance("recieve", "receive"), 2)
        XCTAssertEqual(IOSWritingPartnerHost.editDistance("swash", "swash"), 0)
        // A name the dictionary doesn't know is far from any guess: left alone
        XCTAssertGreaterThan(IOSWritingPartnerHost.editDistance("swash", "smashed"), 2)
    }

    // MARK: Word classes

    /// `its` → `it's`, `id` → `I'd`, `ill` → `I'll` and the comma before a clause-starting "but"
    /// need NLTagger's lexical classes. The iOS Simulator gives none (Pixerate/editor#893), so those
    /// fixes are skipped there by design; on a device this fails loudly if they would be.
    func testTheTaggerGivesWordClasses() throws {
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        let text = "I think its raining but we went out"
        tagger.string = text
        var classes = 0
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .lexicalClass,
                             options: [.omitWhitespace, .omitPunctuation]) { tag, _ in
            if tag != nil { classes += 1 }
            return true
        }
        #if targetEnvironment(simulator)
        if classes == 0 {
            throw XCTSkip("NLTagger gives no word classes on the iOS Simulator: its/it's, I'd, I'll and the comma before 'but' are skipped here")
        }
        #endif
        XCTAssertGreaterThan(classes, 0, "NLTagger gave no word classes, so the partner would never fix its/it's, id/I'd or ill/I'll")
    }

    // MARK: FormattingVoice (#113)

    func testFormattingVoiceTidiesBlockAfterCaretLeaves() throws {
        let harness = try editor()
        harness.textView.becomeFirstResponder()
        type("#Heading", in: harness)
        waitForPartner(harness)
        // Untouched while the caret is still in the block
        XCTAssertEqual(harness.text, "#Heading")

        // End on the partner's tidy: typing from code after it isn't undoable and clears the
        // undo history (GOTCHAS #68)
        type("\n\n", in: harness)
        waitForPartner(harness)
        XCTAssertEqual(harness.text, "# Heading\n\n")

        let undoManager = try XCTUnwrap(harness.textView.undoManager)
        XCTAssertTrue(undoManager.canUndo)
        XCTAssertEqual(undoManager.undoActionName, "Formatting")
        undoManager.undo()
        harness.pump(0.2)
        XCTAssertEqual(harness.text, "#Heading\n\n")
        XCTAssertEqual(harness.coordinator.rawRange(forStorage: harness.textView.selectedRange, in: harness.textView).location,
                       (harness.text as NSString).length)
    }

    // MARK: Undo isolation

    func testUndoIsolatesPunctuationStepFromSurroundingUndoableEdits() throws {
        let harness = try editor()
        harness.textView.becomeFirstResponder()
        typeUndoably("dont ", in: harness.textView)
        harness.pumpUntilStyled()
        waitForPartner(harness)
        XCTAssertEqual(harness.text, "Don't ")

        // The keyboard bar's undoable path: Edit Text restyles in the same step, so the typing
        // stays undoable (a plain replace from code is cleared by the restyle, GOTCHAS #68)
        for character in "next" { harness.textView.typeFromBar(String(character)) }
        harness.pumpUntilStyled()
        waitForPartner(harness)
        XCTAssertEqual(harness.text, "Don't next")

        let undoManager = try XCTUnwrap(harness.textView.undoManager)
        XCTAssertTrue(undoManager.canUndo)
        undoManager.undo()
        harness.pump(0.2)
        XCTAssertEqual(harness.text, "Don't ")

        XCTAssertTrue(undoManager.canUndo)
        XCTAssertEqual(undoManager.undoActionName, WritingPartnerDefaults.actionName)
        undoManager.undo()
        harness.pump(0.2)
        // Typing after the fix kept it, so this is a plain undo: UIKit selects the restored text
        // rather than the partner putting the caret back
        XCTAssertEqual(harness.text, "dont ")
    }

    // MARK: SourceTextView parity

    func testSourceTextViewFixesPunctuationAndTidiesOnCaretExit() throws {
        let harness = try SourceEditorHarness()
        defer { harness.tearDown() }
        harness.textView.becomeFirstResponder()

        harness.type("so i dont know ")
        harness.waitForPartner()
        XCTAssertEqual(harness.text, "So I don't know ")

        // Like the Edit Text test: the blocks the caret has left are tidied once the partner has
        // had its turn (typed on without a pause, the changed range grows into the next block).
        // The sentence's trailing space goes too.
        harness.type("\n\n#Heading\n\n")
        harness.waitForPartner()
        XCTAssertEqual(harness.text, "So I don't know\n\n# Heading\n\n")

        harness.type("Body")
        harness.waitForPartner()
        XCTAssertEqual(harness.text, "So I don't know\n\n# Heading\n\nBody")
    }

    func testSourceTextViewIgnoresExternalSwiftUIUpdates() throws {
        let harness = try SourceEditorHarness("#Heading\n\nBody")
        defer { harness.tearDown() }
        harness.box.text = "#Heading\n\nBody updated"
        harness.host.rootView = SourceTextView(
            text: Binding(get: { harness.box.text }, set: { harness.box.text = $0 }),
            controller: harness.controller
        )
        harness.pump(0.2)
        harness.waitForPartner()
        XCTAssertEqual(harness.text, "#Heading\n\nBody updated")
    }

    func testProperCapitalsTypingUndoAndPauseMarks() throws {
        let harness = try editor()
        harness.textView.becomeFirstResponder()

        type("meet on monday ", in: harness)
        waitForPartner(harness)
        XCTAssertEqual(harness.text, "Meet on Monday ")

        harness.textView.undoManager?.undo()
        harness.pump(0.15)
        waitForPartner(harness)
        XCTAssertEqual(harness.text, "Meet on monday ")
        let stats = WritingPartnerStats.load(UserDefaults.standard)
        XCTAssertEqual(stats.weight(.properCapitals), 0.5, accuracy: 0.001)

        // Pause-tier proper noun marks using injected tagger (works deterministically on Simulator).
        // With no pause provider the local proper-capitals pass runs synchronously; with Apple
        // Intelligence available on the runner it would wait on an on-device request instead.
        let savedAvailability = (WritingBandleaderFactory.isPixerateAvailable, WritingBandleaderFactory.isOnDeviceAvailable)
        defer {
            WritingBandleaderFactory.isPixerateAvailable = savedAvailability.0
            WritingBandleaderFactory.isOnDeviceAvailable = savedAvailability.1
        }
        WritingBandleaderFactory.isPixerateAvailable = { false }
        WritingBandleaderFactory.isOnDeviceAvailable = { false }
        let pauseHarness = try editor("I visited paris yesterday.")
        let host = try XCTUnwrap(pauseHarness.coordinator.partnerHost)
        pauseHarness.coordinator.writingPartner.properCapitalsNameTaggerForTesting = { text in
            let ns = text as NSString
            let r = ns.range(of: "paris")
            return r.location == NSNotFound ? [] : [(r, .placeName)]
        }
        let detector = WritingPauseDetector(pauseDelay: 0)
        detector.noteTyping(
            character: 0x2E,
            paragraph: pauseHarness.text,
            range: NSRange(location: 0, length: (pauseHarness.text as NSString).length),
            caret: (pauseHarness.text as NSString).length,
            enterEndedSentence: false
        )
        pauseHarness.coordinator.writingPartner.setPauseDetectorForTesting(detector)
        pauseHarness.coordinator.writingPartner.triggerPauseCheckForTesting(in: host)
        pauseHarness.pump(0.1)
        XCTAssertEqual(pauseHarness.coordinator.writingPartner.marks.map(\.original), ["paris"])

        // Typing a second lowercase occurrence clears the mark automatically
        pauseHarness.textView.selectedRange = NSRange(location: (pauseHarness.text as NSString).length, length: 0)
        type(" Love paris ", in: pauseHarness)
        waitForPartner(pauseHarness)
        XCTAssertTrue(pauseHarness.coordinator.writingPartner.marks.isEmpty)
    }

    func testProperCapitalsNLTaggerOnDevice() throws {
        let sample = "I flew to paris to meet sarah."
        let nlTags = ProperCapitals.defaultNameTagger(sample)
        let hasNameTag = nlTags.contains { $0.tag == .placeName || $0.tag == .personalName }
        try XCTSkipUnless(hasNameTag, "NLTagger .nameType returns no tags on this Simulator (GOTCHAS #102)")
        let edits = ProperCapitals.pauseEdits(
            paragraph: sample,
            paragraphRange: NSRange(location: 0, length: (sample as NSString).length),
            documentText: sample,
            caret: (sample as NSString).length,
            flavor: .github,
            mode: .copyedit
        )
        XCTAssertFalse(edits.isEmpty)
    }

    /// Types `string` through `UITextInput.replace(_:withText:)` so UIKit registers an undoable edit.
    private func typeUndoably(_ string: String, in textView: MarkdownEditingTextView) {
        for character in string {
            let chunk = String(character)
            let selected = textView.selectedRange
            if textView.delegate?.textView?(textView, shouldChangeTextIn: selected, replacementText: chunk) ?? true,
               let range = textView.selectedTextRange {
                textView.replace(range, withText: chunk)
            }
        }
    }

    // MARK: Reading (READING_AND_WRITING_PLAN.md, PR 9)

    /// An editor whose document is being read, with the partner's introduction not yet answered.
    private func readingEditor(_ markdown: String) throws -> (EditorHarness, DocumentActivityModel) {
        WritingPartnerDefaults.setIntroShown(false)
        let harness = try editor(markdown)
        let model = DocumentActivityModel(startingIn: .reading)
        harness.controller.activity = model
        harness.pump()
        return (harness, model)
    }

    func testExternalReloadWhileReadingShowsNoIntroduction() throws {
        let (harness, model) = try readingEditor("so i dont know")
        // Another app (or iCloud) changes the file, and the document screen hands the editor the new text
        harness.box.text = "so i dont know what changed"
        let box = harness.box
        harness.host.rootView = StyledTextView(text: Binding(get: { box.text }, set: { box.text = $0 }),
                                               controller: harness.controller, flavor: .github, baseURL: nil)
        harness.pump(0.3)
        waitForPartner(harness)
        XCTAssertEqual(harness.storage.string, "so i dont know what changed")
        XCTAssertFalse(model.isWriting)
        XCTAssertFalse(harness.coordinator.writingPartner.hasActiveIntroduction)
        XCTAssertFalse(WritingPartnerDefaults.introShown())
        XCTAssertEqual(harness.text, "so i dont know what changed", "the partner left the reloaded text alone")
    }

    func testAgentEditDoesNotIntroduceThePartnerButTheFirstTypedEditDoes() throws {
        let (harness, model) = try readingEditor("so i dont know")
        let host = try XCTUnwrap(harness.coordinator.partnerHost)
        // An agent's edit moves the document into writing (as on the Mac), then lands without typing
        XCTAssertTrue(model.enterWriting(.agentEdit))
        let target = WritingPartnerTarget(host: host)
        target.commitAgentEdit(in: NSRange(location: 0, length: 2), with: "and", actionName: "Agent Edit")
        harness.pumpUntilStyled()
        XCTAssertEqual(harness.text, "and i dont know")
        XCTAssertFalse(harness.coordinator.writingPartner.hasActiveIntroduction, "an agent's edit isn't the person's first edit")
        // The person's own first keystroke introduces the partner
        harness.textView.becomeFirstResponder()
        harness.select(raw: NSRange(location: (harness.text as NSString).length, length: 0))
        harness.type(" ")
        XCTAssertTrue(harness.coordinator.writingPartner.hasActiveIntroduction)
        _ = harness.coordinator.writingPartner.dismissIntroduction()
    }

    func testTheModelWarmsOnEnteringWritingNotOnOpeningToRead() throws {
        let harness = try editor("Hello world. This is a document.")
        let stub = StubWritingBandleader(handler: { _ in nil })
        let saved = WritingBandleaderFactory.overrideBandleader
        WritingBandleaderFactory.overrideBandleader = stub
        defer { WritingBandleaderFactory.overrideBandleader = saved }
        // Opening the document to read it, and the scene coming to the front while it's read
        let model = DocumentActivityModel(startingIn: .reading)
        harness.controller.activity = model
        harness.controller.prewarmWritingPartner()
        harness.pump()
        XCTAssertEqual(stub.prewarmCount, 0, "opening a document to read it doesn't warm the model")
        model.enterWriting(.caret)
        harness.pump()
        XCTAssertEqual(stub.prewarmCount, 1, "entering writing warms the model once")
    }

    // MARK: Pre-warm (SWA-43)

    func testPrewarmBandleaderIfNeededEligibilityAndLifecycle() {
        let suiteName = "WritingPartnerPrewarmTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        WritingPartnerDefaults.setIntroShown(true, defaults)
        defaults.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)

        // The provider isn't a setting: it follows what's available (Pixerate when signed in,
        // otherwise on-device)
        let saved = (WritingBandleaderFactory.makeOnDeviceBandleader, WritingBandleaderFactory.isPixerateAvailable,
                     WritingBandleaderFactory.isOnDeviceAvailable)
        defer {
            WritingBandleaderFactory.makeOnDeviceBandleader = saved.0
            WritingBandleaderFactory.isPixerateAvailable = saved.1
            WritingBandleaderFactory.isOnDeviceAvailable = saved.2
        }
        WritingBandleaderFactory.isPixerateAvailable = { false }
        WritingBandleaderFactory.isOnDeviceAvailable = { true }

        let stub = StubBandleader(provider: .onDevice, fails: false)
        WritingBandleaderFactory.makeOnDeviceBandleader = { stub }

        let textView = MarkdownEditingTextView()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        window.addSubview(textView)
        let host = IOSWritingPartnerHost(textView: textView, isStyled: false)
        host.rawText = { "Hello world." }

        let session = WritingPartnerSession(defaults: defaults)
        session.prewarmBandleaderIfNeeded(in: host)
        XCTAssertEqual(stub.prewarmCount, 1, "Pre-warms when on-device is primary, editable, and intro is shown")
        XCTAssertTrue((session.activeBandleaderForTesting as AnyObject) === stub)

        // documentDidChange resets and allows re-warming
        session.documentDidChange()
        XCTAssertNil(session.activeBandleaderForTesting)
        session.prewarmBandleaderIfNeeded(in: host)
        XCTAssertEqual(stub.prewarmCount, 2, "Re-warms after documentDidChange()")

        // Does not pre-warm when mode is .off
        session.resetBandleaderSession()
        defaults.set(WritingPartnerMode.off.rawValue, forKey: WritingPartnerDefaults.mode)
        session.prewarmBandleaderIfNeeded(in: host)
        XCTAssertEqual(stub.prewarmCount, 2)

        // Does not pre-warm when paused
        defaults.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)
        session.setPaused(true, in: host)
        session.prewarmBandleaderIfNeeded(in: host)
        XCTAssertEqual(stub.prewarmCount, 2)
        session.setPaused(false, in: host)
        XCTAssertEqual(stub.prewarmCount, 3, "Unpausing pre-warms")

        // Pre-warms the on-device model when Pixerate is primary too: they answer a pause together
        session.resetBandleaderSession()
        WritingBandleaderFactory.isPixerateAvailable = { true }
        session.prewarmBandleaderIfNeeded(in: host)
        XCTAssertEqual(stub.prewarmCount, 4)

        // Does not pre-warm before first-run intro is answered
        WritingBandleaderFactory.isPixerateAvailable = { false }
        WritingPartnerDefaults.setIntroShown(false, defaults)
        session.prewarmBandleaderIfNeeded(in: host)
        XCTAssertEqual(stub.prewarmCount, 4)
        session.chooseIntroductionMode(.copyedit, in: host)
        XCTAssertEqual(stub.prewarmCount, 5, "Answering intro with Copyedit pre-warms")

        // Does not pre-warm when host is not editable
        session.resetBandleaderSession()
        textView.isEditable = false
        session.prewarmBandleaderIfNeeded(in: host)
        XCTAssertEqual(stub.prewarmCount, 5)
    }

    // MARK: Unmatched Quotes & Brackets (#267)

    func testUnmatchedQuoteMarksOpenerAndAcceptsAtSentenceEnd() throws {
        let initial = "He said \"I'll be there."
        let harness = try editor(initial)
        let host = try XCTUnwrap(harness.coordinator.partnerHost)
        let partner = harness.coordinator.writingPartner
        partner.setBandleaderForTesting(nil)
        harness.caret(after: initial)

        partner.triggerPauseCheckForTesting(in: host)
        waitForPartner(harness)

        XCTAssertEqual(harness.text, initial, "Never auto-edits on pause")
        XCTAssertEqual(partner.marks.count, 1)
        XCTAssertEqual(partner.marks.first?.range, NSRange(location: 8, length: 1))
        XCTAssertEqual(partner.marks.first?.closingMark, "\"")

        XCTAssertTrue(partner.reviewMarks(in: host))
        XCTAssertTrue(harness.textView.acceptPartnerSuggestionAtCaret())
        waitForPartner(harness)
        XCTAssertEqual(harness.text, "He said \"I'll be there.\"")
        XCTAssertTrue(partner.marks.isEmpty)
    }

    func testTappingAMarkOpensItsChoicesWithoutChangingTheText() throws {
        let initial = "He said \"I'll be there."
        let harness = try editor(initial)
        let host = try XCTUnwrap(harness.coordinator.partnerHost)
        let partner = harness.coordinator.writingPartner
        partner.setBandleaderForTesting(nil)
        harness.caret(after: initial)
        partner.triggerPauseCheckForTesting(in: host)
        waitForPartner(harness)
        let mark = try XCTUnwrap(partner.marks.first)

        // A tap on the mark: the caret goes there (as UIKit's tap would put it) and the choices open
        let rect = try XCTUnwrap(host.partnerRects(forRaw: mark.range).first)
        harness.textView.selectedRange = NSRange(location: mark.range.location, length: 0)
        XCTAssertTrue(harness.textView.showPartnerChoices(at: CGPoint(x: rect.midX, y: rect.midY)))
        harness.pump(0.1)
        XCTAssertEqual(harness.text, initial, "A tap never applies the fix")
        let choices = try XCTUnwrap(partner.shownChoices)
        XCTAssertEqual(choices.items.map(\.action), [.use(0), .keep])
        let overlay = try XCTUnwrap(host.existingOverlay)
        let callout = try XCTUnwrap(overlay.choicesView)
        XCTAssertFalse(callout.frame.intersects(rect), "The choices sit beside the mark, not on it")

        // Choosing applies it, and the choices close
        partner.choose(.use(0), in: host)
        waitForPartner(harness)
        XCTAssertEqual(harness.text, "He said \"I'll be there.\"")
        XCTAssertNil(overlay.choicesView)
        XCTAssertTrue(partner.marks.isEmpty)
    }

    func testThePauseReminderWaitsForRepeatedUndos() throws {
        WritingPartnerDefaults.setUndoReminderShown(false, .standard)
        let harness = try editor()
        harness.textView.becomeFirstResponder()
        let partner = harness.coordinator.writingPartner
        type("so i ", in: harness)
        waitForPartner(harness)
        harness.textView.undoManager?.undo()
        harness.pump(0.15)
        XCTAssertFalse(partner.hasActiveUndoReminder, "One undo is a word put back, not churn")
        XCTAssertFalse(WritingPartnerDefaults.undoReminderShown(.standard), "Not marked shown until it shows")
        harness.textView.undoManager?.redo()
        harness.pump(0.15)
        harness.textView.undoManager?.undo()
        harness.pump(0.15)
        XCTAssertTrue(partner.hasActiveUndoReminder, "Back and forth three times within two minutes brings it")
        XCTAssertTrue(WritingPartnerDefaults.undoReminderShown(.standard))
    }

    func testMultiParagraphQuotationClearsPriorParagraphMark() throws {
        let initial = "\"Para 1.\n\n\"Para 2."
        let harness = try editor(initial)
        let host = try XCTUnwrap(harness.coordinator.partnerHost)
        let partner = harness.coordinator.writingPartner
        partner.setBandleaderForTesting(nil)
        harness.caret(after: initial)

        partner.triggerPauseCheckForTesting(in: host)
        waitForPartner(harness)

        XCTAssertEqual(partner.marks.map(\.range.location), [10])
    }

    func testGhostwriteSurvivesLapsedProAndResumes() {
        let suite = "ios-ghostwrite-pro-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let saved = WritingBandleaderFactory.isPixerateAvailable
        defer {
            WritingBandleaderFactory.isPixerateAvailable = saved
            defaults.removePersistentDomain(forName: suite)
        }

        defaults.set(WritingPartnerMode.ghostwrite.rawValue, forKey: WritingPartnerDefaults.mode)
        WritingBandleaderFactory.isPixerateAvailable = { false }
        XCTAssertEqual(WritingPartnerDefaults.mode(defaults), .copyedit)
        XCTAssertEqual(WritingPartnerDefaults.storedMode(defaults), .ghostwrite)
        XCTAssertEqual(defaults.string(forKey: WritingPartnerDefaults.mode), WritingPartnerMode.ghostwrite.rawValue)

        WritingBandleaderFactory.isPixerateAvailable = { true }
        XCTAssertEqual(WritingPartnerDefaults.mode(defaults), .ghostwrite)
    }

    func testEffectiveModeAndProGatingPreserveStoredGhostwrite() {
        let suiteName = "swashiostests-pro-gating-\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: suiteName)!
        defer { suite.removePersistentDomain(forName: suiteName) }

        suite.set(WritingPartnerMode.ghostwrite.rawValue, forKey: WritingPartnerDefaults.mode)
        XCTAssertEqual(WritingPartnerDefaults.effectiveMode(suite, hasPro: false), .copyedit)
        XCTAssertEqual(WritingPartnerDefaults.storedMode(suite), .ghostwrite)
        XCTAssertEqual(WritingPartnerDefaults.effectiveMode(suite, hasPro: true), .ghostwrite)

        let freeBridge = WritingPartnerProBridge(isSubscribed: false, hasLoadedEntitlements: true)
        suite.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)
        var paywallCount = 0
        XCTAssertFalse(freeBridge.selectMode(.ghostwrite, defaults: suite) { paywallCount += 1 })
        XCTAssertEqual(paywallCount, 1)
        XCTAssertEqual(WritingPartnerDefaults.storedMode(suite), .copyedit)

        let proBridge = WritingPartnerProBridge(isSubscribed: true, hasLoadedEntitlements: true)
        XCTAssertTrue(proBridge.selectMode(.ghostwrite, defaults: suite) { paywallCount += 1 })
        XCTAssertEqual(paywallCount, 1)
        XCTAssertEqual(WritingPartnerDefaults.storedMode(suite), .ghostwrite)
    }

    func testSwitchingToOffCancelsPendingPauseRequestImmediately() throws {
        let harness = try editor()
        harness.textView.becomeFirstResponder()
        let stub = StubBandleader(provider: .onDevice, fails: false)
        harness.coordinator.writingPartner.setBandleaderForTesting(stub)
        defer { harness.coordinator.writingPartner.setBandleaderForTesting(nil) }
        UserDefaults.standard.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)

        type("Hello world.", in: harness)
        XCTAssertFalse(harness.coordinator.writingPartner.isIdle,
                       "Typing a sentence with an active bandleader schedules a pause check")

        UserDefaults.standard.set(WritingPartnerMode.off.rawValue, forKey: WritingPartnerDefaults.mode)
        XCTAssertTrue(harness.coordinator.writingPartner.isIdle,
                      "Switching mode to Off cancels any pending pause request immediately")
    }

    // MARK: Commas (Pixerate/Swash#503)

    private func replaceAsKeyboard(_ range: NSRange, with replacement: String, in harness: EditorHarness) {
        let storageRange = harness.coordinator.storageRange(forRaw: range, in: harness.textView)
        let allowed = harness.textView.delegate?.textView?(harness.textView, shouldChangeTextIn: storageRange, replacementText: replacement) ?? true
        guard allowed,
              let start = harness.textView.position(from: harness.textView.beginningOfDocument, offset: storageRange.location),
              let end = harness.textView.position(from: start, offset: storageRange.length),
              let textRange = harness.textView.textRange(from: start, to: end) else { return }
        harness.textView.replace(textRange, withText: replacement)
        harness.pumpUntilStyled()
    }

    private func replaceAsKeyboard(_ range: NSRange, with replacement: String, in harness: SourceEditorHarness) {
        let allowed = harness.textView.delegate?.textView?(harness.textView, shouldChangeTextIn: range, replacementText: replacement) ?? true
        guard allowed,
              let start = harness.textView.position(from: harness.textView.beginningOfDocument, offset: range.location),
              let end = harness.textView.position(from: start, offset: range.length),
              let textRange = harness.textView.textRange(from: start, to: end) else { return }
        harness.textView.replace(textRange, withText: replacement)
        harness.pump(0.05)
    }

    func testQuickTypeAndAutocorrectCommas() throws {
        // 1. Tapped QuickType completion with trailing space ("However th" -> "However the ")
        do {
            let harness = try editor()
            harness.textView.becomeFirstResponder()
            type("However th", in: harness)
            replaceAsKeyboard(NSRange(location: 8, length: 2), with: "the ", in: harness)
            waitForPartner(harness)
            XCTAssertEqual(harness.text, "However, the ", "tapped QuickType completion with trailing space should insert opening comma")
        }

        // 2. Tapped QuickType next-word suggestion with trailing space ("Yes " + "that's ", and "Hi Sam " + "how ")
        do {
            let harness = try editor()
            harness.textView.becomeFirstResponder()
            type("Yes ", in: harness)
            replaceAsKeyboard(NSRange(location: 4, length: 0), with: "that's ", in: harness)
            waitForPartner(harness)
            XCTAssertEqual(harness.text, "Yes, that's ", "tapped QuickType next-word suggestion should insert opening comma")
        }
        do {
            let harness = try editor()
            harness.textView.becomeFirstResponder()
            type("Hi Sam ", in: harness)
            replaceAsKeyboard(NSRange(location: 7, length: 0), with: "how ", in: harness)
            waitForPartner(harness)
            XCTAssertEqual(harness.text, "Hi, Sam how ", "tapped QuickType next-word suggestion should insert greeting comma")
        }

        // 3. Autocorrection on space ("However teh" -> "However the ")
        do {
            let harness = try editor()
            harness.textView.becomeFirstResponder()
            type("However teh", in: harness)
            replaceAsKeyboard(NSRange(location: 8, length: 3), with: "the ", in: harness)
            waitForPartner(harness)
            XCTAssertEqual(harness.text, "However, the ", "autocorrection on space should insert opening comma")
        }

        // 4. Space typed after tapped QuickType suggestion without trailing space ("However th" -> "However the", then " ")
        do {
            let harness = try editor()
            harness.textView.becomeFirstResponder()
            type("However th", in: harness)
            replaceAsKeyboard(NSRange(location: 8, length: 2), with: "the", in: harness)
            harness.type(" ")
            waitForPartner(harness)
            XCTAssertEqual(harness.text, "However, the ", "space typed after QuickType suggestion should insert opening comma")
        }
    }

    func testQuickTypeUndoSourceParityAndExclusions() throws {
        // Undo after QuickType comma takes back ONLY the comma as its own step
        do {
            let harness = try editor()
            harness.textView.becomeFirstResponder()
            type("However th", in: harness)
            replaceAsKeyboard(NSRange(location: 8, length: 2), with: "the ", in: harness)
            waitForPartner(harness)
            XCTAssertEqual(harness.text, "However, the ")

            let undoManager = try XCTUnwrap(harness.textView.undoManager)
            XCTAssertTrue(undoManager.canUndo)
            XCTAssertEqual(undoManager.undoActionName, WritingPartnerDefaults.actionName)
            undoManager.undo()
            harness.pump(0.2)
            XCTAssertEqual(harness.text, "However the ", "undo should revert only the comma, leaving the accepted QuickType word")
        }

        // SourceTextView parity for QuickType completion
        do {
            let source = try SourceEditorHarness()
            defer { source.tearDown() }
            source.textView.becomeFirstResponder()
            source.type("However th")
            replaceAsKeyboard(NSRange(location: 8, length: 2), with: "the ", in: source)
            source.waitForPartner()
            XCTAssertEqual(source.text, "However, the ")
        }

        // Paste must not trigger comma insertion
        do {
            let general = UIPasteboard.general
            let saved = general.items
            defer { general.items = saved }
            general.setItems([[UTType.utf8PlainText.identifier: "However the "]])
            let harness = try editor()
            harness.textView.becomeFirstResponder()
            harness.textView.paste(nil)
            harness.pumpUntilStyled()
            waitForPartner(harness)
            XCTAssertEqual(harness.text, "However the ", "pasted text must not trigger as-you-type comma insertion")
        }

        // Swash's own edit (isApplyingEdit) must not trigger comma insertion
        do {
            let harness = try editor("However th")
            harness.textView.becomeFirstResponder()
            harness.textView.replaceUndoably(NSRange(location: 8, length: 2), with: "the ", actionName: "Swash Edit")
            harness.pumpUntilStyled()
            waitForPartner(harness)
            XCTAssertEqual(harness.text, "However the ", "Swash's own edits must not trigger comma insertion")
        }

        // Dictation must not record a boundary
        do {
            let harness = try editor("However th")
            harness.textView.becomeFirstResponder()
            let realHost = try XCTUnwrap(harness.coordinator.partnerHost)
            let dictatingHost = DictatingHost(wrapping: realHost)
            let session = harness.coordinator.writingPartner
            session.willType("the ", inRaw: NSRange(location: 8, length: 2), host: dictatingHost)
            harness.textView.replaceUndoably(NSRange(location: 8, length: 2), with: "the ", actionName: "Dictation")
            session.didChange(in: dictatingHost)
            waitForPartner(harness)
            XCTAssertEqual(harness.text, "However the ", "dictation must not trigger as-you-type comma insertion")
        }
    }

    func testInsertsOpeningAndGreetingCommasAsYouTypeWithAndWithoutPro() throws {
        let savedPixerate = WritingBandleaderFactory.isPixerateAvailable
        let savedOnDevice = WritingBandleaderFactory.isOnDeviceAvailable
        defer {
            WritingBandleaderFactory.isPixerateAvailable = savedPixerate
            WritingBandleaderFactory.isOnDeviceAvailable = savedOnDevice
        }

        let cases: [(input: String, expected: String, undoInput: String, undoExpected: String, rule: PunctuationRule)] = [
            ("Yes that's right ", "Yes, that's right ", "Yes that's ", "Yes, that's ", .openingComma),
            ("However the plan failed ", "However, the plan failed ", "However the ", "However, the ", .openingComma),
            ("Hi Sam how are you ", "Hi, Sam how are you ", "Hi Sam how ", "Hi, Sam how ", .greetingComma)
        ]

        // 1. With Pro (Pixerate available, on-device off)
        WritingBandleaderFactory.isPixerateAvailable = { true }
        WritingBandleaderFactory.isOnDeviceAvailable = { false }
        WritingBandleaderFactory.isCopyeditAvailable = { true }

        for entry in cases {
            let harness = try editor()
            harness.textView.becomeFirstResponder()
            type(entry.input, in: harness)
            waitForPartner(harness)
            XCTAssertEqual(harness.text, entry.expected)
            XCTAssertEqual(
                harness.coordinator.rawRange(forStorage: harness.textView.selectedRange, in: harness.textView).location,
                (harness.text as NSString).length,
                "caret should stay at end (+1 shift after comma)"
            )

            // Undo tested on a fix-ending sequence (programmatic typing after a fix resets UIKit undo)
            UserDefaults.standard.removeObject(forKey: WritingPartnerDefaults.stats)
            let undoHarness = try editor()
            undoHarness.textView.becomeFirstResponder()
            type(entry.undoInput, in: undoHarness)
            waitForPartner(undoHarness)
            XCTAssertEqual(undoHarness.text, entry.undoExpected)
            let undoManager = try XCTUnwrap(undoHarness.textView.undoManager)
            undoManager.undo()
            undoHarness.pump(0.2)
            XCTAssertEqual(undoHarness.text, entry.undoInput)
            let stats = WritingPartnerStats.load(voice: .punctuate)
            XCTAssertLessThan(stats.weight(entry.rule), 1.0, "undo should record against \(entry.rule)")

            let source = try SourceEditorHarness()
            defer { source.tearDown() }
            source.textView.becomeFirstResponder()
            source.type(entry.input)
            source.waitForPartner()
            XCTAssertEqual(source.text, entry.expected)
        }

        // 2. Without Pro (Apple Intelligence available)
        WritingBandleaderFactory.isPixerateAvailable = { false }
        WritingBandleaderFactory.isOnDeviceAvailable = { true }
        WritingBandleaderFactory.isCopyeditAvailable = { true }
        do {
            let harness = try editor()
            harness.textView.becomeFirstResponder()
            XCTAssertEqual(WritingPartnerDefaults.mode(), .copyedit)
            type("Yes that's right ", in: harness)
            waitForPartner(harness)
            XCTAssertEqual(harness.text, "Yes, that's right ")
        }

        // 3. Neither Pro nor Apple Intelligence: effectiveMode is .off and leaves text untouched
        WritingBandleaderFactory.isPixerateAvailable = { false }
        WritingBandleaderFactory.isOnDeviceAvailable = { false }
        WritingBandleaderFactory.isCopyeditAvailable = { false }
        do {
            let harness = try editor()
            harness.textView.becomeFirstResponder()
            XCTAssertEqual(WritingPartnerDefaults.mode(), .off)
            type("Yes that's right ", in: harness)
            waitForPartner(harness)
            XCTAssertEqual(harness.text, "Yes that's right ")
        }
    }

    func testInsertsClauseCommasAsYouTypeThroughSession() throws {
        let cases: [(input: String, expected: String)] = [
            ("It works but he left ", "It works, but he left "),
            ("I finished the early draft and I sent ", "I finished the early draft, and I sent ")
        ]
        for entry in cases {
            let harness = try editor()
            harness.coordinator.writingPartner.partner = TaggedPunctuateVoice()
            harness.textView.becomeFirstResponder()
            type(entry.input, in: harness)
            waitForPartner(harness)
            XCTAssertEqual(harness.text, entry.expected)
            XCTAssertEqual(
                harness.coordinator.rawRange(forStorage: harness.textView.selectedRange, in: harness.textView).location,
                (harness.text as NSString).length
            )
            let host = try XCTUnwrap(harness.coordinator.partnerHost)
            let layers = harness.coordinator.writingPartner.currentLayers(in: host)
            XCTAssertTrue(layers.edits.contains { $0.layer == .copyedit && $0.replacement.contains(",") })
        }
    }

    func testInsertsClauseCommasWithDefaultTaggerOnDevice() throws {
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        let probe = "It works but it's slow"
        tagger.string = probe
        var classes = 0
        tagger.enumerateTags(in: probe.startIndex..<probe.endIndex, unit: .word, scheme: .lexicalClass,
                             options: [.omitWhitespace, .omitPunctuation]) { tag, _ in
            if tag != nil { classes += 1 }
            return true
        }
        #if targetEnvironment(simulator)
        if classes == 0 {
            throw XCTSkip("NLTagger gives no word classes on the iOS Simulator (GOTCHAS #102)")
        }
        #endif
        let harness = try editor()
        harness.textView.becomeFirstResponder()
        type("It works but it's slow ", in: harness)
        waitForPartner(harness)
        XCTAssertEqual(harness.text, "It works, but it's slow ")
    }

    func testPauseAppliesPunctuationAndCommaFixesWithProAndWithoutPro() async throws {
        let saved = (
            WritingBandleaderFactory.isPixerateAvailable,
            WritingBandleaderFactory.isOnDeviceAvailable,
            WritingBandleaderFactory.makePixerateBandleader,
            WritingBandleaderFactory.makeOnDeviceBandleader
        )
        defer {
            WritingBandleaderFactory.isPixerateAvailable = saved.0
            WritingBandleaderFactory.isOnDeviceAvailable = saved.1
            WritingBandleaderFactory.makePixerateBandleader = saved.2
            WritingBandleaderFactory.makeOnDeviceBandleader = saved.3
        }

        // 1. With Pro: Pixerate returns a .punctuation comma-splice fix
        WritingBandleaderFactory.isPixerateAvailable = { true }
        WritingBandleaderFactory.isOnDeviceAvailable = { false }
        let pixerateFix = JazzTextLeadResponse(
            genre: .prose,
            palette: [],
            suggestions: [
                JazzTextSuggestion(
                    id: "s1",
                    kind: .punctuation,
                    range: JazzTextRange(start: 11, end: 13),
                    replacement: ", so ",
                    why: "Comma splice",
                    confidence: 0.95
                )
            ],
            why: "Punctuation fix"
        )
        WritingBandleaderFactory.makePixerateBandleader = {
            FixedResponseBandleader(provider: .pixerate, response: pixerateFix)
        }
        let proResult = await WritingBandleaderFactory.leadWithFallback(
            request: JazzTextLeadRequest(paragraph: "It was late, we went home."),
            provider: .pixerate
        )
        XCTAssertEqual(proResult?.response.suggestions.first?.kind, .punctuation)
        XCTAssertEqual(proResult?.response.suggestions.first?.replacement, ", so ")

        // 2. With Pro + unchanged Pixerate + on-device RunOnPunctuation fix: merges on-device copyedit
        WritingBandleaderFactory.isOnDeviceAvailable = { true }
        let unchangedPixerate = JazzTextLeadResponse(
            genre: .prose,
            palette: [],
            suggestions: [],
            why: "Unchanged",
            unchanged: true
        )
        let onDeviceFix = JazzTextLeadResponse(
            genre: .prose,
            palette: [],
            suggestions: [
                JazzTextSuggestion(
                    id: "\(JazzTextSuggestion.onDeviceIdPrefix)runon-1",
                    kind: .punctuation,
                    range: JazzTextRange(start: 11, end: 13),
                    replacement: ", so ",
                    why: "Run-on sentence",
                    confidence: 0.92
                )
            ],
            why: "On-device copyedit"
        )
        WritingBandleaderFactory.makePixerateBandleader = {
            FixedResponseBandleader(provider: .pixerate, response: unchangedPixerate)
        }
        WritingBandleaderFactory.makeOnDeviceBandleader = {
            FixedResponseBandleader(provider: .onDevice, response: onDeviceFix)
        }
        let merged = await WritingBandleaderFactory.leadWithFallback(
            request: JazzTextLeadRequest(paragraph: "It was late, we went home.", acceptsUnchanged: true),
            provider: .pixerate
        )
        XCTAssertEqual(merged?.response.suggestions.count, 1)
        XCTAssertEqual(merged?.response.suggestions.first?.kind, .punctuation)

        // 3. Without Pro: medium-confidence .punctuation suggestion is offered as an edit/mark, not auto-applied
        WritingBandleaderFactory.isPixerateAvailable = { false }
        WritingBandleaderFactory.isOnDeviceAvailable = { true }
        let medium = JazzTextLeadResponse(
            genre: .prose,
            palette: [],
            suggestions: [
                JazzTextSuggestion(
                    id: "\(JazzTextSuggestion.onDeviceIdPrefix)runon-med",
                    kind: .punctuation,
                    range: JazzTextRange(start: 7, end: 14),
                    replacement: "late, we",
                    why: "Possible run-on",
                    confidence: 0.65
                )
            ],
            why: "Medium confidence"
        )
        let plan = BandleaderSuggestionPlanner.plan(
            response: medium,
            paragraph: "It was late we went home.",
            paragraphRange: NSRange(location: 0, length: 25),
            documentText: "It was late we went home.",
            mode: .copyedit,
            isRuleActive: { _ in true },
            memory: BandleaderSessionMemory()
        )
        XCTAssertTrue(plan.automaticEdits.isEmpty, "medium-confidence suggestion should not auto-apply")
        XCTAssertEqual(plan.offeredEdits.count, 1, "medium-confidence suggestion should be offered as an edit/mark")
    }

    func testIOSAppDelegateWiresPixerateFeatureGate() {
        let savedMode = UserDefaults.standard.string(forKey: WritingPartnerDefaults.mode)
        let savedGate = PixerateAccess.shared.isFeatureEnabled
        defer {
            if let savedMode { UserDefaults.standard.set(savedMode, forKey: WritingPartnerDefaults.mode) }
            else { UserDefaults.standard.removeObject(forKey: WritingPartnerDefaults.mode) }
            PixerateAccess.shared.isFeatureEnabled = savedGate
        }

        // Re-verify the gate installed by SwashAppDelegate: true when Copyedit is on, false when Off
        UserDefaults.standard.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)
        XCTAssertTrue(PixerateAccess.shared.isFeatureEnabled())

        UserDefaults.standard.set(WritingPartnerMode.off.rawValue, forKey: WritingPartnerDefaults.mode)
        if !WritingPartnerDocumentModes.anyOpenDocumentOn {
            XCTAssertFalse(PixerateAccess.shared.isFeatureEnabled())
        }
    }
}

/// Test-only `WritingPartner` wrapper injecting deterministic lexical classes so `clauseComma*`
/// rules can run end-to-end on the iOS Simulator where `NLTagger(.lexicalClass)` returns no tags.
private struct TaggedPunctuateVoice: WritingPartner {
    private static let classes: [String: TextMechanicsWordClass] = [
        "it": .pronoun, "i": .pronoun, "he": .pronoun,
        "works": .verb, "is": .verb, "left": .verb, "finished": .verb, "sent": .verb,
        "early": .adjective, "slow": .adjective,
        "the": .determiner,
        "draft": .noun,
        "but": .conjunction, "and": .conjunction
    ]

    func edits(
        text: String,
        boundary: Int,
        document: MarkdownDocument,
        flavor: MarkdownFlavor,
        enterEndedLine: Bool?,
        isActive: (PunctuationRule) -> Bool,
        spellingCorrection: ((String, NSRange, String) -> String?)?
    ) -> [PunctuationEdit] {
        PunctuateVoice.edits(
            text: text,
            boundary: boundary,
            document: document,
            flavor: flavor,
            enterEndedLine: enterEndedLine,
            isActive: isActive,
            spellingCorrection: spellingCorrection,
            tagger: { input in
                var result: [(range: NSRange, tag: TextMechanicsWordClass)] = []
                let ns = input as NSString
                ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byWords]) { word, range, _, _ in
                    if let word, let tag = Self.classes[word.lowercased()] {
                        result.append((range: range, tag: tag))
                    }
                }
                return result
            }
        )
    }

    func checkedRange(text: String, boundary: Int, document: MarkdownDocument) -> NSRange? {
        PunctuateVoice.checkedRange(text: text, boundary: boundary, document: document)
    }
}

private final class FixedResponseBandleader: WritingBandleader, @unchecked Sendable {
    let provider: WritingPartnerProvider
    let response: JazzTextLeadResponse?

    nonisolated deinit {}

    init(provider: WritingPartnerProvider, response: JazzTextLeadResponse?) {
        self.provider = provider
        self.response = response
    }

    func lead(request: JazzTextLeadRequest) async throws -> JazzTextLeadResponse? {
        response
    }
}

private final class DictatingHost: WritingPartnerHost {
    private let wrapped: any WritingPartnerHost
    nonisolated deinit {}
    init(wrapping wrapped: any WritingPartnerHost) { self.wrapped = wrapped }
    var partnerRawText: String { wrapped.partnerRawText }
    var partnerRawSelection: NSRange { wrapped.partnerRawSelection }
    func setPartnerRawSelection(_ range: NSRange, scrollToVisible: Bool) { wrapped.setPartnerRawSelection(range, scrollToVisible: scrollToVisible) }
    var partnerFlavor: MarkdownFlavor { wrapped.partnerFlavor }
    var partnerIsStyled: Bool { wrapped.partnerIsStyled }
    func partnerDocument(for text: String) -> MarkdownDocument { wrapped.partnerDocument(for: text) }
    var partnerCanEdit: Bool { wrapped.partnerCanEdit }
    var partnerIsWriting: Bool { wrapped.partnerIsWriting }
    var partnerIsOnScreen: Bool { wrapped.partnerIsOnScreen }
    var partnerHasMarkedText: Bool { wrapped.partnerHasMarkedText }
    var partnerIsDictating: Bool { true }
    var partnerUndoManager: UndoManager? { wrapped.partnerUndoManager }
    func applyPartnerEdit(newRawText: String, rawSelection: NSRange, actionName: String) {
        wrapped.applyPartnerEdit(newRawText: newRawText, rawSelection: rawSelection, actionName: actionName)
    }
    func setSystemTextAssistsSuppressed(_ suppressed: Bool) { wrapped.setSystemTextAssistsSuppressed(suppressed) }
    func partnerSpellingCorrection(forWordRange range: NSRange, in text: String) -> String? {
        wrapped.partnerSpellingCorrection(forWordRange: range, in: text)
    }
    func partnerIgnoreSpelling(_ words: [String]) { wrapped.partnerIgnoreSpelling(words) }
    func partnerLearnSpelling(_ word: String) { wrapped.partnerLearnSpelling(word) }
    func partnerAnnounce(_ text: String) { wrapped.partnerAnnounce(text) }
    var partnerCanvas: (any WritingPartnerCanvas)? { wrapped.partnerCanvas }
    func partnerRects(forRaw range: NSRange) -> [CGRect] { wrapped.partnerRects(forRaw: range) }
    func partnerCaretRect(atRaw location: Int) -> CGRect? { wrapped.partnerCaretRect(atRaw: location) }
    var partnerReducesMotion: Bool { wrapped.partnerReducesMotion }
    var partnerUndoReminderText: String { wrapped.partnerUndoReminderText }
}

/// Hosts `SourceTextView` in a `UIWindow` for Writing Partner coordinator tests.
@MainActor
private final class SourceEditorHarness {
    final class TextBox {
        var text: String
        init(_ text: String) { self.text = text }
        nonisolated deinit {}
    }

    let box: TextBox
    let controller = IOSEditorController()
    let window: UIWindow
    let host: UIHostingController<SourceTextView>
    let textView: MarkdownEditingTextView

    var text: String { box.text }
    var coordinator: SourceTextView.Coordinator { textView.delegate as! SourceTextView.Coordinator }

    init(_ markdown: String = "", file: StaticString = #filePath, line: UInt = #line) throws {
        box = TextBox(markdown)
        let box = box
        let binding = Binding(get: { box.text }, set: { box.text = $0 })
        host = UIHostingController(rootView: SourceTextView(text: binding, controller: controller))

        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw XCTSkip("no window scene")
        }
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: CGSize(width: 390, height: 800))
        window.rootViewController = host
        window.isHidden = false
        window.layoutIfNeeded()

        guard let found = EditorHarness.find(MarkdownEditingTextView.self, in: host.view) else {
            XCTFail("No MarkdownEditingTextView in the hosted SourceTextView", file: file, line: line)
            throw XCTSkip("source editor not hosted")
        }
        textView = found
        pump(0.05)
    }

    func tearDown() {
        window.isHidden = true
        window.rootViewController = nil
    }

    nonisolated deinit {}

    func pump(_ seconds: TimeInterval = 0.1) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        window.layoutIfNeeded()
    }

    func type(_ string: String) {
        for character in string {
            let chunk = String(character)
            let range = textView.selectedRange
            if textView.delegate?.textView?(textView, shouldChangeTextIn: range, replacementText: chunk) ?? true {
                textView.insertText(chunk)
            }
        }
    }

    func waitForPartner(limit: TimeInterval = 10) {
        let deadline = Date().addingTimeInterval(limit)
        pump(0.05)
        while Date() < deadline, !coordinator.writingPartner.isIdle { pump(0.02) }
        pump(0.1)
    }
}

/// A pause-tier bandleader that answers with nothing to change, or fails like a dropped connection.
private final class StubBandleader: WritingBandleader, @unchecked Sendable {
    let provider: WritingPartnerProvider
    var fails: Bool

    private(set) var prewarmCount = 0

    init(provider: WritingPartnerProvider, fails: Bool) {
        self.provider = provider
        self.fails = fails
    }

    func prewarm() {
        prewarmCount += 1
    }

    func lead(request: JazzTextLeadRequest) async throws -> JazzTextLeadResponse? {
        if fails { throw URLError(.timedOut) }
        return JazzTextLeadResponse(genre: .prose, palette: [], why: "Stub")
    }
}
