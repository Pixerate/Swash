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
    @Test func modelsStartInWritingUnlessTold() {
        // The document screens say what to start in (`openingActivity(isNew:)`)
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
        // An existing file opens for reading
        #expect(!second.isWriting)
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

    // MARK: Telling the editors (plan PR 3)

    @Test func writingHandlersRunOnceAsWritingStarts() {
        let model = DocumentActivityModel(startingIn: .reading)
        let owner = NSObject()
        var calls: [Bool] = []
        model.onEnterWriting(for: owner) { calls.append(model.isWriting) }
        model.enterWriting(.caret)
        // Synchronously, with the model already in writing, so the trigger can edit next
        #expect(calls == [true])
        model.enterWriting(.typing)
        #expect(calls == [true], "a document already being written told its editors again")
    }

    @Test func aSecondHandlerFromTheSameOwnerReplacesTheFirst() {
        let model = DocumentActivityModel(startingIn: .reading)
        let owner = NSObject()
        var first = 0, second = 0
        model.onEnterWriting(for: owner) { first += 1 }
        model.onEnterWriting(for: owner) { second += 1 }
        model.enterWriting(.paste)
        #expect(first == 0)
        #expect(second == 1)
    }

    @Test func readOnlyDocumentsNeverRunWritingHandlers() {
        let model = DocumentActivityModel(canWrite: false)
        var calls = 0
        model.onEnterWriting(for: model) { calls += 1 }
        model.enterWriting(.typing)
        #expect(calls == 0)
    }

    @Test func existingDocumentsOpenForReadingAndNewOnesForWriting() {
        let key = DocumentActivityModel.startInWritingKey
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        UserDefaults.standard.removeObject(forKey: key)
        #expect(DocumentActivityModel.openingActivity(isNew: false) == .reading)
        #expect(DocumentActivityModel.openingActivity(isNew: true) == .writing)
        #expect(DocumentActivityStore().model(for: nil, canWrite: true).activity == .reading)
        #expect(DocumentActivityStore().model(for: nil, canWrite: true, isNew: true).activity == .writing)
        // The tests run a Debug build, where `-startInWriting YES` opens everything for writing
        UserDefaults.standard.set(true, forKey: key)
        #expect(DocumentActivityModel.openingActivity(isNew: false) == .writing)
    }

    @Test func untitledAndEmptyDocumentsCountAsNew() {
        let file = URL(fileURLWithPath: "/tmp/notes.md")
        #expect(DocumentActivityModel.isNewDocument(text: "# Notes", fileURL: nil))
        #expect(DocumentActivityModel.isNewDocument(text: "", fileURL: file))
        #expect(DocumentActivityModel.isNewDocument(text: " \n\n", fileURL: file))
        #expect(!DocumentActivityModel.isNewDocument(text: "# Notes", fileURL: file))
    }

    @Test func aStoreAsksWhetherTheDocumentIsNewOnlyWhenItMakesAModel() {
        let store = DocumentActivityStore()
        var asked = 0
        func isNew() -> Bool { asked += 1; return false }
        let first = store.model(for: nil, canWrite: true, isNew: isNew())
        let again = store.model(for: nil, canWrite: true, isNew: isNew())
        #expect(first === again)
        #expect(asked == 1)
    }
}
