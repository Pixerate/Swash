#if os(macOS)
import AppKit
import Foundation
import Testing
@testable import MacAppKitExtras

@Suite(.serialized)
@MainActor
struct ApplicationIconTests {
    private func makeIconBundle() throws -> (root: URL, bundle: Bundle) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppIconTests-\(UUID().uuidString)", isDirectory: true)
        let bundleURL = root.appendingPathComponent("TestApp.bundle", isDirectory: true)
        let contentsURL = bundleURL.appendingPathComponent("Contents", isDirectory: true)
        let resourcesURL = contentsURL.appendingPathComponent("Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resourcesURL, withIntermediateDirectories: true)

        let plist: [String: Any] = [
            "CFBundleIdentifier": "com.pixerate.Swash.TestAppIcon",
            "CFBundleName": "TestApp",
            "CFBundlePackageType": "BNDL",
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: contentsURL.appendingPathComponent("Info.plist"))

        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 64,
            pixelsHigh: 64,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemPurple.setFill()
        NSRect(x: 0, y: 0, width: 64, height: 64).fill()
        NSGraphicsContext.restoreGraphicsState()

        let pngData = rep.representation(using: .png, properties: [:])!
        try pngData.write(to: resourcesURL.appendingPathComponent("TestIcon.png"))

        let bundle = try #require(Bundle(url: bundleURL))
        return (root, bundle)
    }

    private func restoreApplicationIcon(_ original: NSImage?) {
        NSImage(named: NSImage.applicationIconName)?.setName(nil)
        _ = original?.setName(NSImage.applicationIconName)
    }

    private func findImageView(in view: NSView, matching target: NSImage) -> NSImageView? {
        if let imageView = view as? NSImageView, imageView.image === target {
            return imageView
        }
        for subview in view.subviews {
            if let found = findImageView(in: subview, matching: target) {
                return found
            }
        }
        return nil
    }

    @Test func installReplacesApplicationIconForAlertsAndPreservesSourceResourceName() throws {
        let original = NSImage(named: NSImage.applicationIconName)
        defer { restoreApplicationIcon(original) }

        let (root, bundle) = try makeIconBundle()
        defer { try? FileManager.default.removeItem(at: root) }

        let installed = ApplicationIcon.install(named: "TestIcon", from: bundle, updateDockIcon: false)
        #expect(installed)

        let alertIcon = try #require(NSAlert().icon)
        let namedIcon = NSImage(named: NSImage.applicationIconName)
        #expect(alertIcon === namedIcon)
        #expect(!String(describing: alertIcon).contains("NSImageISIconRepProvider"))
        #expect(!alertIcon.representations.isEmpty)
        #expect(bundle.image(forResource: "TestIcon")?.name() == nil)

        // Calling install a second time remains idempotent.
        let installedAgain = ApplicationIcon.install(named: "TestIcon", from: bundle, updateDockIcon: false)
        #expect(installedAgain)
        let alertIconAgain = try #require(NSAlert().icon)
        #expect(!alertIconAgain.representations.isEmpty)
    }

    @Test func documentCloseConfirmationSheetUsesInstalledApplicationIcon() throws {
        let original = NSImage(named: NSImage.applicationIconName)
        defer { restoreApplicationIcon(original) }

        let (root, bundle) = try makeIconBundle()
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(ApplicationIcon.install(named: "TestIcon", from: bundle, updateDockIcon: false))
        let installedIcon = try #require(NSImage(named: NSImage.applicationIconName))

        let docURL = root.appendingPathComponent("note.md")
        try Data("# Note\n".utf8).write(to: docURL)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }

        final class CloseDelegate: NSObject {
            @objc func document(_ document: NSDocument, shouldClose: Bool, contextInfo: UnsafeMutableRawPointer?) {}
        }
        let closeDelegate = CloseDelegate()

        let doc = NSDocument()
        doc.fileURL = docURL
        doc.fileType = "net.daringfireball.markdown"
        let controller = NSWindowController(window: window)
        doc.addWindowController(controller)
        doc.updateChangeCount(.changeDone)

        doc.canClose(
            withDelegate: closeDelegate,
            shouldClose: #selector(CloseDelegate.document(_:shouldClose:contextInfo:)),
            contextInfo: nil
        )
        if window.attachedSheet == nil {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }

        let sheet = try #require(window.attachedSheet)
        defer { window.endSheet(sheet) }
        let contentView = try #require(sheet.contentView)
        let imageView = findImageView(in: contentView, matching: installedIcon)
        #expect(imageView != nil)
        #expect(imageView?.image === installedIcon)
    }

    @Test func installReturnsFalseAndLeavesExistingIconWhenResourceMissing() throws {
        let original = NSImage(named: NSImage.applicationIconName)
        defer { restoreApplicationIcon(original) }

        let (root, bundle) = try makeIconBundle()
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(ApplicationIcon.install(named: "TestIcon", from: bundle, updateDockIcon: false))
        let before = try #require(NSImage(named: NSImage.applicationIconName))

        let missing = ApplicationIcon.install(named: "DoesNotExist", from: bundle, updateDockIcon: false)
        #expect(!missing)
        #expect(NSImage(named: NSImage.applicationIconName) === before)
    }
}
#endif
