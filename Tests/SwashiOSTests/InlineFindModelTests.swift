//
//  InlineFindModelTests.swift
//  SwashiOSTests
//
//  The toolbar's inline search: matching, stepping, the count and where the caret ends up.
//

import Foundation
import XCTest
@testable import Swash

@MainActor
final class InlineFindModelTests: XCTestCase {
    private final class FakeTarget: InlineFindTarget {
        var inlineFindString: NSString
        var inlineFindSelection = NSRange(location: 0, length: 0)
        var inlineFindHasFocus = true
        var shown: (matches: [NSRange], current: Int?)?
        var finished: (range: NSRange?, focus: Bool)?

        init(_ text: String) { inlineFindString = text as NSString }

        func showInlineFindMatches(_ matches: [NSRange], current: Int?, reveal: Bool) {
            shown = (matches, current)
        }

        func finishInlineFind(selecting range: NSRange?, focus: Bool) {
            finished = (range, focus)
        }
    }

    private func model(_ target: FakeTarget) -> InlineFindModel {
        let model = InlineFindModel()
        model.resolveTarget = { target }
        return model
    }

    func testTypingHighlightsEveryMatchAndCounts() {
        let target = FakeTarget("The cat sat on the mat with another Cat.")
        let model = model(target)
        model.begin()
        XCTAssertTrue(model.isActive)
        XCTAssertNil(model.status, "no count before anything is typed")

        model.query = "cat"
        XCTAssertEqual(model.matches.count, 2, "case-insensitive, like the find bar")
        XCTAssertEqual(model.status, "1 of 2")
        XCTAssertEqual(target.shown?.matches.count, 2)
        XCTAssertEqual(target.shown?.current, 0)

        model.query = "zebra"
        XCTAssertEqual(model.status, "Not Found")
        XCTAssertEqual(target.shown?.matches.count, 0)
    }

    func testNextAndPreviousWrapAround() {
        let target = FakeTarget("a b a b a")
        let model = model(target)
        model.begin(query: "a")
        XCTAssertEqual(model.status, "1 of 3")
        model.next()
        model.next()
        XCTAssertEqual(model.status, "3 of 3")
        model.next()
        XCTAssertEqual(model.status, "1 of 3", "next wraps to the first match")
        model.previous()
        XCTAssertEqual(model.status, "3 of 3", "previous wraps to the last match")
    }

    func testSearchStartsFromTheCaret() {
        let target = FakeTarget("cat cat cat")
        target.inlineFindSelection = NSRange(location: 5, length: 0)
        let model = model(target)
        model.begin(query: "cat")
        XCTAssertEqual(model.status, "3 of 3", "the first match at or after the caret")
    }

    func testEndingSelectsTheCurrentMatchAndGivesFocusBack() {
        let target = FakeTarget("one two one")
        let model = model(target)
        model.begin(query: "one")
        model.next()
        model.end()
        XCTAssertFalse(model.isActive)
        XCTAssertTrue(model.matches.isEmpty)
        XCTAssertEqual(target.finished?.range, NSRange(location: 8, length: 3))
        XCTAssertEqual(target.finished?.focus, true, "the editor had the keyboard when the search began")
    }

    func testReplaceHandsTheQueryToTheFindBar() {
        let target = FakeTarget("one two")
        let model = model(target)
        var replaced: String?
        model.presentReplace = { replaced = $0 }
        model.begin(query: "two")
        model.showReplace()
        XCTAssertFalse(model.isActive)
        XCTAssertEqual(replaced, "two")
        XCTAssertEqual(target.finished?.focus, false, "the find bar takes the keyboard")
    }

    func testLosingTheToolbarMovesTheSearchToTheFindBar() {
        let target = FakeTarget("one two")
        let model = model(target)
        var handedOver: String?
        model.presentFindBar = { handedOver = $0 }
        model.fieldAppeared()
        XCTAssertTrue(model.isHosted)
        model.begin(query: "two")
        model.fieldDisappeared()

        let gone = expectation(description: "hand-over")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { gone.fulfill() }
        wait(for: [gone], timeout: 2)
        XCTAssertFalse(model.isActive)
        XCTAssertEqual(handedOver, "two")
    }

    func testRebuiltToolbarKeepsTheSearch() {
        let target = FakeTarget("one two")
        let model = model(target)
        var handedOver: String?
        model.presentFindBar = { handedOver = $0 }
        model.fieldAppeared()
        model.begin(query: "two")
        // A toolbar rebuild removes the field and adds it again straight away
        model.fieldDisappeared()
        model.fieldAppeared()

        let settled = expectation(description: "settled")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { settled.fulfill() }
        wait(for: [settled], timeout: 2)
        XCTAssertTrue(model.isActive)
        XCTAssertNil(handedOver)
    }

    func testEditsRefreshTheMatches() {
        let target = FakeTarget("cat")
        let model = model(target)
        model.begin(query: "cat")
        XCTAssertEqual(model.matches.count, 1)
        target.inlineFindString = "cat cat"
        model.textDidChange()

        let refreshed = expectation(description: "refresh")
        DispatchQueue.main.async { refreshed.fulfill() }
        wait(for: [refreshed], timeout: 2)
        XCTAssertEqual(model.status, "1 of 2")
    }
}
