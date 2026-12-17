//
//  AttachmentViewerTests.swift
//  SwashiOSTests
//
//  The full-screen viewer for images, diagrams and formulas: what a tap opens while reading and
//  while writing (checkboxes, diagram source and the reading tap keep working), the edit menu's
//  View Full Screen, and the viewer's fitting and refitting when the screen changes size.
//

import SwiftUI
import UIKit
import XCTest
@testable import Swash

@MainActor
final class AttachmentViewerTests: XCTestCase {
    private var harness: EditorHarness?
    private var imageFolder: URL?
    private var viewerWindow: UIWindow?

    override func tearDown() async throws {
        await MainActor.run {
            harness?.host.dismiss(animated: false)
            harness?.textView.resignFirstResponder()
            harness?.tearDown()
            harness = nil
            viewerWindow?.isHidden = true
            viewerWindow = nil
            if let imageFolder { try? FileManager.default.removeItem(at: imageFolder) }
        }
    }

    /// A 2000×1000 PNG on disk, much larger than the editor shows it.
    private func largeImage() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("viewer-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        imageFolder = folder
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 2000, height: 1000), format: format).image { context in
            UIColor.systemRed.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2000, height: 1000))
        }
        let url = folder.appendingPathComponent("wide.png")
        try XCTUnwrap(image.pngData()).write(to: url)
        return url
    }

    private func editor(_ markdown: String, reading: Bool) throws -> (EditorHarness, DocumentActivityModel) {
        let made = try EditorHarness(markdown)
        harness = made
        let model = DocumentActivityModel(canWrite: true, startingIn: reading ? .reading : .writing)
        made.controller.activity = model
        made.pump()
        XCTAssertEqual(made.textView.isEditable, !reading)
        return (made, model)
    }

    /// The view point at the middle of the attachment at storage `location`.
    private func center(ofAttachmentAt location: Int, in harness: EditorHarness) -> CGPoint {
        let textView = harness.textView
        let layout = textView.layoutManager
        let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: location, length: 1), actualCharacterRange: nil)
        let frame = layout.boundingRect(forGlyphRange: glyphs, in: textView.textContainer)
        return CGPoint(x: frame.midX + textView.textContainerInset.left, y: frame.midY + textView.textContainerInset.top)
    }

    private func presentedViewer(in harness: EditorHarness) -> AttachmentViewerController? {
        harness.pump(0.6)
        return harness.host.presentedViewController as? AttachmentViewerController
    }

    // MARK: Source

    func testRichSourceComesFromInsideTheFenceOrDollars() {
        XCTAssertEqual(AttachmentViewerItem.richSource(fromRawMarkdown: "```mermaid\ngraph LR\n  A --> B\n```"), "graph LR\n  A --> B")
        XCTAssertEqual(AttachmentViewerItem.richSource(fromRawMarkdown: "~~~mermaid\ngraph TD\n~~~"), "graph TD")
        XCTAssertEqual(AttachmentViewerItem.richSource(fromRawMarkdown: "$$\n\\sum_{i=1}^n i\n$$"), "\\sum_{i=1}^n i")
        XCTAssertEqual(AttachmentViewerItem.richSource(fromRawMarkdown: "$$x^2$$"), "x^2")
        XCTAssertEqual(AttachmentViewerItem.richSource(fromRawMarkdown: "```math\nx^2\n```"), "x^2")
        XCTAssertNil(AttachmentViewerItem.richSource(fromRawMarkdown: "$$\n$$"))
        XCTAssertNil(AttachmentViewerItem.richSource(fromRawMarkdown: "![alt](x.png)"))
    }

    // MARK: Reading

    /// While reading, a tap on an image opens it full screen at full resolution, labelled with its alt
    /// text, and stays in reading.
    func testTappingAnImageWhileReadingOpensItFullScreen() throws {
        let url = try largeImage()
        let (harness, model) = try editor("Intro\n\n![A red banner](\(url.path))\n\nAfter", reading: true)
        let attachment = try XCTUnwrap(harness.attachments().first { $0.attachment is ImageTextAttachment })
        let point = center(ofAttachmentAt: attachment.location, in: harness)
        XCTAssertLessThan(try XCTUnwrap((attachment.attachment as? ImageTextAttachment)?.image).size.width, 1000, "the editor shows it scaled down")

        XCTAssertFalse(harness.textView.readingTapShouldBegin(at: point), "the reading tap would enter writing")
        XCTAssertTrue(harness.textView.openViewer(at: point))
        let viewer = try XCTUnwrap(presentedViewer(in: harness), "no viewer")
        XCTAssertEqual(viewer.item.image.size, CGSize(width: 2000, height: 1000), "not the full-resolution image")
        XCTAssertEqual(viewer.imageView.accessibilityLabel, "A red banner")
        XCTAssertTrue(viewer.imageView.accessibilityTraits.contains(.image))
        XCTAssertFalse(model.isWriting, "opening the viewer entered writing")
        XCTAssertFalse(harness.textView.isEditable)
    }

    /// An image that couldn't be loaded shows a placeholder, which doesn't open: the tap enters writing.
    func testAMissingImageDoesNotOpen() throws {
        let (harness, _) = try editor("Intro\n\n![gone](missing-image.png)\n\nAfter", reading: true)
        let attachment = try XCTUnwrap(harness.attachments().first { $0.attachment is ImageTextAttachment })
        let point = center(ofAttachmentAt: attachment.location, in: harness)
        XCTAssertNil(harness.textView.viewerTapTarget(at: point))
        XCTAssertTrue(harness.textView.readingTapShouldBegin(at: point))
        XCTAssertFalse(harness.textView.openViewer(at: point))
    }

    /// While reading, a diagram opens full screen too; while writing, its tap opens its source.
    func testADiagramOpensFullScreenWhileReadingAndItsSourceWhileWriting() throws {
        let markdown = "Intro\n\n```mermaid\ngraph LR\n  A --> B\n```\n\nAfter"
        let (harness, model) = try editor(markdown, reading: true)
        let diagram = try XCTUnwrap(harness.attachments().first { ($0.attachment as? ImageTextAttachment)?.alt == "Mermaid Diagram" })
        let point = center(ofAttachmentAt: diagram.location, in: harness)
        XCTAssertNotNil(harness.textView.viewerTapTarget(at: point))
        XCTAssertNil(harness.textView.richBlockLocation(at: point), "reading has no source to open")
        XCTAssertFalse(harness.textView.readingTapShouldBegin(at: point))
        let item = try XCTUnwrap(harness.textView.viewerItem(for: try XCTUnwrap(diagram.attachment as? ImageTextAttachment)))
        XCTAssertEqual(item.accessibilityLabel, "Diagram")
        XCTAssertEqual(item.sharpRender?.source, "graph LR\n  A --> B")
        XCTAssertEqual(item.sharpRender?.zoom, AttachmentViewerItem.diagramZoom, "the diagram isn't drawn larger to zoom into")

        XCTAssertTrue(model.enterWriting(.caret))
        harness.pump()
        XCTAssertTrue(harness.textView.isEditable)
        XCTAssertNil(harness.textView.viewerTapTarget(at: point), "a single tap while writing opens the source")
        XCTAssertEqual(harness.textView.richBlockLocation(at: point), diagram.location)
        let doubleTap = try XCTUnwrap(harness.textView.richBlockDoubleTapRecognizer)
        XCTAssertEqual(doubleTap.numberOfTapsRequired, 2)
    }

    /// While reading, checkboxes keep their own tap.
    func testCheckboxesKeepTheirTapNextToAnImage() throws {
        let url = try largeImage()
        let (harness, _) = try editor("- [ ] buy milk\n\n![banner](\(url.path))", reading: true)
        var marker: NSRange?
        harness.storage.enumerateAttribute(.listMarker, in: NSRange(location: 0, length: harness.storage.length)) { value, range, _ in
            if (value as? ListMarkerInfo)?.isTask == true { marker = range }
        }
        let markerRange = try XCTUnwrap(marker)
        let textView = harness.textView
        let layout = textView.layoutManager
        let glyph = layout.glyphIndexForCharacter(at: NSMaxRange(markerRange))
        let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let contentX = line.minX + layout.location(forGlyphAt: glyph).x
        let boxPoint = CGPoint(x: contentX - 12 + textView.textContainerInset.left, y: line.midY + textView.textContainerInset.top)
        XCTAssertNotNil(textView.taskMarkerRange(at: boxPoint))
        XCTAssertNil(textView.viewerTapTarget(at: boxPoint))
    }

    // MARK: Writing

    /// While writing, a tap on an image opens it full screen; text still takes the caret.
    func testTappingAnImageWhileWritingOpensItFullScreen() throws {
        let url = try largeImage()
        let (harness, model) = try editor("Intro\n\n![banner](\(url.path))\n\nAfter", reading: false)
        let attachment = try XCTUnwrap(harness.attachments().first { $0.attachment is ImageTextAttachment })
        let point = center(ofAttachmentAt: attachment.location, in: harness)
        XCTAssertNil(harness.textView.richBlockLocation(at: point))
        XCTAssertNotNil(harness.textView.viewerTapTarget(at: point))
        XCTAssertTrue(harness.textView.openViewer(at: point))
        XCTAssertNotNil(presentedViewer(in: harness))
        XCTAssertTrue(model.isWriting)
        XCTAssertFalse(harness.textView.openViewer(at: point), "a second viewer opened over the first")
    }

    /// The edit menu offers View Full Screen for a selection holding an image or diagram, and not otherwise.
    func testEditMenuOffersViewFullScreen() throws {
        let url = try largeImage()
        let (harness, _) = try editor("Intro\n\n![banner](\(url.path))\n\nAfter", reading: false)
        let attachment = try XCTUnwrap(harness.attachments().first { $0.attachment is ImageTextAttachment })
        func titles(_ range: NSRange) -> [String] {
            let menu = harness.coordinator.textView(harness.textView, editMenuForTextIn: range, suggestedActions: [])
            func flatten(_ elements: [UIMenuElement]) -> [String] {
                elements.flatMap { ($0 as? UIMenu).map { flatten($0.children) } ?? [($0 as? UIAction)?.title ?? ""] }
            }
            return flatten(menu?.children ?? [])
        }
        XCTAssertTrue(titles(NSRange(location: attachment.location, length: 1)).contains("View Full Screen"))
        XCTAssertTrue(titles(NSRange(location: 0, length: harness.storage.length)).contains("View Full Screen"))
        XCTAssertFalse(titles(NSRange(location: 0, length: 5)).contains("View Full Screen"))
        XCTAssertFalse(titles(NSRange(location: attachment.location, length: 0)).contains("View Full Screen"))
    }

    // MARK: Viewer

    private func hostViewer(_ item: AttachmentViewerItem, size: CGSize) throws -> AttachmentViewerController {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw XCTSkip("no window scene")
        }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        let viewer = AttachmentViewerController(item: item)
        window.rootViewController = viewer
        window.isHidden = false
        window.layoutIfNeeded()
        viewerWindow = window
        return viewer
    }

    private func solidImage(_ size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    /// A large picture fits the screen, and fits it again when the screen changes size (rotating,
    /// or folding and unfolding an iPhone Duo).
    func testViewerFitsThePictureAndRefitsWhenTheScreenChanges() throws {
        let item = AttachmentViewerItem(image: solidImage(CGSize(width: 2000, height: 1000)), accessibilityLabel: "Wide", sharpRender: nil)
        let viewer = try hostViewer(item, size: CGSize(width: 400, height: 800))
        let safe = viewer.view.safeAreaInsets
        let fitPhone = min((400 - safe.left - safe.right) / 2000, (800 - safe.top - safe.bottom) / 1000)
        XCTAssertEqual(viewer.scrollView.minimumZoomScale, fitPhone, accuracy: 0.001)
        XCTAssertEqual(viewer.scrollView.zoomScale, fitPhone, accuracy: 0.001)
        XCTAssertGreaterThan(viewer.scrollView.maximumZoomScale, viewer.scrollView.minimumZoomScale * 3.9)
        XCTAssertEqual(viewer.imageView.convert(viewer.imageView.bounds, to: viewer.view).midY, viewer.view.bounds.midY, accuracy: 1, "not centred")

        viewerWindow?.frame = CGRect(origin: .zero, size: CGSize(width: 950, height: 670))
        viewerWindow?.layoutIfNeeded()
        let safeOpen = viewer.view.safeAreaInsets
        let fitOpen = min((950 - safeOpen.left - safeOpen.right) / 2000, (670 - safeOpen.top - safeOpen.bottom) / 1000)
        XCTAssertEqual(viewer.scrollView.zoomScale, fitOpen, accuracy: 0.001, "it didn't refit to the larger screen")
    }

    /// A picture smaller than the screen shows at its own size; a diagram fills the screen.
    func testSmallPicturesShowAtTheirSizeAndDiagramsFill() throws {
        let small = AttachmentViewerItem(image: solidImage(CGSize(width: 100, height: 50)), accessibilityLabel: "Icon", sharpRender: nil)
        let viewer = try hostViewer(small, size: CGSize(width: 400, height: 800))
        XCTAssertEqual(viewer.scrollView.zoomScale, 1, accuracy: 0.001)
        viewerWindow?.isHidden = true

        let diagram = AttachmentViewerItem(image: solidImage(CGSize(width: 100, height: 50)), accessibilityLabel: "Diagram",
                                           sharpRender: RichContentRenderer.Request(kind: .mermaid, source: "graph LR\n A-->B", dark: false, zoom: 4))
        let filled = try hostViewer(diagram, size: CGSize(width: 400, height: 800))
        XCTAssertGreaterThan(filled.scrollView.zoomScale, 3, "the diagram doesn't fill the screen")
    }

    /// A sharper copy of a diagram swaps in without moving the zoom.
    func testSharperDiagramKeepsTheZoom() throws {
        let item = AttachmentViewerItem(image: solidImage(CGSize(width: 300, height: 150)), accessibilityLabel: "Diagram",
                                        sharpRender: RichContentRenderer.Request(kind: .mermaid, source: "graph LR\n A-->B", dark: false, zoom: 4))
        let viewer = try hostViewer(item, size: CGSize(width: 400, height: 800))
        let zoom = viewer.scrollView.zoomScale
        let frame = viewer.imageView.frame
        viewer.showSharpImage(solidImage(CGSize(width: 1200, height: 600)))
        XCTAssertEqual(viewer.scrollView.zoomScale, zoom, accuracy: 0.001)
        XCTAssertEqual(viewer.imageView.frame, frame)
        XCTAssertEqual(viewer.imageView.image?.size.width, 1200)
    }
}
