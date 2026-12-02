//
//  WritingAidsTests.swift
//  SwashiOSTests
//
//  Writing aids belong to each document (docs/READING_AND_WRITING.md, principle 5;
//  READING_AND_WRITING_PLAN.md, section 4 and PR 8): a document's aids are copied from the starting
//  point as it enters writing, turning one on or off remembers it as the next starting point, and
//  two open documents keep their own.
//

import Foundation
import SwiftUI
import Testing
@testable import Swash

@MainActor
final class WritingAidsTests {
    private let suiteName = "com.pixerate.SwashiOSTests.WritingAids.\(UUID().uuidString)"
    private let defaults: UserDefaults

    init() {
        defaults = UserDefaults(suiteName: suiteName)!
        WritingDefaults.choose(WritingAids(), in: defaults)
    }

    deinit {
        UserDefaults().removePersistentDomain(forName: suiteName)
    }

    // MARK: Seeding

    @Test func enteringWritingCopiesTheStartingPoint() {
        let model = DocumentActivityModel(startingIn: .reading, defaults: defaults)
        // Chosen after the document opened: entering writing reads the starting point then
        let chosen = WritingAids(focusMode: true, focusUnit: .sentence, typewriter: true)
        WritingDefaults.choose(chosen, in: defaults)
        model.enterWriting(.caret)
        #expect(model.aids == chosen)
    }

    @Test func aNewDocumentStartsWithTheStartingPoint() {
        let chosen = WritingAids(focusMode: false, focusUnit: .paragraph, typewriter: true)
        WritingDefaults.choose(chosen, in: defaults)
        let model = DocumentActivityModel.opening(isNew: true, defaults: defaults)
        #expect(model.isWriting)
        #expect(model.aids == chosen)
    }

    @Test func writingOptionsComeFromTheDocumentsAids() {
        let model = DocumentActivityModel(startingIn: .writing, defaults: defaults)
        model.changeAids(WritingAids(focusMode: true, focusUnit: .sentence, typewriter: true))
        let options = WritingOptions(activity: model.activity, focus: model.aids.focus,
                                     typewriter: model.aids.typewriter, readableColumn: false)
        #expect(options.focus == .sentence)
        #expect(options.typewriter)
    }

    /// Settings' Focus unit is kept while Focus is off, so turning it on returns to the same unit.
    @Test func focusIsNilWhileFocusModeIsOff() {
        let aids = WritingAids(focusMode: false, focusUnit: .sentence, typewriter: false)
        #expect(aids.focus == nil)
        #expect(WritingAids(focusMode: true, focusUnit: .sentence).focus == .sentence)
    }

    // MARK: Remembering

    @Test func turningAnAidOnRemembersItAsTheStartingPoint() {
        let model = DocumentActivityModel(startingIn: .writing, defaults: defaults)
        var aids = model.aids
        aids.typewriter = true
        model.changeAids(aids)
        #expect(model.aids.typewriter)
        #expect(defaults.bool(forKey: WritingDefaults.typewriterScrolling))
        // The next document starts with it
        let next = DocumentActivityModel.opening(isNew: true, defaults: defaults)
        #expect(next.aids.typewriter)
    }

    /// Only the aid that changed is written, so another document's earlier change isn't undone.
    @Test func changingOneAidLeavesTheOtherDefaultsAlone() {
        let first = DocumentActivityModel(startingIn: .writing, defaults: defaults)
        let second = DocumentActivityModel(startingIn: .writing, defaults: defaults)
        var aids = first.aids
        aids.focusMode = true
        first.changeAids(aids)
        var other = second.aids
        other.typewriter = true
        second.changeAids(other)
        #expect(WritingDefaults.chosenAids(in: defaults) == WritingAids(focusMode: true, typewriter: true))
    }

    @Test func changingTheFocusUnitIsRemembered() {
        let model = DocumentActivityModel(startingIn: .writing, defaults: defaults)
        var aids = model.aids
        aids.focusUnit = .sentence
        model.changeAids(aids)
        #expect(defaults.string(forKey: WritingDefaults.focusUnit) == FocusUnit.sentence.rawValue)
    }

    // MARK: Separate documents

    @Test func twoDocumentsKeepSeparateAids() {
        let first = DocumentActivityModel(startingIn: .writing, defaults: defaults)
        let second = DocumentActivityModel(startingIn: .writing, defaults: defaults)
        first.changeAids(WritingAids(focusMode: true, focusUnit: .paragraph, typewriter: true))
        #expect(first.aids.focusMode && first.aids.typewriter)
        #expect(second.aids == WritingAids(), "turning aids on in one document changed another")
        second.changeAids(WritingAids(focusMode: false, focusUnit: .paragraph, typewriter: false))
        #expect(first.aids.focusMode && first.aids.typewriter, "the other document's aids changed")
    }

    /// A document being read when the starting point changes takes it on entering writing, while
    /// one already being written keeps its own.
    @Test func aDocumentBeingWrittenKeepsItsAidsWhenAnotherChanges() {
        let writing = DocumentActivityModel(startingIn: .writing, defaults: defaults)
        let reading = DocumentActivityModel(startingIn: .reading, defaults: defaults)
        let other = DocumentActivityModel(startingIn: .writing, defaults: defaults)
        other.changeAids(WritingAids(focusMode: true, focusUnit: .paragraph, typewriter: false))
        #expect(writing.aids == WritingAids())
        reading.enterWriting(.caret)
        #expect(reading.aids.focusMode)
    }

    // MARK: Menus

    @Test func theFocusedValueCarriesTheDocumentsAids() {
        let model = DocumentActivityModel(startingIn: .writing, defaults: defaults)
        let control = WritingAidsControl(model)
        control.change(WritingAids(focusMode: true))
        #expect(model.aids.focusMode)
        #expect(WritingAidsControl(model).aids.focusMode)
        model.aidsBinding.wrappedValue.typewriter = true
        #expect(model.aids.typewriter)
        #expect(defaults.bool(forKey: WritingDefaults.typewriterScrolling))
    }

    // MARK: The Focus filter

    @Test func theFocusFilterOverridesTheStartingPointUntilItEnds() {
        WritingDefaults.setFocusFilter(WritingAids(focusMode: true, focusUnit: .sentence), in: defaults)
        let during = DocumentActivityModel(startingIn: .reading, defaults: defaults)
        during.enterWriting(.caret)
        #expect(during.aids.focus == .sentence)
        #expect(!WritingDefaults.chosenAids(in: defaults).focusMode, "the filter overwrote the person's choice")
        WritingDefaults.setFocusFilter(nil, in: defaults)
        let after = DocumentActivityModel(startingIn: .reading, defaults: defaults)
        after.enterWriting(.caret)
        #expect(after.aids == WritingAids())
    }
}
