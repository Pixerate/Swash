//
//  DocumentActivityTests.swift
//  SwashiOSTests
//
//  Reading and writing (docs/READING_AND_WRITING.md, principle 1): a document moves from reading to
//  writing one way only, a read-only document never enters writing, and each file a window shows
//  gets its own state (docs/READING_AND_WRITING_PLAN.md, PR 1).
//

import Foundation
import Testing
@testable import Swash

@MainActor
struct DocumentActivityTests {
    @Test func documentsStartInWritingForNow() {
        // Until existing documents open for reading (plan PR 6), nothing changes for people
        let model = DocumentActivityModel()
        #expect(model.activity == .writing)
        #expect(model.isWriting)
        #expect(model.canWrite)
    }

    @Test("Every trigger moves reading to writing", arguments: WritingTrigger.allCases)
    func triggerEntersWriting(trigger: WritingTrigger) {
        let model = DocumentActivityModel(startingIn: .reading)
        #expect(!model.isWriting)
        #expect(model.enterWriting(trigger))
        #expect(model.activity == .writing)
    }

    @Test func writingIsOneWay() {
        let model = DocumentActivityModel(startingIn: .reading)
        model.enterWriting(.caret)
        // Further triggers keep it in writing and still let the edit go ahead
        for trigger in WritingTrigger.allCases {
            #expect(model.enterWriting(trigger))
            #expect(model.isWriting)
        }
    }

    @Test("A read-only document ignores every trigger", arguments: WritingTrigger.allCases)
    func readOnlyIgnoresTriggers(trigger: WritingTrigger) {
        let model = DocumentActivityModel(canWrite: false)
        #expect(model.activity == .reading, "a read-only document started in writing")
        #expect(!model.enterWriting(trigger))
        #expect(model.activity == .reading)
    }

    @Test func readOnlyCantStartInWriting() {
        let model = DocumentActivityModel(canWrite: false, startingIn: .writing)
        #expect(!model.isWriting)
    }

    @Test func sameFileKeepsItsModel() {
        let store = DocumentActivityStore()
        let url = URL(fileURLWithPath: "/tmp/a.md")
        let model = store.model(for: url, canWrite: true)
        #expect(store.model(for: url, canWrite: true) === model)
        #expect(store.model(for: nil, canWrite: true) !== model)
    }

    @Test func newModelWhenTheDocumentIDChanges() {
        // A folder window switching files is opening another document: it starts afresh
        let store = DocumentActivityStore()
        let first = store.model(for: URL(fileURLWithPath: "/tmp/a.md"), canWrite: true)
        let second = store.model(for: URL(fileURLWithPath: "/tmp/b.md"), canWrite: true)
        #expect(second !== first)
        #expect(second.isWriting)
        // Coming back to the first file is opening it again, too
        #expect(store.model(for: URL(fileURLWithPath: "/tmp/a.md"), canWrite: true) !== first)
    }

    @Test func newModelWhenTheDocumentBecomesReadOnly() {
        let store = DocumentActivityStore()
        let url = URL(fileURLWithPath: "/tmp/a.md")
        let editable = store.model(for: url, canWrite: true)
        let locked = store.model(for: url, canWrite: false)
        #expect(locked !== editable)
        #expect(!locked.canWrite)
        #expect(!locked.isWriting)
    }
}
