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

    /// Keeps the render in the test result (the test host is sandboxed, so files would land in its container).
    private func attachSnapshot(_ rep: NSBitmapImageRep, named name: String) throws {
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]), "Failed to encode \(name)")
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Where each line of a light render starts, in points: rows with dark text or controls, grouped
    /// into bands, with the leftmost dark pixel of each. A gap under 2 pt stays in its band (it can
    /// separate a descender from its line). The window's own edges are left out.
    private func lineStarts(in rep: NSBitmapImageRep, viewWidth: CGFloat) -> [CGFloat] {
        let scale = CGFloat(rep.pixelsWide) / viewWidth
        let columns = stride(from: Int(10 * scale), to: rep.pixelsWide - Int(20 * scale), by: 2)
        var starts: [CGFloat] = []
        var band: Int?
        var gap = 0
        for y in 0..<rep.pixelsHigh {
            let start = columns.first { x in
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                return 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent < 0.6
            }
            if let start {
                band = min(band ?? start, start)
                gap = 0
            } else if let finished = band {
                gap += 1
                if CGFloat(gap) >= 2 * scale {
                    starts.append(CGFloat(finished) / scale)
                    band = nil
                }
            }
        }
        return starts
    }

    func testSettingsFootersAreLeftAlignedAndCaptureSnapshots() throws {
        // The host app's own defaults: put the person's last Settings tab back afterwards
        let savedTab = UserDefaults.standard.object(forKey: WritingPartnerDefaults.settingsTabKey)
        defer { UserDefaults.standard.set(savedTab, forKey: WritingPartnerDefaults.settingsTabKey) }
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
                try attachSnapshot(rep, named: "\(tab)-\(mode)")

                // Every row in General has a label at the leading edge, so a line that starts further in
                // is the last line of a right-aligned footer.
                if tab == "general" && !dark {
                    let starts = lineStarts(in: rep, viewWidth: hosting.bounds.width)
                    XCTAssertGreaterThan(starts.count, 5, "Expected General to render its rows")
                    XCTAssertEqual(starts.filter { $0 > 100 }, [], "Footer lines start away from the leading edge")
                }
            }
        }
    }
}
#endif
