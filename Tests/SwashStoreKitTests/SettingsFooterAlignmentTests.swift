//
//  SettingsFooterAlignmentTests.swift
//  SwashMacTests
//

#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import Swash

@MainActor
final class SettingsFooterAlignmentTests: XCTestCase {
    private func makeHostedView<V: View>(_ view: V, width: CGFloat = 500, dark: Bool = false) -> (NSWindow, NSHostingView<V>) {
        let hosting = NSHostingView(rootView: view)
        hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: 800)
        let fitting = hosting.fittingSize
        let height = max(fitting.height, 200)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        return (window, hosting)
    }

    private func captureRep(_ view: NSView) -> NSBitmapImageRep? {
        let bounds = view.bounds
        guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        view.cacheDisplay(in: bounds, to: rep)
        return rep
    }

    private func saveSnapshot(_ rep: NSBitmapImageRep, to path: String) throws {
        guard let png = rep.representation(using: .png, properties: [:]) else {
            XCTFail("Failed to encode PNG for \(path)")
            return
        }
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: url)
    }

    /// Returns true if any pixel in the given point rectangle is noticeably darker than the light form background.
    private func hasDarkInk(in rep: NSBitmapImageRep, viewWidth: CGFloat, viewHeight: CGFloat, rect: CGRect) -> Bool {
        let scaleX = CGFloat(rep.pixelsWide) / viewWidth
        let scaleY = CGFloat(rep.pixelsHigh) / viewHeight
        let minX = max(0, Int(rect.minX * scaleX))
        let maxX = min(rep.pixelsWide - 1, Int(rect.maxX * scaleX))
        let minY = max(0, Int(rect.minY * scaleY))
        let maxY = min(rep.pixelsHigh - 1, Int(rect.maxY * scaleY))
        guard minX <= maxX, minY <= maxY else { return false }

        for y in minY...maxY {
            for x in minX...maxX {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let lum = 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
                if lum < 0.85 {
                    return true
                }
            }
        }
        return false
    }

    func testSettingsFootersAreLeftAlignedAndCaptureSnapshots() throws {
        let snapshotDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("swash-settings-snapshots", isDirectory: true)
            .path
        print("SNAPSHOT_DIR=\(snapshotDir)")
        let tabs = ["general", "appearance", "writing", "account"]

        for tab in tabs {
            UserDefaults.standard.set(tab, forKey: WritingPartnerDefaults.settingsTabKey)
            for dark in [false, true] {
                let (window, hosting) = makeHostedView(SettingsView(), width: 500, dark: dark)
                defer { window.close() }
                guard let rep = captureRep(hosting) else {
                    XCTFail("Failed to capture \(tab)")
                    continue
                }
                let mode = dark ? "dark" : "light"
                try saveSnapshot(rep, to: "\(snapshotDir)/\(tab)-\(mode).png")

                if tab == "general" && !dark {
                    // In GeneralSettingsView (500 pt wide), the Editor footer's second line sits at y ≈ 186..204 pt.
                    // When right-aligned, x = 26..100 pt is empty background; when left-aligned, "previewing documents." starts at x ≈ 26 pt.
                    let leadingLine2Rect = CGRect(x: 26, y: 186, width: 74, height: 18)
                    XCTAssertTrue(
                        hasDarkInk(in: rep, viewWidth: hosting.bounds.width, viewHeight: hosting.bounds.height, rect: leadingLine2Rect),
                        "Expected Editor footer line 2 to be left-aligned at the leading margin"
                    )
                }
            }
        }
    }
}
#endif
