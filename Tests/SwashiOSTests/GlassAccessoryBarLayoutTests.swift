//
//  GlassAccessoryBarLayoutTests.swift
//  SwashiOSTests
//
//  A bar too narrow for its items scrolls them rather than squeezing one to nothing. The capsule's
//  "hug the items" width constraint was at the buttons' compression resistance, so on an
//  iPhone 18 Pro the formatting bar's last button collapsed to zero width and Auto Layout
//  alternated between the two solutions inside the keyboard's layout pass, which never returned
//  (GOTCHAS #145).
//

import UIKit
import XCTest
@testable import Swash

@MainActor
final class GlassAccessoryBarLayoutTests: XCTestCase {
    private var window: UIWindow?

    override func tearDown() async throws {
        await MainActor.run {
            window?.isHidden = true
            window = nil
        }
    }

    private func layOut(itemCount: Int, width: CGFloat) throws -> GlassAccessoryBar {
        let items = (0..<itemCount).map { index in
            GlassAccessoryBar.iconButton(symbol: index.isMultiple(of: 2) ? "bold" : "list.bullet", label: "Item \(index)")
        }
        let dismiss = GlassAccessoryBar.trailingButton(symbol: "keyboard.chevron.compact.down", label: "Hide Keyboard",
                                                       action: UIAction { _ in })
        let bar = GlassAccessoryBar(items: items, trailing: dismiss, groupedInCapsule: true)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        self.window = window
        window.frame = CGRect(x: 0, y: 0, width: width, height: 200)
        bar.frame = CGRect(x: 0, y: 0, width: width, height: GlassAccessoryBar.height)
        window.addSubview(bar)
        window.isHidden = false
        bar.layoutIfNeeded()
        return bar
    }

    func testItemsThatDoNotFitKeepTheirWidthAndScroll() throws {
        let bar = try layOut(itemCount: 14, width: 402)
        for (index, item) in bar.itemViews.enumerated() {
            XCTAssertGreaterThan(item.frame.width, 20, "item \(index) was squeezed")
            XCTAssertFalse(item.hasAmbiguousLayout, "item \(index) has an ambiguous layout")
        }
        let scroll = try XCTUnwrap(bar.itemViews.first?.superview?.superview as? UIScrollView)
        XCTAssertGreaterThan(scroll.contentSize.width, scroll.bounds.width, "the items should scroll")
    }

    func testItemsThatFitAreHugged() throws {
        let bar = try layOut(itemCount: 3, width: 402)
        let stack = try XCTUnwrap(bar.itemViews.first?.superview)
        let scroll = try XCTUnwrap(stack.superview as? UIScrollView)
        XCTAssertEqual(scroll.bounds.width, stack.bounds.width + 16, accuracy: 0.5, "the capsule should hug its items")
    }
}
