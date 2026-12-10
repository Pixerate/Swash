//
//  HelpCommands.swift
//  Swash
//
//  The Help menu: Swash Help opens the user guide that ships in the app, read-only, and Swash
//  Support… opens the support page. App-only: kept out of the Quick Look extension (GOTCHAS #119).
//

#if os(macOS)
import AppKit
import SwiftUI

enum SwashHelp {
    /// The support page, the same one the App Store listing gives (docs/APP_STORE_LISTING.md).
    static let supportURL = URL(string: "https://pixerate.com/support")!

    /// `Swash/Help/Swash Guide.md`. The `Help` folder is copied into the app's Resources as a
    /// folder (an explicit folder in the project), so the guide's relative image links still
    /// point at `Help/images` (GOTCHAS #194).
    static var guideURL: URL? {
        Bundle.main.url(forResource: "Swash Guide", withExtension: "md", subdirectory: "Help")
    }

    /// Whether `url` is inside the app bundle, like the guide. Such files open read-only, so
    /// nothing is ever saved over them.
    static func isInAppBundle(_ url: URL?) -> Bool {
        guard let url else { return false }
        return DocumentSaveRecovery.isInsideApp(url)
    }

    /// Opens the guide as a document, or brings its window forward if it's already open.
    static func openGuide() {
        guard let url = guideURL else {
            NSSound.beep()
            return
        }
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
            if let error {
                NSApp.presentError(error)
            }
        }
    }
}

/// Help › Swash Help (⌘?) and Help › Swash Support…, in place of SwiftUI's default Help item,
/// which looks for a help book Swash doesn't have.
struct HelpCommands: Commands {
    @Environment(\.openURL) private var openURL

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button("Swash Help") { SwashHelp.openGuide() }
                .keyboardShortcut("?", modifiers: .command)
            Button("Swash Support…") { openURL(SwashHelp.supportURL) }
        }
    }
}
#endif
