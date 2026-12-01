//
//  ViewMode.swift
//  Swash
//

import Foundation

enum ViewMode: String, CaseIterable, Identifiable {
    case edit = "Source"
    case preview = "Formatted"

    /// Reads a stored view mode (`@SceneStorage("viewMode")` on iOS). Split view was removed
    /// (docs/READING_AND_WRITING.md, principle 4): a stored "Split" opens as Formatted.
    init?(rawValue: String) {
        switch rawValue {
        case "Source": self = .edit
        case "Formatted", "Split": self = .preview
        default: return nil
        }
    }

    var id: String { self.rawValue }

    var icon: String {
        switch self {
        case .edit: return "text.alignleft"
        case .preview: return "character.cursor.ibeam"
        }
    }

    /// Order of the View menu items (⌘1, ⌘2): the default view first.
    static let menuOrder: [ViewMode] = [.preview, .edit]

    var tooltip: String {
        switch self {
        case .edit: return "Show Markdown source (⌘2)"
        case .preview: return "Show formatted text (⌘1)"
        }
    }
}
