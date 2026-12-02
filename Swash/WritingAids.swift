//
//  WritingAids.swift
//  Swash
//
//  Focus dimming and typewriter scrolling: writing aids that belong to the document being written
//  (docs/READING_AND_WRITING.md, principle 5; READING_AND_WRITING_PLAN.md, section 4). Each open
//  document has its own (`DocumentActivityModel.aids`), copied from the starting point here when it
//  enters writing. Turning an aid on or off in a document writes the starting point too, so the
//  next document starts with the last choice. Distraction-free writing is per window and isn't one
//  of these (it's never applied on entry).
//
//  Foundation only: compiled into every target that compiles `Swash/` (the Quick Look extension
//  included, GOTCHAS #119) and into the Shortcuts test runner, and read by intents off the main
//  actor.
//

import Foundation

nonisolated enum FocusUnit: String, CaseIterable, Identifiable, Sendable {
    case paragraph
    case sentence

    var id: String { rawValue }
    var title: String { self == .paragraph ? "Paragraph" : "Sentence" }
}

/// One document's writing aids, or the starting point new writing takes them from. The unit is
/// kept while Focus is off, so turning it back on returns to the same unit.
nonisolated struct WritingAids: Equatable, Sendable {
    var focusMode = false
    var focusUnit: FocusUnit = .paragraph
    var typewriter = false

    /// The Focus unit to dim around, or nil for none.
    var focus: FocusUnit? { focusMode ? focusUnit : nil }
}

/// What a shortcut asked for one document's aids (`OpenDocumentIntent`): nil leaves that aid at the
/// starting point.
nonisolated struct WritingAidsRequest: Equatable, Sendable {
    var focusMode: Bool? = nil
    var typewriter: Bool? = nil

    var isEmpty: Bool { focusMode == nil && typewriter == nil }

    func applied(to aids: WritingAids) -> WritingAids {
        var aids = aids
        if let focusMode { aids.focusMode = focusMode }
        if let typewriter { aids.typewriter = typewriter }
        return aids
    }
}

/// Defaults keys, and the starting point they make. Nonisolated so intents can use them off the
/// main actor.
nonisolated enum WritingDefaults {
    /// The person's choice: what writing starts with (Settings › Writing, and the last aid turned
    /// on or off in a document).
    static let focusMode = "focusMode"
    static let focusUnit = "focusUnit"
    static let typewriterScrolling = "typewriterScrolling"

    /// Set by the Swash Writing Focus filter while its system Focus is on, and removed when it
    /// ends. While set, they override the person's choice as the starting point, without changing it.
    static let focusFilterFocusMode = "focusFilterFocusMode"
    static let focusFilterFocusUnit = "focusFilterFocusUnit"
    static let focusFilterTypewriterScrolling = "focusFilterTypewriterScrolling"

    /// The person's choice, from Settings › Writing and the last change in a document.
    static func chosenAids(in defaults: UserDefaults = .standard) -> WritingAids {
        WritingAids(focusMode: defaults.bool(forKey: focusMode),
                    focusUnit: defaults.string(forKey: focusUnit).flatMap(FocusUnit.init(rawValue:)) ?? .paragraph,
                    typewriter: defaults.bool(forKey: typewriterScrolling))
    }

    /// The Focus filter's aids while its Focus is on; nil otherwise.
    static func focusFilterAids(in defaults: UserDefaults = .standard) -> WritingAids? {
        guard defaults.object(forKey: focusFilterFocusMode) != nil else { return nil }
        return WritingAids(focusMode: defaults.bool(forKey: focusFilterFocusMode),
                           focusUnit: defaults.string(forKey: focusFilterFocusUnit).flatMap(FocusUnit.init(rawValue:)) ?? .paragraph,
                           typewriter: defaults.bool(forKey: focusFilterTypewriterScrolling))
    }

    /// What a document entering writing starts with: the Focus filter's aids while its Focus is
    /// on, otherwise the person's choice.
    static func startingAids(in defaults: UserDefaults = .standard) -> WritingAids {
        focusFilterAids(in: defaults) ?? chosenAids(in: defaults)
    }

    /// Makes `aids` the person's choice (Settings, Set Writing Mode).
    static func choose(_ aids: WritingAids, in defaults: UserDefaults = .standard) {
        defaults.set(aids.focusMode, forKey: focusMode)
        defaults.set(aids.focusUnit.rawValue, forKey: focusUnit)
        defaults.set(aids.typewriter, forKey: typewriterScrolling)
    }

    /// Remembers what changed from `old` to `new` in a document as the person's choice, leaving the
    /// aids that didn't change as they were.
    static func remember(changeFrom old: WritingAids, to new: WritingAids, in defaults: UserDefaults = .standard) {
        if new.focusMode != old.focusMode { defaults.set(new.focusMode, forKey: focusMode) }
        if new.focusUnit != old.focusUnit { defaults.set(new.focusUnit.rawValue, forKey: focusUnit) }
        if new.typewriter != old.typewriter { defaults.set(new.typewriter, forKey: typewriterScrolling) }
    }

    /// Sets (a Focus started) or clears (it ended) the Focus filter's override.
    static func setFocusFilter(_ aids: WritingAids?, in defaults: UserDefaults = .standard) {
        if let aids {
            defaults.set(aids.focusMode, forKey: focusFilterFocusMode)
            defaults.set(aids.focusUnit.rawValue, forKey: focusFilterFocusUnit)
            defaults.set(aids.typewriter, forKey: focusFilterTypewriterScrolling)
        } else {
            defaults.removeObject(forKey: focusFilterFocusMode)
            defaults.removeObject(forKey: focusFilterFocusUnit)
            defaults.removeObject(forKey: focusFilterTypewriterScrolling)
        }
    }
}
