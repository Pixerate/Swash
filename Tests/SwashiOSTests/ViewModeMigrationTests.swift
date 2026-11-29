//
//  ViewModeMigrationTests.swift
//  SwashiOSTests
//
//  Split view was removed (docs/READING_AND_WRITING.md, principle 4). A view mode stored before
//  then (`@SceneStorage("viewMode")`) must still read back, with "Split" opening as Formatted.
//

import SwiftUI
import Testing
@testable import Swash

@MainActor
struct ViewModeMigrationTests {
    @Test("Stored view modes read back", arguments: [
        ("Source", ViewMode.edit),
        ("Formatted", ViewMode.preview),
        ("Split", ViewMode.preview),
    ])
    func storedValueReadsBack(stored: String, expected: ViewMode) {
        #expect(ViewMode(rawValue: stored) == expected)
    }

    @Test func unknownValueIsRejected() {
        #expect(ViewMode(rawValue: "Preview") == nil)
        #expect(ViewMode(rawValue: "") == nil)
    }

    @Test func onlySourceAndFormattedRemain() {
        #expect(ViewMode.allCases == [.edit, .preview])
        #expect(ViewMode.menuOrder == [.preview, .edit])
        // Writing a mode back stores its own name, never "Split"
        #expect(ViewMode.allCases.map(\.rawValue) == ["Source", "Formatted"])
    }

    /// `@AppStorage` reads a `RawRepresentable` through `init(rawValue:)`, as `@SceneStorage` does;
    /// a "Split" left in the store must come back as Formatted rather than the default or a crash.
    @Test func storedSplitMigratesThroughAppStorage() {
        let suiteName = "ViewModeMigrationTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set("Split", forKey: "viewMode")
        let storage = AppStorage(wrappedValue: ViewMode.edit, "viewMode", store: defaults)
        #expect(storage.wrappedValue == .preview)
    }
}
