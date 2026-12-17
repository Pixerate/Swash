//
//  AttachmentViewer.swift
//  Swash
//
//  The full-screen viewer for an image, Mermaid diagram or display formula in the iOS editor: tap
//  one while reading (or an image while writing, or double-tap a diagram) and it opens here, to
//  pinch or double-tap to zoom and drag to pan. Swipe down, Done or Escape closes it. Images are
//  reloaded at full resolution; diagrams and formulas are drawn again larger, so they stay sharp
//  when zoomed.
//

#if os(iOS)
import SwiftUI
import UIKit

/// What the viewer shows: the picture to start with, what VoiceOver calls it, and for a diagram or
/// formula, the sharper rendering to swap in once it's drawn.
struct AttachmentViewerItem {
    var image: UIImage
    var accessibilityLabel: String
    /// A diagram or formula drawn larger, laid out as in the editor.
    var sharpRender: RichContentRenderer.Request?
    /// Whether the picture is a diagram or formula, which fills the screen; a photo smaller than the
    /// screen is shown at its own size.
    var isRendering: Bool { sharpRender != nil }

    /// How many times larger than in the editor a diagram is drawn for the viewer.
    static let diagramZoom: CGFloat = 4
    /// Point size formulas are typeset at for the viewer (the editor uses the body size).
    static let formulaFontSize: CGFloat = 72

    /// The viewer's item for an editor attachment, or nil when there's nothing worth showing: an image
    /// that couldn't be loaded (the editor shows a placeholder for it) or a GenUI block.
    static func item(for attachment: ImageTextAttachment, baseURL: URL?, dark: Bool) -> AttachmentViewerItem? {
        if MarkdownEditorStyler.editingCaretOffset(inRichBlock: attachment.rawMarkdown, alt: attachment.alt) != nil {
            guard let image = attachment.image else { return nil }
            let isDiagram = attachment.alt == RichContentRenderer.Kind.mermaid.attachmentAlt
            let render = richSource(fromRawMarkdown: attachment.rawMarkdown).map {
                isDiagram
                    ? RichContentRenderer.Request(kind: .mermaid, source: $0, dark: dark, zoom: diagramZoom)
                    : RichContentRenderer.Request(kind: .displayMath, source: $0, dark: dark, fontSize: formulaFontSize)
            }
            return AttachmentViewerItem(image: image, accessibilityLabel: isDiagram ? "Diagram" : "Formula", sharpRender: render)
        }
        let url = MarkdownParser.cleanImageURLAndTitle(attachment.urlString).url
        guard !url.isEmpty, let image = MarkdownParser.resolveImage(urlString: url, baseURL: baseURL) else { return nil }
        let alt = attachment.alt.trimmingCharacters(in: .whitespacesAndNewlines)
        return AttachmentViewerItem(image: image, accessibilityLabel: alt.isEmpty ? "Image" : alt, sharpRender: nil)
    }

    /// The TeX or Mermaid source of a collapsed block's Markdown: inside its ``` / ~~~ fence or $$ pair.
    static func richSource(fromRawMarkdown raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("$$") {
            var body = trimmed.dropFirst(2)
            if body.hasSuffix("$$") { body = body.dropLast(2) }
            let source = body.trimmingCharacters(in: .whitespacesAndNewlines)
            return source.isEmpty ? nil : source
        }
        guard let fence = ["```", "~~~"].first(where: trimmed.hasPrefix) else { return nil }
        var lines = trimmed.components(separatedBy: "\n")
        lines.removeFirst()
        if let last = lines.last, last.trimmingCharacters(in: .whitespaces).hasPrefix(fence) { lines.removeLast() }
        let source = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return source.isEmpty ? nil : source
    }
}

/// Shows one picture full screen, to zoom and pan. Presented over the editor, which shows through as
/// the picture is swiped away.
final class AttachmentViewerController: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private(set) var item: AttachmentViewerItem
    let scrollView = UIScrollView()
    let imageView = UIImageView()
    private let backdrop = UIView()
    private let doneButton = UIButton(configuration: .glass())
    private var dismissPan: UIPanGestureRecognizer!
    /// The size the scroll view's content was fitted to, to refit when it changes (rotating, folding).
    private var fittedBounds: CGSize = .zero
    /// The renderer request whose result is showing (or awaited), so a change of appearance draws again.
    private var shownRender: RichContentRenderer.Request?

    init(item: AttachmentViewerItem) {
        self.item = item
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var prefersHomeIndicatorAutoHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.accessibilityViewIsModal = true

        backdrop.backgroundColor = .systemBackground
        backdrop.frame = view.bounds
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(backdrop)

        scrollView.frame = view.bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.delegate = self
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.decelerationRate = .fast
        scrollView.backgroundColor = .clear
        view.addSubview(scrollView)

        imageView.image = item.image
        imageView.contentMode = .scaleAspectFit
        imageView.frame = CGRect(origin: .zero, size: item.image.size)
        imageView.isAccessibilityElement = true
        imageView.accessibilityLabel = item.accessibilityLabel
        imageView.accessibilityTraits = .image
        imageView.accessibilityHint = "Pinch to zoom."
        scrollView.addSubview(imageView)
        scrollView.contentSize = imageView.frame.size

        var done = UIButton.Configuration.glass()
        done.title = "Done"
        doneButton.configuration = done
        doneButton.addAction(UIAction { [weak self] _ in self?.close() }, for: .primaryActionTriggered)
        doneButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(doneButton)
        NSLayoutConstraint.activate([
            doneButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            doneButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
        ])

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        dismissPan = UIPanGestureRecognizer(target: self, action: #selector(handleDismissPan(_:)))
        dismissPan.delegate = self
        view.addGestureRecognizer(dismissPan)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _: UITraitCollection) in
            self.requestSharpRender()
        }
        requestSharpRender()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard scrollView.bounds.size != fittedBounds, scrollView.bounds.width > 0, scrollView.bounds.height > 0 else { return }
        // Fitted before (or not yet zoomed): fit again; zoomed in: keep the zoom where it still fits
        let wasFitted = fittedBounds == .zero || scrollView.zoomScale <= scrollView.minimumZoomScale + 0.0001
        fittedBounds = scrollView.bounds.size
        updateZoomScales()
        if wasFitted || scrollView.zoomScale < scrollView.minimumZoomScale {
            scrollView.zoomScale = scrollView.minimumZoomScale
        }
        centerImage()
    }

    /// The picture's content size: the first picture's size in points. A sharper copy swapped in later
    /// draws into the same frame, so the zoom doesn't jump.
    private var contentSize: CGSize { imageView.bounds.size }

    /// The zoom that fits the whole picture on screen, and how far in it can go.
    private func updateZoomScales() {
        let content = contentSize
        guard content.width > 0, content.height > 0 else { return }
        let bounds = scrollView.bounds.inset(by: view.safeAreaInsets)
        let fit = min(bounds.width / content.width, bounds.height / content.height)
        // A photo smaller than the screen shows at its own size; a diagram fills the screen
        let minimum = item.isRendering ? fit : min(fit, 1)
        let image = imageView.image ?? item.image
        let pixelsAcross = image.size.width * image.scale
        let screenScale = max(traitCollection.displayScale, 1)
        // Down to two screen pixels per picture pixel, and at least 4× the fitted size
        let pixelLimit = pixelsAcross / (content.width * screenScale) * 2
        scrollView.minimumZoomScale = minimum
        scrollView.maximumZoomScale = max(minimum * 4, pixelLimit, 1)
    }

    /// Keeps a picture smaller than the screen centred.
    private func centerImage() {
        let bounds = scrollView.bounds.size
        let frame = imageView.frame.size
        let horizontal = max(0, (bounds.width - frame.width) / 2)
        let vertical = max(0, (bounds.height - frame.height) / 2)
        scrollView.contentInset = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerImage() }

    // MARK: Sharper rendering

    /// Draws a diagram or formula again, larger, in the current appearance, and swaps it in.
    private func requestSharpRender() {
        guard var render = item.sharpRender else { return }
        let dark = traitCollection.userInterfaceStyle == .dark
        render = RichContentRenderer.Request(kind: render.kind, source: render.source, dark: dark, fontSize: render.fontSize, zoom: render.zoom)
        guard render != shownRender else { return }
        shownRender = render
        RichContentRenderer.shared.render(render) { [weak self] outcome in
            guard let self, self.shownRender == render, case .rendered(let rendered) = outcome else { return }
            self.showSharpImage(rendered.image)
        }
    }

    /// Swaps in the sharper picture, drawn into the same frame (so the zoom stays put) when its shape
    /// matches, otherwise refitted.
    func showSharpImage(_ image: UIImage) {
        guard image.size.width > 0, image.size.height > 0 else { return }
        let current = contentSize
        imageView.image = image
        let sameShape = current.height > 0 && abs(image.size.width / image.size.height - current.width / current.height) < 0.02
        if !sameShape {
            // Keep the content's width, take the new picture's shape
            let size = CGSize(width: current.width, height: current.width * image.size.height / image.size.width)
            let zoom = scrollView.zoomScale
            scrollView.zoomScale = 1
            imageView.frame = CGRect(origin: .zero, size: size)
            scrollView.contentSize = size
            updateZoomScales()
            scrollView.zoomScale = max(scrollView.minimumZoomScale, min(zoom, scrollView.maximumZoomScale))
        } else {
            updateZoomScales()
        }
        centerImage()
    }

    // MARK: Gestures

    private var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }

    /// Zooms in on the point tapped, or back out to the whole picture.
    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        if scrollView.zoomScale > scrollView.minimumZoomScale + 0.0001 {
            scrollView.setZoomScale(scrollView.minimumZoomScale, animated: !reduceMotion)
            return
        }
        let target = min(scrollView.maximumZoomScale, max(scrollView.minimumZoomScale * 2.5, 1))
        let point = recognizer.location(in: imageView)
        let size = CGSize(width: scrollView.bounds.width / target, height: scrollView.bounds.height / target)
        scrollView.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height),
                        animated: !reduceMotion)
    }

    /// Swipe down only while the whole picture is showing (zoomed in, a drag pans) and at its top.
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === dismissPan else { return true }
        let velocity = dismissPan.velocity(in: view)
        let atTop = scrollView.contentOffset.y <= -scrollView.contentInset.top + 1
        return scrollView.zoomScale <= scrollView.minimumZoomScale + 0.0001 && atTop && velocity.y > abs(velocity.x)
    }

    @objc private func handleDismissPan(_ recognizer: UIPanGestureRecognizer) {
        let translation = recognizer.translation(in: view)
        let progress = min(1, max(0, translation.y) / max(view.bounds.height / 2, 1))
        switch recognizer.state {
        case .changed:
            scrollView.transform = CGAffineTransform(translationX: translation.x * 0.3, y: max(0, translation.y))
            backdrop.alpha = 1 - progress * 0.8
            doneButton.alpha = 1 - progress * 2
        case .ended, .cancelled:
            let velocity = recognizer.velocity(in: view).y
            if recognizer.state == .ended, translation.y > 120 || velocity > 900 {
                swipeAway(velocity: velocity)
            } else {
                let restore = {
                    self.scrollView.transform = .identity
                    self.backdrop.alpha = 1
                    self.doneButton.alpha = 1
                }
                if reduceMotion {
                    UIView.animate(withDuration: 0.2, animations: restore)
                } else {
                    UIView.animate(springDuration: 0.35, bounce: 0.15, initialSpringVelocity: 0, animations: restore)
                }
            }
        default:
            break
        }
    }

    /// Carries the picture off the bottom of the screen and closes (with Reduce Motion, just fades).
    private func swipeAway(velocity: CGFloat) {
        if reduceMotion {
            close()
            return
        }
        let distance = view.bounds.height - scrollView.transform.ty
        let duration = min(0.3, max(0.15, Double(distance / max(velocity, 1))))
        UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseOut]) {
            self.scrollView.transform.ty = self.view.bounds.height
            self.backdrop.alpha = 0
            self.doneButton.alpha = 0
        } completion: { _ in
            self.dismiss(animated: false)
        }
    }

    func close() {
        dismiss(animated: true)
    }

    override func accessibilityPerformEscape() -> Bool {
        close()
        return true
    }

    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(title: "Close", action: #selector(closeFromKeyboard), input: UIKeyCommand.inputEscape)]
    }

    override var canBecomeFirstResponder: Bool { true }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
        UIAccessibility.post(notification: .screenChanged, argument: imageView)
    }

    @objc private func closeFromKeyboard() { close() }
}

private extension AttachmentViewerItem {
    /// A sample picture for previews.
    static func preview(width: CGFloat, height: CGFloat, label: String) -> AttachmentViewerItem {
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height)).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            UIColor.systemIndigo.setFill()
            UIBezierPath(ovalIn: CGRect(x: width * 0.2, y: height * 0.2, width: width * 0.6, height: height * 0.6)).fill()
        }
        return AttachmentViewerItem(image: image, accessibilityLabel: label, sharpRender: nil)
    }
}

#Preview("Photo") {
    AttachmentViewerController(item: .preview(width: 1600, height: 1000, label: "A teal photo"))
}

#Preview("Small image") {
    AttachmentViewerController(item: .preview(width: 120, height: 80, label: "An icon"))
}

#Preview("Diagram", traits: .landscapeLeft) {
    AttachmentViewerController(item: AttachmentViewerItem(
        image: MarkdownParser.placeholderImage(alt: "Mermaid Diagram"), accessibilityLabel: "Diagram",
        sharpRender: RichContentRenderer.Request(kind: .mermaid, source: "graph LR\n  A --> B --> C", dark: false, zoom: 4)))
}
#endif
