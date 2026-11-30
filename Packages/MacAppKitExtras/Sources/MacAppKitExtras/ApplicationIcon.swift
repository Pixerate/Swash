//
//  ApplicationIcon.swift
//  MacAppKitExtras
//
//  Registers the app bundle's compiled asset-catalog icon under NSImage.applicationIconName so
//  NSAlert and NSDocument confirmation sheets render it in-process instead of faulting through
//  IconServices (which can fall back to the generic application-bundle placeholder grid).
//

#if os(macOS)
import AppKit

@MainActor
public enum ApplicationIcon {
    /// Loads `resourceName` from `bundle` (`Assets.car` / `.icns`) and registers a copy under
    /// `NSImage.applicationIconName` so `NSAlert` and `NSDocument` sheets always show the real
    /// multi-representation app icon in-process. Optionally assigns `applicationIconImage`.
    @discardableResult
    public static func install(
        named resourceName: String = "AppIcon",
        from bundle: Bundle = .main,
        updateDockIcon: Bool = true
    ) -> Bool {
        guard let raw = bundle.image(forResource: NSImage.Name(resourceName)),
              let icon = raw.copy() as? NSImage else {
            return false
        }
        NSImage(named: NSImage.applicationIconName)?.setName(nil)
        let registered = icon.setName(NSImage.applicationIconName)
        if updateDockIcon {
            NSApplication.shared.applicationIconImage = icon
        }
        return registered
    }
}
#endif
