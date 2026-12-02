//
//  WritingPartnerMenuPreview.swift
//  Swash
//
//  While a writing partner mode is highlighted in a menu (the toolbar switch, or Edit › Writing
//  Partner), its card plays its demo in a panel beside the menu, so the difference between the
//  modes can be seen before choosing one.
//
//  SwiftUI builds these menus and owns their delegates, so a proxy delegate is put in front of
//  SwiftUI's when a menu starts tracking: it shows the panel on `menu(_:willHighlight:)` and passes
//  everything else on.
//

#if os(macOS)
import AppKit
import ObjectiveC
import SwiftUI

@MainActor
enum WritingPartnerMenuPreview {
    private static var observer: NSObjectProtocol?
    private static var endObserver: NSObjectProtocol?
    private static var proxyKey: UInt8 = 0
    private static let panel = PreviewPanel()

    /// Starts watching menus. Called once at launch.
    static func install() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
        ) { note in
            guard let menu = note.object as? NSMenu else { return }
            MainActor.assumeIsolated { attach(to: menu) }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { panel.orderOut(nil) }
        }
    }

    /// The mode an item chooses, by its title (SwiftUI's items carry nothing else).
    static func mode(for item: NSMenuItem?) -> WritingPartnerMode? {
        guard let item else { return nil }
        return WritingPartnerMode.allCases.first { $0.title == item.title }
    }

    /// A menu of modes is one with an item for each mode.
    static func isModeMenu(_ menu: NSMenu) -> Bool {
        WritingPartnerMode.allCases.allSatisfy { mode in menu.items.contains { $0.title == mode.title } }
    }

    /// Puts the proxy in front of `menu`'s delegate when `menu`, or a submenu of it, lists the modes.
    private static func attach(to menu: NSMenu) {
        var menus = [menu]
        while let next = menus.popLast() {
            if isModeMenu(next) { installProxy(on: next) }
            menus += next.items.compactMap(\.submenu)
        }
    }

    private static func installProxy(on menu: NSMenu) {
        if let proxy = objc_getAssociatedObject(menu, &proxyKey) as? MenuDelegateProxy {
            // SwiftUI may have put its own delegate back
            if menu.delegate !== proxy {
                proxy.original = menu.delegate
                menu.delegate = proxy
            }
            return
        }
        let proxy = MenuDelegateProxy(original: menu.delegate)
        objc_setAssociatedObject(menu, &proxyKey, proxy, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        menu.delegate = proxy
    }

    /// Shows `mode`'s card under `anchor` (a screen rect), for the toolbar switch's tooltip. The
    /// panel lets clicks through, so clicking the switch opens its menu straight away (a popover
    /// would take that click to close itself).
    static func showCard(_ mode: WritingPartnerMode, isPaused: Bool, note: String?, below anchor: NSRect) {
        panel.show(PreviewContent(mode: mode, isPaused: isPaused, note: note), below: anchor)
    }

    static func hideCard() {
        panel.orderOut(nil)
    }

    fileprivate static func highlight(_ item: NSMenuItem?, in menu: NSMenu) {
        guard let mode = mode(for: item), let menuWindow = window(showing: menu) else {
            panel.orderOut(nil)
            return
        }
        panel.show(mode, beside: menuWindow.frame, at: NSEvent.mouseLocation)
    }

    /// The window a tracking menu is drawn in: the visible menu window under the pointer, else the
    /// one opened last (a submenu, when the keyboard moved into it).
    private static func window(showing menu: NSMenu) -> NSWindow? {
        let menuWindows = NSApp.windows.filter { $0.isVisible && $0.level.rawValue >= NSWindow.Level.popUpMenu.rawValue && $0 !== panel }
        let mouse = NSEvent.mouseLocation
        return menuWindows.first { $0.frame.contains(mouse) } ?? menuWindows.last
    }
}

/// Passes everything to SwiftUI's own delegate, and tells the preview what's highlighted.
private final class MenuDelegateProxy: NSObject, NSMenuDelegate {
    weak var original: NSMenuDelegate?

    init(original: NSMenuDelegate?) {
        self.original = original
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        original?.menu?(menu, willHighlight: item)
        MainActor.assumeIsolated { WritingPartnerMenuPreview.highlight(item, in: menu) }
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || (original?.responds(to: selector) ?? false)
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
        if let original, original.responds(to: selector) { return original }
        return super.forwardingTarget(for: selector)
    }
}

/// A borderless panel above menus, holding the highlighted mode's card.
@MainActor
private final class PreviewPanel: NSPanel {
    private let hosting = NSHostingView(rootView: PreviewContent(mode: .copyedit))
    private var content: PreviewContent?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true
        hidesOnDeactivate = true
        isReleasedWhenClosed = false
        collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        contentView = hosting
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Shows `mode`'s card beside `menuFrame`, level with the pointer, on whichever side has room.
    func show(_ mode: WritingPartnerMode, beside menuFrame: NSRect, at pointer: NSPoint) {
        setContent(PreviewContent(mode: mode))
        let size = hosting.fittingSize
        let screen = (NSScreen.screens.first { $0.frame.intersects(menuFrame) } ?? NSScreen.main)?.visibleFrame ?? menuFrame
        let gap: CGFloat = 6
        var x = menuFrame.maxX + gap
        if x + size.width > screen.maxX { x = menuFrame.minX - gap - size.width }
        let anchorY = menuFrame.contains(pointer) ? pointer.y : menuFrame.maxY - 20
        var y = anchorY - size.height / 2
        y = min(max(y, screen.minY), screen.maxY - size.height)
        setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        orderFront(nil)
    }

    /// Shows `content` centred under `anchor`, or above it when there's no room below.
    func show(_ content: PreviewContent, below anchor: NSRect) {
        setContent(content)
        let size = hosting.fittingSize
        let screen = (NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main)?.visibleFrame ?? anchor
        let gap: CGFloat = 6
        var x = anchor.midX - size.width / 2
        x = min(max(x, screen.minX), screen.maxX - size.width)
        var y = anchor.minY - gap - size.height
        if y < screen.minY { y = anchor.maxY + gap }
        setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        orderFront(nil)
    }

    private func setContent(_ new: PreviewContent) {
        guard new != content || !isVisible else { return }
        content = new
        // A new view, so its demo starts from the empty line
        hosting.rootView = new
    }
}

private struct PreviewContent: View, Equatable {
    let mode: WritingPartnerMode
    var isPaused = false
    var note: String? = nil

    var body: some View {
        WritingPartnerModeCard(mode: mode, isPaused: isPaused, note: note)
            .padding(14)
            .frame(width: 300)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.5)))
            .padding(1)
    }
}

/// Where a SwiftUI view is on screen, for placing a panel next to it.
@MainActor
final class ScreenAnchor {
    fileprivate weak var view: NSView?

    var screenFrame: NSRect? {
        guard let view, let window = view.window else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }
}

/// Put behind a view (`.background`) to fill in its `ScreenAnchor`.
struct ScreenAnchorView: NSViewRepresentable {
    let anchor: ScreenAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        anchor.view = nsView
    }
}

#Preview("Menu preview card") {
    PreviewContent(mode: .ghostwrite)
        .padding()
}
#endif
