#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import QuartzCore

/// An attachment that can be drawn part-way through fading in.
protocol FadingAttachment: AnyObject {
    /// When its fade began (`CACurrentMediaTime`), or nil once it is fully drawn.
    var fadeStart: CFTimeInterval? { get set }
}

/// A Mermaid diagram's first render, replacing its "Mermaid Diagram" badge, fades in instead of
/// appearing all at once. Re-renders while the diagram is edited swap straight away: they happen
/// as the person types, and motion there would only get in the way.
///
/// The attachment draws itself at the fade's opacity (`alpha(since:)`), so the fade follows the
/// diagram wherever layout moves it (renders landing above it push it down). A timer redraws the
/// fading attachments until they are done.
enum RichPreviewFade {
    static let duration: TimeInterval = 0.2

    /// With Reduce Motion on the fade is kept, as it moves nothing, but shortened (as
    /// `SwashMotion.reducedDuration`, which isn't used here so the test harnesses that compile the
    /// editor need no more files).
    static let reducedDuration: TimeInterval = 0.15

    static var currentDuration: TimeInterval {
        #if canImport(UIKit)
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        #elseif canImport(AppKit)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #endif
        return reduceMotion ? reducedDuration : duration
    }

    /// The opacity to draw at, `fadeStart` seconds into the fade: Swash's ease-out,
    /// cubic-bezier(0.23, 1, 0.32, 1), so the diagram is legible almost at once.
    static func alpha(since fadeStart: CFTimeInterval?) -> CGFloat {
        guard let fadeStart else { return 1 }
        let t = (CACurrentMediaTime() - fadeStart) / currentDuration
        if t >= 1 { return 1 }
        if t <= 0 { return 0 }
        return CGFloat(easeOut(t))
    }

    /// Starts the fade for the image attachment at `location` (a text storage offset).
    static func fadeIn(attachmentAt location: Int, in textView: PlatformTextView) {
        let storage = textStorage(of: textView)
        guard location >= 0, location < storage.length,
              let attachment = storage.attribute(.attachment, at: location, effectiveRange: nil) as? FadingAttachment else { return }
        attachment.fadeStart = CACurrentMediaTime()
        Ticker.shared.watch(textView)
    }

    // MARK: Redrawing

    #if canImport(UIKit)
    typealias PlatformTextView = UITextView
    private static func textStorage(of textView: UITextView) -> NSTextStorage { textView.textStorage }
    private static func layoutManager(of textView: UITextView) -> NSLayoutManager? { textView.layoutManager }
    #elseif canImport(AppKit)
    typealias PlatformTextView = NSTextView
    private static func textStorage(of textView: NSTextView) -> NSTextStorage { textView.textStorage ?? NSTextStorage() }
    private static func layoutManager(of textView: NSTextView) -> NSLayoutManager? { textView.layoutManager }
    #endif

    /// Redraws fading attachments about sixty times a second, and stops once none are left.
    private final class Ticker {
        static let shared = Ticker()
        private var textViews: [WeakTextView] = []
        private var timer: Timer?

        private struct WeakTextView { weak var view: PlatformTextView? }

        func watch(_ textView: PlatformTextView) {
            if !textViews.contains(where: { $0.view === textView }) { textViews.append(WeakTextView(view: textView)) }
            guard timer == nil else { return }
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        private func tick() {
            textViews.removeAll { view in
                guard let textView = view.view else { return true }
                return !RichPreviewFade.redrawFading(in: textView)
            }
            if textViews.isEmpty {
                timer?.invalidate()
                timer = nil
            }
        }
    }

    /// Redraws the attachments still fading in `textView`, ending finished fades. False once none are left.
    private static func redrawFading(in textView: PlatformTextView) -> Bool {
        let storage = textStorage(of: textView)
        guard let layoutManager = layoutManager(of: textView), storage.length > 0 else { return false }
        var fading = false
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let attachment = value as? FadingAttachment, attachment.fadeStart != nil else { return }
            if alpha(since: attachment.fadeStart) >= 1 { attachment.fadeStart = nil } else { fading = true }
            layoutManager.invalidateDisplay(forCharacterRange: range)
        }
        return fading
    }

    // MARK: Easing

    /// cubic-bezier(0.23, 1, 0.32, 1) at time `t`, solved for x by Newton's method.
    private static func easeOut(_ t: Double) -> Double {
        let (x1, y1, x2, y2) = (0.23, 1.0, 0.32, 1.0)
        func bezier(_ s: Double, _ p1: Double, _ p2: Double) -> Double {
            let u = 1 - s
            return 3 * u * u * s * p1 + 3 * u * s * s * p2 + s * s * s
        }
        func slope(_ s: Double, _ p1: Double, _ p2: Double) -> Double {
            let u = 1 - s
            return 3 * u * u * p1 + 6 * u * s * (p2 - p1) + 3 * s * s * (1 - p2)
        }
        var s = t
        for _ in 0..<8 {
            let dx = bezier(s, x1, x2) - t
            let d = slope(s, x1, x2)
            if abs(dx) < 1e-5 || abs(d) < 1e-6 { break }
            s = min(1, max(0, s - dx / d))
        }
        return bezier(s, y1, y2)
    }
}

extension RichPreviewFade {
    #if canImport(UIKit)
    typealias PlatformImage = UIImage
    #elseif canImport(AppKit)
    typealias PlatformImage = NSImage
    #endif

    /// `image` at `alpha`, rounded to twentieths so a fade makes at most twenty images. Image
    /// attachments return this from `image(forBounds:textContainer:characterIndex:)` while fading.
    static func faded(_ image: PlatformImage, alpha: CGFloat, cache: inout [Int: PlatformImage]) -> PlatformImage {
        let step = Int((alpha * 20).rounded())
        if let cached = cache[step] { return cached }
        let fraction = CGFloat(step) / 20
        #if canImport(UIKit)
        let format = UIGraphicsImageRendererFormat.preferred()
        format.scale = image.scale
        let faded = UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(at: .zero, blendMode: .normal, alpha: fraction)
        }
        #elseif canImport(AppKit)
        let faded = NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: fraction)
            return true
        }
        #endif
        cache[step] = faded
        return faded
    }
}
