//
//  ImageInsertionIOSTests.swift
//  SwashiOSTests
//
//  Tests for iOS image asset saving via ImageAssetStore, clipboard paste, and drag-and-drop.
//

import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import XCTest
import PixerateMarkdown
@testable import Swash

@MainActor
final class ImageInsertionIOSTests: XCTestCase {
    override func tearDown() {
        UIPasteboard.general.items = []
        super.tearDown()
    }

    private func makePNGData(width: Int = 8, height: Int = 8, alpha: Bool = false) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = !alpha
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        return renderer.pngData { context in
            if alpha {
                UIColor.clear.setFill()
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                UIColor.systemBlue.setFill()
                context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height / 2))
            } else {
                UIColor.systemBlue.setFill()
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            }
        }
    }

    private func makeImageData(type: UTType, width: Int = 8, height: Int = 8, alpha: Bool = false) throws -> Data {
        let png = makePNGData(width: width, height: height, alpha: alpha)
        guard let image = UIImage(data: png)?.cgImage else {
            throw NSError(domain: "ImageInsertionIOSTests", code: 1)
        }
        let mutable = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutable, type.identifier as CFString, 1, nil) else {
            throw NSError(domain: "ImageInsertionIOSTests", code: 2)
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "ImageInsertionIOSTests", code: 3)
        }
        return mutable as Data
    }

    private func captureWindow(_ window: UIWindow, name: String) {
        guard let dir = ProcessInfo.processInfo.environment["SWASH_SCREENSHOT_DIR"] else { return }
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let windows = (window.windowScene?.windows ?? [window]).filter { !$0.isHidden && $0.alpha > 0 }
        let bounds = windows.first?.bounds ?? window.bounds
        let renderer = UIGraphicsImageRenderer(bounds: bounds)
        let image = renderer.image { _ in
            for w in windows {
                w.drawHierarchy(in: w.bounds, afterScreenUpdates: false)
            }
        }
        if let data = image.pngData() {
            try? data.write(to: folder.appendingPathComponent("\(device)-\(name).png"))
        }
    }

    private func makeTempDocumentURL() throws -> (dir: URL, docURL: URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let docURL = dir.appendingPathComponent("Note.md")
        try "".write(to: docURL, atomically: true, encoding: .utf8)
        return (dir, docURL)
    }

    private func makeSourceHarness(_ text: String, baseURL: URL?) throws -> (window: UIWindow, textView: MarkdownEditingTextView, box: EditorHarness.TextBox) {
        let box = EditorHarness.TextBox(text)
        let controller = IOSEditorController()
        let binding = Binding(get: { box.text }, set: { box.text = $0 })
        let host = UIHostingController(rootView: SourceTextView(text: binding, controller: controller, baseURL: baseURL))

        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw XCTSkip("no window scene")
        }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
        window.rootViewController = host
        window.isHidden = false
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        guard let textView = EditorHarness.find(MarkdownEditingTextView.self, in: host.view) else {
            XCTFail("No MarkdownEditingTextView in SourceTextView")
            throw XCTSkip("source editor not hosted")
        }
        return (window, textView, box)
    }

    // MARK: - ImageAssetStore

    func testImageAssetStoreSanitizesFilenamesAndHandlesCollisions() throws {
        let (dir, docURL) = try makeTempDocumentURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let data = Data([0x89, 0x50, 0x4E, 0x47])
        let first = try ImageAssetStore.writeImageData(
            data,
            besides: docURL,
            name: "../bad/name:here",
            defaultNamePrefix: "Image-",
            dateFormat: "yyyyMMdd-HHmmss",
            extension: "png",
            separator: "-"
        )
        XCTAssertTrue(ImageAssetStore.isInside(first, folder: dir))
        XCTAssertEqual(first.lastPathComponent, "..-bad-name-here.png")

        let second = try ImageAssetStore.writeImageData(
            data,
            besides: docURL,
            name: "../bad/name:here",
            defaultNamePrefix: "Image-",
            dateFormat: "yyyyMMdd-HHmmss",
            extension: "png",
            separator: "-"
        )
        XCTAssertEqual(second.lastPathComponent, "..-bad-name-here-2.png")
    }

    func testImageAssetStoreEscapesMarkdownAltTextAndLinksInPlace() throws {
        let (dir, docURL) = try makeTempDocumentURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let localImage = dir.appendingPathComponent("diagram [v1]\\a.png")
        try makePNGData().write(to: localImage)

        let linked = try ImageAssetStore.copyImageFile(localImage, besides: docURL, separator: "-")
        XCTAssertEqual(linked.standardizedFileURL, localImage.standardizedFileURL)

        let md = ImageAssetStore.markdownLink(for: linked, relativeTo: docURL)
        XCTAssertEqual(md, "![diagram \\[v1\\]\\\\a](diagram%20%5Bv1%5D%5Ca.png)")
    }

    // MARK: - Format Normalization

    func testFormatNormalizationPreservesWebSafeAndConvertsOthers() throws {
        let png = makePNGData(alpha: false)
        let normPNG = IOSImageInsertion.normalizeImageData(png, sourceType: .heic)
        XCTAssertEqual(normPNG?.extension, "png")
        XCTAssertEqual(normPNG?.data, png)

        let jpg = try makeImageData(type: .jpeg, alpha: false)
        let normJPG = IOSImageInsertion.normalizeImageData(jpg, sourceType: .png)
        XCTAssertEqual(normJPG?.extension, "jpg")
        XCTAssertEqual(normJPG?.data, jpg)

        let opaqueHEIC = try makeImageData(type: .heic, alpha: false)
        let normOpaqueHEIC = IOSImageInsertion.normalizeImageData(opaqueHEIC, sourceType: .heic)
        XCTAssertEqual(normOpaqueHEIC?.extension, "jpg")

        let alphaTIFF = try makeImageData(type: .tiff, alpha: true)
        let normAlphaTIFF = IOSImageInsertion.normalizeImageData(alphaTIFF, sourceType: .tiff)
        XCTAssertEqual(normAlphaTIFF?.extension, "png")
    }

    // MARK: - Pasteboard Filtering

    func testPasteboardIgnoresTextAndSwashMarkdown() {
        UIPasteboard.general.string = "Hello world"
        XCTAssertFalse(IOSImageInsertion.hasPasteableImages(on: .general))

        UIPasteboard.general.items = [[
            EditorClipboard.swashMarkdownType: Data("**bold**".utf8),
            UTType.png.identifier: makePNGData(),
        ]]
        XCTAssertFalse(IOSImageInsertion.hasPasteableImages(on: .general))

        UIPasteboard.general.items = [[UTType.png.identifier: makePNGData()]]
        XCTAssertTrue(IOSImageInsertion.hasPasteableImages(on: .general))
    }

    // MARK: - Paste in StyledTextView & SourceTextView

    func testStyledTextViewPasteImageSavesToAssetsAndUndoesCleanly() throws {
        let (dir, docURL) = try makeTempDocumentURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let harness = try EditorHarness("Hello ", baseURL: docURL)
        defer { harness.tearDown() }

        harness.textView.selectedRange = NSRange(location: 6, length: 0)
        UIPasteboard.general.setData(makePNGData(), forPasteboardType: UTType.png.identifier)

        harness.textView.paste(nil)
        let deadline = Date().addingTimeInterval(3.0)
        while !harness.text.contains("assets/"), Date() < deadline {
            harness.pump(0.05)
        }
        harness.pump(0.1)

        XCTAssertTrue(harness.text.contains("assets/"), "Expected pasted image to be saved to assets/, got: \(harness.text)")
        let assetsDir = dir.appendingPathComponent("assets", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: assetsDir.path)) ?? []
        XCTAssertEqual(files.count, 1)
        XCTAssertTrue(files[0].hasSuffix(".png"))

        // Verify StyledTextView collapsed it into an ImageTextAttachment and registered an undo step.
        var foundAttachment = false
        harness.storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: harness.storage.length)) { value, _, _ in
            if value is ImageTextAttachment { foundAttachment = true }
        }
        XCTAssertTrue(foundAttachment, "Expected pasted image to render as an ImageTextAttachment")
        XCTAssertTrue(harness.textView.undoManager?.canUndo ?? false)
        captureWindow(harness.window, name: "pasted")
    }

    func testSourceTextViewPasteImageSavesToAssetsAndUndoesCleanly() throws {
        let (dir, docURL) = try makeTempDocumentURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let (window, textView, box) = try makeSourceHarness("Hello ", baseURL: docURL)
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        textView.selectedRange = NSRange(location: 6, length: 0)
        UIPasteboard.general.setData(makePNGData(), forPasteboardType: UTType.png.identifier)

        XCTAssertTrue(textView.canPerformAction(#selector(UIResponderStandardEditActions.paste(_:)), withSender: nil))
        textView.paste(nil)
        let deadline = Date().addingTimeInterval(3.0)
        while !box.text.contains("assets/"), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }

        XCTAssertTrue(box.text.contains("assets/"), "Expected pasted image to be saved to assets/, got: \(box.text)")
        let assetsDir = dir.appendingPathComponent("assets", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: assetsDir.path)) ?? []
        XCTAssertEqual(files.count, 1)

        textView.undoManager?.undo()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(box.text, "Hello ")
    }

    // MARK: - Drag-and-Drop

    func testAdjustedOffsetPreservesDropPositionWhenDocumentChanges() {
        // Typing before the drop shifts the drop offset forward.
        XCTAssertEqual(
            IOSImageInsertion.adjustedOffset(6, from: "Hello world", to: "Hi! Hello world"),
            10
        )
        // Typing after the drop leaves the drop offset unchanged.
        XCTAssertEqual(
            IOSImageInsertion.adjustedOffset(5, from: "Hello world", to: "Hello world!"),
            5
        )
        // Typing at the drop offset does not overwrite newly typed text.
        XCTAssertEqual(
            IOSImageInsertion.adjustedOffset(6, from: "Hello world", to: "Hello typed world"),
            6
        )
    }

    func testStyledTextViewDropImagesMapsRawOffsetAfterAttachment() throws {
        let (dir, docURL) = try makeTempDocumentURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let firstImg = dir.appendingPathComponent("first.png")
        try makePNGData().write(to: firstImg)

        let initial = "![first](first.png)\nTail"
        let harness = try EditorHarness(initial, baseURL: docURL)
        defer { harness.tearDown() }

        // In storage, "![first](first.png)" is collapsed to 1 attachment char, so storage offset 2
        // ("Tail" starts at storage index 2) maps to raw offset 20 ("![first](first.png)\n").
        let rawOffset = harness.textView.rawOffset(forStorageOffset: 2)
        XCTAssertEqual(rawOffset, ("![first](first.png)\n" as NSString).length)

        let p1 = NSItemProvider(item: makePNGData() as NSData, typeIdentifier: UTType.png.identifier)
        p1.suggestedName = "drop-one"
        let p2 = NSItemProvider(item: makePNGData() as NSData, typeIdentifier: UTType.png.identifier)
        p2.suggestedName = "drop-two"

        harness.textView.handleImageDrop(providers: [p1, p2], atRawOffset: rawOffset)
        let deadline = Date().addingTimeInterval(3.0)
        while !harness.text.contains("drop-two"), Date() < deadline {
            harness.pump(0.05)
        }
        harness.pump(0.1)

        XCTAssertTrue(harness.text.hasPrefix("![first](first.png)\n![drop-one](assets/drop-one.png)\n![drop-two](assets/drop-two.png)Tail"),
                      "Unexpected text after drop: \(harness.text)")
        captureWindow(harness.window, name: "dropped")
    }

    func testSourceTextViewDropImageSavesToAssetsAndUndoesCleanly() throws {
        let (dir, docURL) = try makeTempDocumentURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let (window, textView, box) = try makeSourceHarness("StartEnd", baseURL: docURL)
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        let provider = NSItemProvider(item: makePNGData() as NSData, typeIdentifier: UTType.png.identifier)
        provider.suggestedName = "dropped"
        textView.handleImageDrop(providers: [provider], atRawOffset: 5)
        let deadline = Date().addingTimeInterval(3.0)
        while !box.text.contains("assets/"), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }

        XCTAssertEqual(box.text, "Start![dropped](assets/dropped.png)End")

        textView.undoManager?.undo()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(box.text, "StartEnd")
    }

    func testUntitledDocumentShowsAlertAndLeavesDocumentUntouched() throws {
        let harness = try EditorHarness("Keep me", baseURL: nil)
        defer { harness.tearDown() }

        harness.textView.selectedRange = NSRange(location: 4, length: 3)
        UIPasteboard.general.setData(makePNGData(), forPasteboardType: UTType.png.identifier)

        harness.textView.paste(nil)
        let deadline = Date().addingTimeInterval(3.0)
        while !(harness.host.presentedViewController is UIAlertController), Date() < deadline {
            harness.pump(0.05)
        }
        harness.pump(0.2)

        XCTAssertEqual(harness.text, "Keep me")
        XCTAssertEqual(harness.textView.selectedRange, NSRange(location: 4, length: 3))

        let alert = harness.host.presentedViewController as? UIAlertController
        XCTAssertNotNil(alert, "Expected alert to be presented for untitled document")
        XCTAssertEqual(alert?.title, "The image couldn’t be added.")
        XCTAssertEqual(alert?.message, "Save the document first, so the image can be stored beside it.")
        captureWindow(harness.window, name: "alert")
    }
}
