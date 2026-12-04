//
//  IPadViewModeShortcutTests.swift
//  SwashiOSTests
//
//  Unit and integration tests for ViewModeCommands (⌘1 Formatted, ⌘2 Source),
//  ViewModeSelection focused scene value publishing on iOS/iPadOS, and
//  raw-Markdown selection + hardware-keyboard focus handoff across mode switches.
//

import SwiftUI
import UIKit
import XCTest
@testable import Swash

@MainActor
final class IPadViewModeShortcutTests: XCTestCase {
    @Observable @MainActor
    fileprivate final class ModeHostModel {
        var text: String
        var viewMode: ViewMode
        var activity: DocumentActivityModel

        init(text: String, viewMode: ViewMode = .preview, startingIn: DocumentActivity = .writing) {
            self.text = text
            self.viewMode = viewMode
            self.activity = DocumentActivityModel(startingIn: startingIn)
        }

        /// Nonisolated: an isolated deinit crashes on the iOS Simulator (GOTCHAS #103).
        nonisolated deinit {}
    }

    private struct ModeSwitchingHostView: View {
        @Bindable var model: ModeHostModel
        let controller: IOSEditorController

        var body: some View {
            Group {
                if model.viewMode == .preview {
                    StyledTextView(text: $model.text, controller: controller, flavor: .github, baseURL: nil)
                } else {
                    SourceTextView(text: $model.text, controller: controller, flavor: .github, baseURL: nil)
                }
            }
            .onAppear {
                controller.activity = model.activity
            }
        }
    }

    private final class DocumentBox {
        var document: SwashDocument
        init(_ document: SwashDocument) { self.document = document }
        /// Nonisolated: an isolated deinit crashes on the iOS Simulator (GOTCHAS #103).
        nonisolated deinit {}
    }

    private var window: UIWindow?

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }

    private func pump(_ seconds: TimeInterval = 0.15) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        window?.layoutIfNeeded()
    }

    private func wait(until condition: () -> Bool, timeout: TimeInterval = 5) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { pump(0.05) }
    }

    // MARK: - Shortcut mappings & ViewModeSelection binding

    func testViewModeMenuOrderAndShortcutKeys() {
        XCTAssertEqual(ViewMode.menuOrder, [.preview, .edit])
        XCTAssertEqual(ViewMode.preview.shortcutKey, KeyEquivalent("1"))
        XCTAssertEqual(ViewMode.edit.shortcutKey, KeyEquivalent("2"))
    }

    func testViewModeSelectionBindingBehavior() {
        var current: ViewMode = .preview
        var selectedCalls: [ViewMode] = []
        let selection = ViewModeSelection(current: current, select: { mode in
            selectedCalls.append(mode)
            current = mode
        })

        let previewBinding = ViewModeSelection.binding(for: .preview, in: selection)
        let sourceBinding = ViewModeSelection.binding(for: .edit, in: selection)

        XCTAssertTrue(previewBinding.wrappedValue)
        XCTAssertFalse(sourceBinding.wrappedValue)

        previewBinding.wrappedValue = true
        previewBinding.wrappedValue = false
        XCTAssertEqual(selectedCalls, [])

        sourceBinding.wrappedValue = true
        XCTAssertEqual(selectedCalls, [.edit])
        XCTAssertEqual(current, .edit)

        let nilBinding = ViewModeSelection.binding(for: .edit, in: nil)
        XCTAssertFalse(nilBinding.wrappedValue)
        nilBinding.wrappedValue = true
        XCTAssertEqual(selectedCalls, [.edit])
    }

    // MARK: - Hosted IOSContentView across iPad, iPhone, and iPhone Duo

    func testIOSContentViewHostsCleanlyAcrossDeviceClasses() throws {
        let devices: [(name: String, size: CGSize, sizeClass: UIUserInterfaceSizeClass)] = [
            ("ipad", CGSize(width: 1024, height: 1366), .regular),
            ("iphone", CGSize(width: 393, height: 852), .compact),
            ("duo-closed", CGSize(width: 466, height: 678), .compact),
            ("duo-open", CGSize(width: 951, height: 669), .regular),
        ]
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)

        for device in devices {
            let box = DocumentBox(SwashSampleDocument.standard)
            let binding = Binding(get: { box.document }, set: { box.document = $0 })
            let host = UIHostingController(rootView: NavigationStack {
                IOSContentView(document: binding, fileURL: nil)
            })
            host.traitOverrides.horizontalSizeClass = device.sizeClass

            let testWindow = UIWindow(windowScene: scene)
            self.window = testWindow
            testWindow.frame = CGRect(origin: .zero, size: device.size)
            testWindow.rootViewController = host
            testWindow.makeKeyAndVisible()
            pump(0.8)

            let editor = try XCTUnwrap(EditorHarness.find(MarkdownEditingTextView.self, in: host.view),
                                       "no editor hosted on \(device.name)")
            XCTAssertTrue(editor is StyledUITextView, "expected Formatted editor by default on \(device.name)")

            testWindow.isHidden = true
            testWindow.rootViewController = nil
            self.window = nil
        }
    }

    // MARK: - Focus and selection preservation across Formatted ↔ Source

    func testSwitchingBetweenFormattedAndSourcePreservesSelectionAndFocus() throws {
        let markdown = "# Heading\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n\nAfter table paragraph."
        let model = ModeHostModel(text: markdown, viewMode: .preview, startingIn: .writing)
        let controller = IOSEditorController()
        let host = UIHostingController(rootView: ModeSwitchingHostView(model: model, controller: controller))

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let testWindow = UIWindow(windowScene: scene)
        self.window = testWindow
        testWindow.frame = CGRect(x: 0, y: 0, width: 1024, height: 1366)
        testWindow.rootViewController = host
        testWindow.makeKeyAndVisible()

        wait {
            (controller.textView as? StyledUITextView)?.coordinator.map { $0.fullPassCount > 0 } ?? false
        }
        pump()

        let styledView = try XCTUnwrap(controller.textView as? StyledUITextView)
        XCTAssertTrue(styledView.becomeFirstResponder())
        pump(0.1)
        XCTAssertTrue(styledView.isFirstResponder)

        let targetWord = "paragraph."
        let rawTarget = (markdown as NSString).range(of: targetWord)
        XCTAssertNotEqual(rawTarget.location, NSNotFound)
        let rawCaret = NSRange(location: rawTarget.location, length: 0)
        styledView.setMarkdownSelection(rawCaret)
        pump(0.05)
        XCTAssertEqual(styledView.markdownSelection, rawCaret)

        model.viewMode = .edit
        wait {
            guard let tv = controller.textView, !(tv is StyledUITextView) else { return false }
            return tv.isFirstResponder
        }
        let sourceView = try XCTUnwrap(controller.textView)
        XCTAssertFalse(sourceView is StyledUITextView)
        XCTAssertTrue(sourceView.isFirstResponder)
        XCTAssertEqual(sourceView.markdownSelection, rawCaret)

        let editedWord = "After"
        let sourceCaret = NSRange(location: (model.text as NSString).range(of: editedWord).location, length: 0)
        sourceView.setMarkdownSelection(sourceCaret)
        pump(0.05)

        model.viewMode = .preview
        wait {
            guard let tv = controller.textView as? StyledUITextView,
                  let coordinator = tv.coordinator else { return false }
            return coordinator.fullPassCount > 0 && !coordinator.isRestylePending && tv.isFirstResponder
        }
        let styledAgain = try XCTUnwrap(controller.textView as? StyledUITextView)
        XCTAssertTrue(styledAgain.isFirstResponder)
        XCTAssertEqual(styledAgain.markdownSelection, sourceCaret)
    }

    func testSwitchingBetweenFormattedAndSourceInReadingModeStaysReadOnlyAndUnfocused() throws {
        let markdown = "# Read Only\n\nSome text to read."
        let model = ModeHostModel(text: markdown, viewMode: .preview, startingIn: .reading)
        let controller = IOSEditorController()
        let host = UIHostingController(rootView: ModeSwitchingHostView(model: model, controller: controller))

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let testWindow = UIWindow(windowScene: scene)
        self.window = testWindow
        testWindow.frame = CGRect(x: 0, y: 0, width: 1024, height: 1366)
        testWindow.rootViewController = host
        testWindow.makeKeyAndVisible()

        wait {
            (controller.textView as? StyledUITextView)?.coordinator.map { $0.fullPassCount > 0 } ?? false
        }
        pump()

        let styledView = try XCTUnwrap(controller.textView as? StyledUITextView)
        XCTAssertFalse(styledView.isEditable)
        XCTAssertFalse(styledView.isFirstResponder && !MarkdownEditingTextView.hasHardwareKeyboard, "first responder while reading")
        XCTAssertNil(styledView.inputAccessoryView)

        model.viewMode = .edit
        wait {
            guard let tv = controller.textView else { return false }
            return !(tv is StyledUITextView)
        }
        pump(0.2)
        let sourceView = try XCTUnwrap(controller.textView)
        XCTAssertFalse(sourceView.isEditable)
        XCTAssertFalse(sourceView.isFirstResponder && !MarkdownEditingTextView.hasHardwareKeyboard, "first responder while reading")
        XCTAssertNil(sourceView.inputAccessoryView)

        model.viewMode = .preview
        wait {
            controller.textView is StyledUITextView
        }
        pump(0.2)
        let styledAgain = try XCTUnwrap(controller.textView as? StyledUITextView)
        XCTAssertFalse(styledAgain.isEditable)
        XCTAssertFalse(styledAgain.isFirstResponder && !MarkdownEditingTextView.hasHardwareKeyboard, "first responder while reading")
        XCTAssertNil(styledAgain.inputAccessoryView)
    }

    /// SwiftUI puts the new editor into its window some time after making it, and on a busy CI
    /// runner that took longer than the second the handoff used to give the keyboard back in, so
    /// the Formatted editor came back without it (GOTCHAS #156).
    func testHandoffGivesTheKeyboardToAnEditorThatReachesItsWindowLate() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let testWindow = UIWindow(windowScene: scene)
        self.window = testWindow
        testWindow.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        let host = UIViewController()
        testWindow.rootViewController = host
        testWindow.makeKeyAndVisible()

        let controller = IOSEditorController()
        controller.activity = DocumentActivityModel(startingIn: .writing)
        let outgoing = MarkdownEditingTextView.makeTextKit1()
        outgoing.text = "Hello **world**"
        outgoing.frame = host.view.bounds
        host.view.addSubview(outgoing)
        controller.attach(outgoing)
        XCTAssertTrue(outgoing.becomeFirstResponder())

        let incoming = MarkdownEditingTextView.makeTextKit1()
        incoming.text = "Hello **world**"
        incoming.frame = host.view.bounds
        controller.attach(incoming)
        // Longer than the old one-second allowance before the editor has a window
        pump(1.5)
        XCTAssertFalse(incoming.isFirstResponder)
        outgoing.removeFromSuperview()
        host.view.addSubview(incoming)
        wait { incoming.isFirstResponder }
        XCTAssertTrue(incoming.isFirstResponder, "the editor didn't get the keyboard once it was in its window")
        pump(0.5)
    }

    /// A quick switch back: the editor that was left doesn't take the keyboard when it shows up again.
    func testHandoffStopsOnceTheControllerHasMovedOn() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let testWindow = UIWindow(windowScene: scene)
        self.window = testWindow
        testWindow.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        let host = UIViewController()
        testWindow.rootViewController = host
        testWindow.makeKeyAndVisible()

        let controller = IOSEditorController()
        controller.activity = DocumentActivityModel(startingIn: .writing)
        let first = MarkdownEditingTextView.makeTextKit1()
        first.frame = host.view.bounds
        host.view.addSubview(first)
        controller.attach(first)
        XCTAssertTrue(first.becomeFirstResponder())

        let left = MarkdownEditingTextView.makeTextKit1()
        left.frame = host.view.bounds
        controller.attach(left)
        controller.attach(first)
        pump(0.2)
        host.view.addSubview(left)
        first.resignFirstResponder()
        pump(0.5)
        XCTAssertFalse(left.isFirstResponder, "an editor the controller had moved on from took the keyboard")
    }

    // MARK: - A kept editor put back in a new host (EditorViewRetainer)

    private func hostInWindow() throws -> UIViewController {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let testWindow = UIWindow(windowScene: scene)
        self.window = testWindow
        testWindow.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        let host = UIViewController()
        testWindow.rootViewController = host
        testWindow.makeKeyAndVisible()
        return host
    }

    private func keptEditor(in host: UIViewController) -> (EditorViewRetainer<MarkdownEditingTextView>, MarkdownEditingTextView) {
        let retainer = EditorViewRetainer<MarkdownEditingTextView>()
        let textView = MarkdownEditingTextView.makeTextKit1()
        textView.text = "Hello **world**"
        textView.frame = host.view.bounds
        host.view.addSubview(textView)
        retainer.keep(textView, key: nil)
        return (retainer, textView)
    }

    /// The new host took more than a second to be made (a busy device or CI runner): the editor
    /// still gets the keyboard back (GOTCHAS #156).
    func testAKeptEditorGetsTheKeyboardBackAfterASlowRebuild() throws {
        let host = try hostInWindow()
        let (retainer, textView) = keptEditor(in: host)
        XCTAssertTrue(textView.becomeFirstResponder())
        retainer.dismantled(textView)
        textView.removeFromSuperview()
        pump(1.5)
        retainer.reattached(textView)
        host.view.addSubview(textView)
        wait { textView.isFirstResponder }
        XCTAssertTrue(textView.isFirstResponder, "the kept editor didn't get the keyboard back")
        pump(0.5)
    }

    /// Something else started editing while the editor was out of its host: it doesn't take the
    /// keyboard back when it's put back.
    func testAKeptEditorLeavesTheKeyboardAloneIfSomethingElseEditedMeanwhile() throws {
        let host = try hostInWindow()
        let (retainer, textView) = keptEditor(in: host)
        XCTAssertTrue(textView.becomeFirstResponder())
        retainer.dismantled(textView)
        textView.removeFromSuperview()
        let field = UITextField(frame: CGRect(x: 0, y: 0, width: 200, height: 44))
        host.view.addSubview(field)
        XCTAssertTrue(field.becomeFirstResponder())
        field.resignFirstResponder()
        retainer.reattached(textView)
        host.view.addSubview(textView)
        pump(0.5)
        XCTAssertFalse(textView.isFirstResponder, "the kept editor took the keyboard after something else had it")
    }

    /// The new host was made before the old one went: the old one going doesn't leave a note that
    /// the editor had the keyboard, so the keyboard the person put away later stays away.
    func testANewHostMadeFirstLeavesNoStaleFocus() throws {
        let host = try hostInWindow()
        let (retainer, textView) = keptEditor(in: host)
        XCTAssertTrue(textView.becomeFirstResponder())
        retainer.reattached(textView)
        pump(1.5)
        retainer.dismantled(textView)
        XCTAssertTrue(textView.resignFirstResponder())
        // A later rebuild
        retainer.dismantled(textView)
        retainer.reattached(textView)
        pump(0.5)
        XCTAssertFalse(textView.isFirstResponder, "a keyboard put away came back on a rebuild")
    }

    /// As above, but the person puts the keyboard away while the first reattach is still giving it
    /// back (a busy device or CI runner, where its retries run late): the next rebuild stops those
    /// retries, so the keyboard stays away (GOTCHAS #159).
    func testARestoreStillRunningStopsAtTheNextRebuild() throws {
        let host = try hostInWindow()
        let (retainer, textView) = keptEditor(in: host)
        XCTAssertTrue(textView.becomeFirstResponder())
        retainer.reattached(textView)
        pump(0.2)
        retainer.dismantled(textView)
        XCTAssertTrue(textView.resignFirstResponder())
        retainer.dismantled(textView)
        retainer.reattached(textView)
        pump(1.5)
        XCTAssertFalse(textView.isFirstResponder, "a restore from an earlier rebuild brought the keyboard back")
    }

    func testControllerHandoffWorksWhetherDetachPrecedesOrFollowsAttach() {
        let controller = IOSEditorController()
        let first = MarkdownEditingTextView.makeTextKit1()
        first.text = "Hello **world**"
        let second = MarkdownEditingTextView.makeTextKit1()
        second.text = "Hello **world**"
        let third = MarkdownEditingTextView.makeTextKit1()
        third.text = "Hello **world**"

        // Order 1: detach before attach
        controller.attach(first)
        first.setMarkdownSelection(NSRange(location: 8, length: 5))
        controller.detach(first)
        controller.attach(second)
        XCTAssertEqual(second.markdownSelection, NSRange(location: 8, length: 5))

        // Order 2: attach before detach (late dismantleUIView must not clobber controller.textView)
        second.setMarkdownSelection(NSRange(location: 2, length: 3))
        controller.attach(third)
        controller.detach(second)
        XCTAssertTrue(controller.textView === third)
        XCTAssertEqual(third.markdownSelection, NSRange(location: 2, length: 3))
    }
}
