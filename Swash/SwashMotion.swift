import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// One curve and one shape for the interface Swash shows and hides itself (#396): toolbar items
/// that come with writing, the distraction-free control, the find hint, the export capsule and the
/// empty-line insert button. Sheets, menus, alerts, the keyboard and the navigation bar's own
/// hiding are left to the system, which already animates them.
///
/// Entrances and exits use the same system spring, so a change made twice in a row retargets from
/// where it is rather than starting over. With Reduce Motion on they only fade, a little faster.
enum SwashMotion {
    /// How long the spring takes to settle. Short: this is chrome, not content.
    static let duration: TimeInterval = 0.25
    /// The fade used instead when Reduce Motion is on.
    static let reducedDuration: TimeInterval = 0.15
    /// What an entering element grows from (never from nothing).
    static let enteringScale: CGFloat = 0.94

    /// Whether the person has asked for less motion. For code outside a view; views read
    /// `\.accessibilityReduceMotion` instead.
    static var reduceMotion: Bool {
        #if canImport(UIKit)
        UIAccessibility.isReduceMotionEnabled
        #elseif canImport(AppKit)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        false
        #endif
    }

    /// The animation for chrome entering or leaving: `.snappy` without bounce, or a short ease-out
    /// fade with Reduce Motion.
    static func chrome(reduceMotion: Bool = SwashMotion.reduceMotion) -> Animation {
        reduceMotion ? .easeOut(duration: reducedDuration) : .snappy(duration: duration)
    }

    /// A small control or capsule appearing and disappearing in place: it fades while growing from
    /// just under full size, anchored where it sits. Opacity only with Reduce Motion.
    static func popTransition(anchor: UnitPoint = .center, reduceMotion: Bool = SwashMotion.reduceMotion) -> AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: enteringScale, anchor: anchor))
    }

    /// Something that slides in from a screen edge and leaves the same way. Opacity only with
    /// Reduce Motion.
    static func edgeTransition(_ edge: Edge, reduceMotion: Bool = SwashMotion.reduceMotion) -> AnyTransition {
        reduceMotion ? .opacity : .move(edge: edge).combined(with: .opacity)
    }
}

/// Runs `body` with Swash's chrome animation (`SwashMotion.chrome`).
@MainActor
func withChromeAnimation<Result>(_ body: () throws -> Result) rethrows -> Result {
    try withAnimation(SwashMotion.chrome(), body)
}

#if canImport(UIKit)
extension SwashMotion {
    /// The UIKit counterpart of `chrome`: a critically damped spring of the same length, or a short
    /// ease-out with Reduce Motion. Always from the current state, so it can be interrupted.
    @MainActor
    static func animate(_ animations: @escaping () -> Void, completion: ((Bool) -> Void)? = nil) {
        if reduceMotion {
            UIView.animate(withDuration: reducedDuration, delay: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut],
                           animations: animations, completion: completion)
        } else {
            UIView.animate(withDuration: duration, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction],
                           animations: animations, completion: completion)
        }
    }
}
#endif

#Preview("Chrome entrance") {
    @Previewable @State var shown = true
    @Previewable @Environment(\.accessibilityReduceMotion) var reduceMotion
    VStack(spacing: 24) {
        Button(shown ? "Hide" : "Show") {
            withAnimation(SwashMotion.chrome(reduceMotion: reduceMotion)) { shown.toggle() }
        }
        ZStack(alignment: .topTrailing) {
            Color.secondary.opacity(0.1)
            if shown {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
                    .frame(width: 36, height: 36)
                    .background(.regularMaterial, in: Circle())
                    .padding(8)
                    .transition(SwashMotion.popTransition(anchor: .topTrailing, reduceMotion: reduceMotion))
            }
        }
        .frame(width: 240, height: 120)
    }
    .padding()
}
