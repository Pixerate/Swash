//
//  WritingPartnerOverlay.swift
//  Swash
//
//  What the writing partner (#61) shows over the Mac editor. It draws in layers over the text view
//  and never touches the text. The look is a Flair text treatment (#100), `ribbon-curl` unless
//  another is chosen in Settings › Writing; this file says where the text is and which stage is
//  playing, and Flair plans and draws it:
//  - `checking`: a sweep across a word or line the partner looked at and left alone;
//  - `caret`: its own insertion point, in the partner's colour and with no name tag, as the editor
//    package's `AgentTextDirector` moves it (#878);
//  - `selecting`, then `typing`: it selects the word it's fixing and types the new word over it
//    (drawn here, not written into the text, until the edit lands);
//  - `landed`: what changed, as the treatment shows it (a ribbon, a tint), until it fades.
//  With Reduce Motion on, Flair holds each stage still and fades it.
//
//  A treatment's layers are either behind the text or above it, so a ribbon can pass under the
//  letters and back over them. The layers above are this view's. The layers behind are drawn by the
//  text view itself, between its background and its glyphs (`SwashLayoutManager.drawBackground`
//  calls `drawUnderText`), because a view over the text can't draw under it.
//

#if os(macOS)
import AppKit
import FlairEffects
import PixerateCore
import QuartzCore

final class WritingPartnerOverlay: NSView {
    /// The partner's colour: its cursor, selection and marks, distinct from the person's. The
    /// Swash accent (docs/BRAND.md), stronger under Increase Contrast (#316). Created once: an
    /// unnamed dynamic colour isn't equal to another one (GOTCHAS #61).
    static let tint = NSColor(name: "SwashPartnerTint") { appearance in
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua, .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua])
        switch dark {
        case .accessibilityHighContrastDarkAqua: return NSColor(srgbRed: 0xF7 / 255, green: 0xA8 / 255, blue: 1, alpha: 1)
        case .accessibilityHighContrastAqua: return NSColor(srgbRed: 0x9A / 255, green: 0, blue: 0xAB / 255, alpha: 1)
        case .darkAqua: return NSColor(srgbRed: 0xEE / 255, green: 0x6B / 255, blue: 1, alpha: 1)
        default: return NSColor(srgbRed: 0xC8 / 255, green: 0, blue: 0xDE / 255, alpha: 1)
        }
    }

    static var reduceMotion: Bool { reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// For the editor audit, whose timing checks would otherwise follow the Mac's Reduce Motion
    /// setting (`Tests/EditorAudit/InteractionRunner.swift`). The app never sets it.
    static var reduceMotionOverride: Bool?

    override var isFlipped: Bool { true }

    private(set) var suggestionPrompt: SuggestionPromptView?
    private(set) var introductionView: PartnerIntroductionView?
    private(set) var introductionSheetWindow: NSWindow?
    private(set) var undoReminderView: PartnerUndoReminderView?
    /// The choices a click on a mark opened.
    private(set) var choicesView: PartnerChoicesView?
    /// The small arrows that tie the structural prompt and the choices to their words.
    private var promptArrow: PartnerCalloutArrowView?
    private var choicesArrow: PartnerCalloutArrowView?

    var hasActiveChoices: Bool { choicesView != nil }

    var hasActiveSuggestion: Bool {
        suggestionPrompt != nil && suggestionPrompt?.isHidden == false
    }

    var activeSuggestion: JazzTextSuggestion? {
        suggestionPrompt?.currentSuggestion
    }

    var hasActiveIntroduction: Bool {
        introductionSheetWindow != nil || (introductionView != nil && introductionView?.isHidden == false)
    }

    var hasActiveUndoReminder: Bool {
        undoReminderView != nil && undoReminderView?.isHidden == false
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let localPoint = convert(point, from: superview)
        if let intro = introductionView, !intro.isHidden, intro.window == nil || intro.window === window {
            if intro.frame.contains(localPoint) {
                return intro.hitTest(localPoint)
            }
        }
        if let reminder = undoReminderView, !reminder.isHidden {
            if reminder.frame.contains(localPoint) {
                return reminder.hitTest(localPoint)
            }
        }
        if let prompt = suggestionPrompt, !prompt.isHidden {
            if prompt.frame.contains(localPoint) {
                return prompt.hitTest(localPoint)
            }
        }
        if let choices = choicesView, choices.frame.contains(localPoint) {
            return choices.hitTest(localPoint)
        }
        return nil
    }

    /// The part of the overlay that's on screen (the text view scrolls under its clip view).
    private var visibleArea: NSRect {
        let visible = superview?.visibleRect ?? visibleRect
        return visible.isEmpty ? bounds : visible
    }

    /// Puts `arrow` on the edge of `frame` that faces `anchor`, pointing at it.
    private func placeArrow(_ arrow: inout PartnerCalloutArrowView?, edge: PartnerCallout.Edge, frame: NSRect, anchor: NSRect) {
        let view = arrow ?? PartnerCalloutArrowView(frame: .zero)
        if view.superview !== self { addSubview(view) }
        arrow = view
        let size = PartnerCalloutArrowView.size
        view.edge = edge
        switch edge {
        case .below, .above:
            let x = min(max(anchor.minX + min(anchor.width, 40) / 2, frame.minX + 12), frame.maxX - 12)
            let y = edge == .below ? frame.minY - size.height + 1 : frame.maxY - 1
            view.frame = NSRect(x: x - size.width / 2, y: y, width: size.width, height: size.height)
        case .trailing:
            view.frame = NSRect(x: frame.minX - size.height + 1, y: frame.midY - size.width / 2, width: size.height, height: size.width)
        }
        view.needsDisplay = true
    }

    // MARK: Choices (a click on a mark)

    /// Shows `choices` in a callout under the clicked word (over it when there's no room). It
    /// takes clicks but never the keyboard, so Tab and Esc still reach the text view.
    func showChoices(_ choices: PartnerChoices, at rect: CGRect, onChoose: @escaping (PartnerChoices.Action) -> Void) {
        let view = choicesView ?? PartnerChoicesView(frame: .zero)
        if view.superview !== self { addSubview(view) }
        choicesView = view
        view.configure(with: choices, onChoose: onChoose)
        let size = view.fittingSize
        let placed = PartnerCallout.place(size: size, anchor: rect, avoiding: nil, visible: visibleArea,
                                          order: [.below, .above], gap: 6)
        view.frame = placed.frame
        placeArrow(&choicesArrow, edge: placed.edge, frame: placed.frame, anchor: rect)
        NSAccessibility.post(element: view, notification: .layoutChanged)
    }

    func hideChoices() {
        choicesView?.removeFromSuperview()
        choicesView = nil
        choicesArrow?.removeFromSuperview()
        choicesArrow = nil
    }

    init(in textView: NSTextView) {
        super.init(frame: textView.bounds)
        wantsLayer = true
        layer?.masksToBounds = false
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { nil }

    // MARK: Structural Suggestion Prompt

    /// Shows a structural suggestion (`suggestion`) as a callout pointing at `rect`, the lines it
    /// would change: above them, else below, else beside them, and never on `caretLine`, the line
    /// the person is typing on.
    func showSuggestionPrompt(
        suggestion: JazzTextSuggestion,
        original: String? = nil,
        at rect: NSRect,
        avoiding caretLine: NSRect? = nil,
        onAccept: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        let prompt: SuggestionPromptView
        if let existing = suggestionPrompt {
            prompt = existing
        } else {
            prompt = SuggestionPromptView(frame: .zero)
            addSubview(prompt)
            suggestionPrompt = prompt
        }

        prompt.configure(with: suggestion, original: original, onAccept: onAccept, onDismiss: onDismiss)
        let size = SuggestionPromptView.preferredSize(for: suggestion, original: original)

        let placed = PartnerCallout.place(size: size, anchor: rect, avoiding: caretLine, visible: visibleArea,
                                          order: [.above, .below, .trailing], gap: 8)
        prompt.frame = placed.frame
        prompt.isHidden = false
        placeArrow(&promptArrow, edge: placed.edge, frame: placed.frame, anchor: rect)

        if Self.reduceMotion {
            prompt.alphaValue = 1.0
        } else {
            prompt.alphaValue = 0.0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                prompt.animator().alphaValue = 1.0
            }
        }
    }

    /// Hides and removes the active structural suggestion prompt.
    func hideSuggestionPrompt() {
        promptArrow?.removeFromSuperview()
        promptArrow = nil
        guard let prompt = suggestionPrompt, !prompt.isHidden else { return }
        if Self.reduceMotion {
            prompt.isHidden = true
            prompt.removeFromSuperview()
            suggestionPrompt = nil
        } else {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.15
                prompt.animator().alphaValue = 0.0
            }, completionHandler: { [weak self, weak prompt] in
                prompt?.isHidden = true
                prompt?.removeFromSuperview()
                if self?.suggestionPrompt === prompt {
                    self?.suggestionPrompt = nil
                }
            })
        }
    }

    // MARK: First-Run Introduction & First-Undo Reminder (#112)

    /// Shows the first-run introduction prompt. When a document window is available, presents it
    /// as a native macOS sheet attached to the window; otherwise falls back to an in-place overlay.
    func showIntroduction(
        at rect: NSRect,
        onChooseMode: @escaping (WritingPartnerMode) -> Void,
        onRequirePro: @escaping () -> Void = {},
        onDismiss: @escaping () -> Void
    ) {
        let intro: PartnerIntroductionView
        if let existing = introductionView {
            intro = existing
        } else {
            intro = PartnerIntroductionView(frame: NSRect(origin: .zero, size: PartnerIntroductionView.preferredSize))
            introductionView = intro
        }

        let isSubscribed = WritingBandleaderFactory.isPixerateAvailable()
        let targetWindow = window ?? enclosingScrollView?.window
        if let targetWindow {
            intro.isPresentedAsSheet = true
            intro.configure(
                onChooseMode: { [weak self] mode in
                    self?.hideIntroduction()
                    onChooseMode(mode)
                },
                onRequirePro: { [weak self] in
                    self?.hideIntroduction()
                    onRequirePro()
                },
                isSubscribed: isSubscribed,
                onDismiss: { [weak self] in
                    self?.hideIntroduction()
                    onDismiss()
                }
            )

            if introductionSheetWindow == nil {
                let sheet = NSWindow(
                    contentRect: NSRect(origin: .zero, size: PartnerIntroductionView.preferredSize),
                    styleMask: [.titled],
                    backing: .buffered,
                    defer: false
                )
                sheet.contentView = intro
                sheet.titleVisibility = .hidden
                sheet.titlebarAppearsTransparent = true
                sheet.isMovable = false
                sheet.defaultButtonCell = intro.copyeditButton.cell as? NSButtonCell
                introductionSheetWindow = sheet
                targetWindow.beginSheet(sheet, completionHandler: nil)
                intro.copyeditButton.keyEquivalent = "\r"
            }
        } else {
            intro.isPresentedAsSheet = false
            if intro.superview !== self {
                intro.removeFromSuperview()
                addSubview(intro)
            }
            intro.configure(
                onChooseMode: onChooseMode,
                onRequirePro: onRequirePro,
                isSubscribed: isSubscribed,
                onDismiss: onDismiss
            )
            let size = PartnerIntroductionView.preferredSize
            let margin: CGFloat = 12
            let originX = max(margin, min(rect.minX, max(margin, bounds.width - size.width - margin)))
            var originY = rect.maxY + 8
            if originY + size.height > bounds.height - margin {
                originY = max(margin, rect.minY - size.height - 8)
            }
            intro.frame = NSRect(origin: NSPoint(x: originX, y: originY), size: size)
            intro.layoutSubtreeIfNeeded()
            intro.isHidden = false
            intro.alphaValue = 1.0
        }
        intro.startSamplePreview()
    }

    /// Hides and dismisses the first-run introduction note or sheet.
    func hideIntroduction() {
        if let sheet = introductionSheetWindow {
            if let parent = sheet.sheetParent ?? window ?? enclosingScrollView?.window {
                parent.endSheet(sheet)
            }
            sheet.orderOut(nil)
            introductionSheetWindow = nil
        }
        guard let intro = introductionView else { return }
        intro.isHidden = true
        intro.removeFromSuperview()
        introductionView = nil
    }

    /// Shows a quiet, non-modal reminder the first time a partner fix is undone.
    func showUndoReminder(
        at rect: NSRect,
        onPause: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        let reminder: PartnerUndoReminderView
        if let existing = undoReminderView {
            reminder = existing
        } else {
            reminder = PartnerUndoReminderView(frame: .zero)
            addSubview(reminder)
            undoReminderView = reminder
        }

        reminder.configure(onPause: onPause, onDismiss: onDismiss)
        let size = PartnerUndoReminderView.preferredSize
        let margin: CGFloat = 12
        let originX = max(margin, min(rect.minX, max(margin, bounds.width - size.width - margin)))
        var originY = rect.maxY + 6
        if originY + size.height > bounds.height - margin {
            originY = max(margin, rect.minY - size.height - 6)
        }
        reminder.frame = NSRect(origin: NSPoint(x: originX, y: originY), size: size)
        reminder.layoutSubtreeIfNeeded()
        reminder.isHidden = false
        reminder.alphaValue = 1.0
    }

    /// Hides and removes the first-undo reminder.
    func hideUndoReminder() {
        guard let reminder = undoReminderView else { return }
        reminder.isHidden = true
        reminder.removeFromSuperview()
        undoReminderView = nil
    }

    /// The overlay of `textView`, added on first use.
    static func overlay(for textView: NSTextView) -> WritingPartnerOverlay {
        if let existing = textView.subviews.compactMap({ $0 as? WritingPartnerOverlay }).first {
            existing.frame = textView.bounds
            return existing
        }
        let overlay = WritingPartnerOverlay(in: textView)
        textView.addSubview(overlay)
        return overlay
    }

    /// Line rectangles of `range` (storage offsets) in the text view's coordinates.
    static func rects(for range: NSRange, in textView: NSTextView) -> [NSRect] {
        guard let layoutManager = textView.layoutManager, let container = textView.textContainer,
              let storage = textView.textStorage, NSMaxRange(range) <= storage.length else { return [] }
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var rects: [NSRect] = []
        layoutManager.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                              in: container) { rect, _ in
            rects.append(rect.offsetBy(dx: textView.textContainerOrigin.x, dy: textView.textContainerOrigin.y))
        }
        return rects.filter { $0.width > 0.5 && $0.height > 0.5 }
    }

    /// The insertion point's rectangle at `location` (storage offset): the left edge of the
    /// character there, or the right edge of the one before at the end of a line or the text.
    static func caretRect(at location: Int, in textView: NSTextView) -> NSRect? {
        guard let layoutManager = textView.layoutManager, let container = textView.textContainer,
              let storage = textView.textStorage else { return nil }
        let origin = textView.textContainerOrigin
        if storage.length == 0 {
            let font = (textView.typingAttributes[.font] as? NSFont) ?? textView.font ?? NSFont.systemFont(ofSize: 14)
            let height = max(14, layoutManager.defaultLineHeight(for: font))
            return NSRect(x: origin.x + container.lineFragmentPadding - 1, y: origin.y, width: 2, height: height)
        }
        let string = storage.string as NSString
        let clamped = min(max(0, location), string.length)
        if clamped == string.length, string.character(at: string.length - 1) == 0x0A {
            let extra = layoutManager.extraLineFragmentUsedRect
            if extra.height > 0 {
                return NSRect(x: extra.minX - 1, y: extra.minY, width: 2, height: extra.height)
                    .offsetBy(dx: origin.x, dy: origin.y)
            }
        }
        let atLineEnd = clamped >= string.length || string.character(at: clamped) == 0x0A
        let index = atLineEnd ? max(0, clamped - 1) : clamped
        let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
        let glyph = layoutManager.boundingRect(forGlyphRange: glyphs, in: container)
        let line = layoutManager.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        let x = atLineEnd ? glyph.maxX : glyph.minX
        return NSRect(x: x - 1, y: line.minY, width: 2, height: line.height)
            .offsetBy(dx: origin.x, dy: origin.y)
    }

    // MARK: The treatment

    /// The chosen treatment with the partner's values, resolved once for a style and appearance.
    struct Look {
        let id: String
        let dark: Bool
        let stages: FlairJSON

        func plan(_ stage: FlairTextTreatmentStage, at time: Double, over target: FlairTreatmentTarget) -> FlairTextTreatmentPlan {
            FlairTextTreatments.planResolved(stages, stage: stage, time: max(0, time), target: target,
                                             reduceMotion: WritingPartnerOverlay.reduceMotion)
        }
    }

    /// The look for a treatment id (the default when it's unknown) in a light or dark appearance:
    /// `colorHex` (the partner's tint by default), the treatment's dark variant where it has one,
    /// and a name tag over the caret when `nameTag` (for agents, #152).
    static func look(id: String, dark: Bool, colorHex: String? = nil, nameTag: Bool = false) -> Look? {
        guard let treatment = FlairTextTreatments.treatment(id: id)
                ?? FlairTextTreatments.treatment(id: WritingPartnerDefaults.defaultStyle)
                ?? FlairTextTreatments.all.first else { return nil }
        let values = treatment.values(values: [
            "color": .string(colorHex.flatMap { FlairRGBA(hex: $0) != nil ? $0 : nil } ?? rgba(tint)?.hex ?? "#C800DE"),
            "darkTheme": .bool(dark),
            "nameTag": .bool(nameTag),
        ])
        return Look(id: treatment.id, dark: dark, stages: FlairTextTreatments.resolve(treatment, values: values))
    }

    static func isDark(_ view: NSView) -> Bool {
        view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    static func rgba(_ color: NSColor?) -> FlairRGBA? {
        guard let c = color?.usingColorSpace(.sRGB) else { return nil }
        return FlairRGBA(Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent), Double(c.alphaComponent))
    }

    /// A colour as `view` shows it. A system colour (the text's, the page's) read outside a drawing
    /// pass resolves in the appearance the thread last drew in, which need not be the view's.
    static func rgba(_ color: NSColor?, in view: NSView) -> FlairRGBA? {
        var resolved: FlairRGBA?
        view.effectiveAppearance.performAsCurrentDrawingAppearance { resolved = rgba(color) }
        return resolved
    }

    nonisolated static func caret(_ rect: NSRect) -> FlairTreatmentCaret {
        FlairTreatmentCaret(x: Double(rect.midX), y: Double(rect.minY), height: Double(rect.height))
    }

    private let renderer = FlairTextTreatmentRenderer()
    private var look: Look?

    // MARK: Under the text

    /// The overlay of `textView`, if it has one.
    static func existing(in textView: NSTextView) -> WritingPartnerOverlay? {
        textView.subviews.lazy.compactMap { $0 as? WritingPartnerOverlay }.first
    }

    /// Whether the text view draws the layers behind its text itself (the editor's own layout
    /// manager does). Elsewhere they go in this view, over the text and under the layers above.
    private(set) var drawsUnderText = false
    /// What the layers behind the text last covered, to have the text view draw it again.
    private var underRect: NSRect = .zero

    /// Draws the layers that go behind the text, in the text view's coordinates. Called by the
    /// layout manager after the background and before the glyphs.
    func drawUnderText(in context: CGContext) {
        guard drawsUnderText, !(renderer.behindLayer.sublayers ?? []).isEmpty else { return }
        context.saveGState()
        renderer.behindLayer.render(in: context)
        context.restoreGState()
    }

    /// Has the text view draw again where the layers behind its text are, and were.
    private func redrawUnderText(_ plans: [FlairTextTreatmentPlan], in textView: NSTextView) {
        var rect = NSRect.zero
        for layer in plans.flatMap(\.layers) where layer.z == "behind" {
            // Room for a glow, and for a ribbon's edge
            rect = rect.union(layer.frame.insetBy(dx: -((layer.glow ?? 0) + 6), dy: -((layer.glow ?? 0) + 6)))
        }
        let dirty = rect.union(underRect)
        underRect = rect
        if !dirty.isEmpty { textView.setNeedsDisplay(dirty) }
    }

    /// The look for the chosen style and the text view's appearance, resolved again when either changes.
    private func currentLook(in textView: NSTextView) -> Look? {
        let id = WritingPartnerDefaults.style()
        let dark = Self.isDark(textView)
        if let look, look.dark == dark, look.id == id || FlairTextTreatments.treatment(id: id) == nil { return look }
        look = Self.look(id: id, dark: dark)
        return look
    }

    // MARK: Stages

    /// A stage that plays to its end on its own: a `checking` sweep, or a `landed` fix.
    private struct Playback {
        let stage: FlairTextTreatmentStage
        let start: Double
        var target: FlairTreatmentTarget
        /// The raw range of a landed fix, to follow its rectangles while the director still reports it.
        var range: NSRange?
    }

    private var playbacks: [Playback] = []
    /// When the partner's cursor, its selection and its typing each began, in ms.
    private var caretStart: Double?
    private var selectStart: Double?
    private var typingStart: Double?
    private var timer: Timer?

    /// What the partner was typing as last drawn (the stage's target, when it began, the font), and
    /// when it stopped being drawn.
    private typealias Typing = (target: FlairTreatmentTarget, start: Double, font: NSFont?)
    private var lastTyping: Typing?
    private var lastTypingEnded: (typing: Typing, at: Double)?
    /// What the partner typed, still drawn for a moment after its edit landed. Applying and
    /// restyling a long edit keeps the main thread busy for several frames, and Flair's renderer
    /// puts its layers on screen at once: taken away with the edit, what was typed was gone while
    /// the words it replaced still showed. Held, it goes on the first frame after the edit is drawn.
    private var heldTyping: (typing: Typing, until: Double)?
    /// How long what was typed stays after its edit lands, in ms.
    static let typingHoldMs: Double = 50

    /// The partner's edit landed: what it typed stays drawn, and finishes typing, for `typingHoldMs`.
    func holdTyping() {
        let now = Self.now
        guard let typing = lastTyping ?? lastTypingEnded.flatMap({ now - $0.at < 100 ? $0.typing : nil }) else { return }
        lastTyping = nil
        lastTypingEnded = nil
        heldTyping = (typing, now + Self.typingHoldMs)
        render()
    }

    private static var now: Double { CACurrentMediaTime() * 1000 }

    /// Sweeps across `rects`: what the partner looked at and left alone.
    func sweep(_ rects: [NSRect]) {
        guard !rects.isEmpty else { return }
        playbacks.append(Playback(stage: .checking, start: Self.now, target: FlairTreatmentTarget(lines: rects)))
        render()
    }

    // MARK: Suggestions

    /// Layers drawn for active underlined suggestions (#103), without touching the text storage.
    private(set) var suggestionLayers: [CALayer] = []

    /// Draws a subtle tint and underline on each suggested word's rectangles, or clears them when empty.
    func showSuggestions(_ rects: [NSRect]) {
        guard let root = layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in suggestionLayers { layer.removeFromSuperlayer() }
        suggestionLayers = []
        for rect in rects {
            let container = CALayer()
            container.backgroundColor = Self.tint.withAlphaComponent(0.10).cgColor
            container.cornerRadius = 2
            container.frame = rect
            let underline = CALayer()
            underline.backgroundColor = Self.tint.withAlphaComponent(0.65).cgColor
            underline.cornerRadius = 1
            underline.frame = NSRect(x: 0, y: max(0, rect.height - 2), width: rect.width, height: 2)
            container.addSublayer(underline)
            root.addSublayer(container)
            suggestionLayers.append(container)
        }
        CATransaction.commit()
    }

    // MARK: Marks (#128)

    /// What the partner isn't sure about: a faint dotted underline in its colour, with no motion,
    /// quiet enough to type past and clear enough to find afterwards. Not the spelling squiggle.
    private(set) var markLayers: [CALayer] = []

    func showMarks(_ rects: [NSRect]) {
        guard let root = layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in markLayers { layer.removeFromSuperlayer() }
        markLayers = []
        for rect in rects where rect.width > 0 {
            let line = CAShapeLayer()
            let y = rect.maxY - 1.5
            let path = CGMutablePath()
            path.move(to: CGPoint(x: rect.minX, y: y))
            path.addLine(to: CGPoint(x: rect.maxX, y: y))
            line.path = path
            // Small square "pixels" (the brand's motif), not round dots: it can't be mistaken for
            // the system's spelling squiggle (#316). Strong enough for 3:1 against the page.
            line.strokeColor = Self.tint.withAlphaComponent(0.8).cgColor
            line.lineWidth = 2
            line.lineDashPattern = [2, 2]
            line.lineCap = .butt
            line.fillColor = nil
            root.addSublayer(line)
            markLayers.append(line)
        }
        CATransaction.commit()
    }

    // MARK: The partner's cursor

    /// How long the partner's cursor holds a word selected before typing over it, in ms. The
    /// treatments' `selecting` stage takes as long, so typing starts as the selection finishes.
    static let selectMs: Double = 180

    private weak var carets: AgentCaretStore?
    private weak var target: WritingPartnerTarget?
    private var subscription: UUID?

    /// Draws the carets in `carets`, in the text of `target`.
    func attach(carets: AgentCaretStore, target: WritingPartnerTarget) {
        if let subscription { self.carets?.unsubscribe(subscription) }
        self.carets = carets
        self.target = target
        target.onCanvasCommit = { [weak self] _ in self?.holdTyping() }
        subscription = carets.subscribe { [weak self] _ in
            self?.render()
            // What a fix changed is measured again once the editor has restyled it
            DispatchQueue.main.async { [weak self] in self?.render() }
        }
    }

    // MARK: MCP agents' carets (#151, #152)

    private weak var externalCarets: AgentCaretStore?
    private weak var externalCoordinator: SwashTextView.Coordinator?
    private var externalSubscription: UUID?
    private var externalLooks: [String: Look] = [:]

    /// Whether MCP agents' carets are on screen (the editor redraws them after restyling).
    var hasExternalCarets: Bool { !(externalCarets?.carets.isEmpty ?? true) }

    /// Draws MCP agents' carets, selections and changed ranges from `carets`, each in its colour
    /// with a name tag. Calling it again with the same store only updates the coordinator.
    func attachExternal(carets: AgentCaretStore, coordinator: SwashTextView.Coordinator?) {
        if let coordinator { externalCoordinator = coordinator }
        if externalCarets === carets, externalSubscription != nil { return }
        detachExternal()
        externalCarets = carets
        externalSubscription = carets.subscribe { [weak self] _ in
            self?.render()
            // Changed text is measured again once the editor has restyled it
            DispatchQueue.main.async { [weak self] in self?.render() }
        }
        render()
    }

    /// Stops drawing MCP agents' carets.
    func detachExternal() {
        if let externalSubscription { externalCarets?.unsubscribe(externalSubscription) }
        externalSubscription = nil
        externalCarets = nil
        render()
    }

    private func externalLook(colorHex: String, in textView: NSTextView) -> Look? {
        let id = WritingPartnerDefaults.style()
        let dark = Self.isDark(textView)
        let key = "\(id)|\(dark)|\(colorHex)"
        if let cached = externalLooks[key] { return cached }
        guard let resolved = Self.look(id: id, dark: dark, colorHex: colorHex, nameTag: true) else { return nil }
        externalLooks[key] = resolved
        return resolved
    }

    /// Redraws every playing stage from the director's state, and keeps drawing while any plays.
    func render(animated: Bool = true) {
        draw()
        if timer == nil, isPlaying {
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.draw()
                if !self.isPlaying { self.stop() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    private var isPlaying: Bool { !playbacks.isEmpty || !(carets?.carets.isEmpty ?? true) || hasExternalCarets || heldTyping != nil }

    private func stop() {
        timer?.invalidate()
        timer = nil
        clear()
    }

    /// Removes everything drawn, over the text and under it.
    private func clear() {
        renderer.clear()
        renderer.behindLayer.removeFromSuperlayer()
        renderer.aboveLayer.removeFromSuperlayer()
        if let textView = (target?.host as? MacWritingPartnerHost)?.textView ?? (superview as? NSTextView) { redrawUnderText([], in: textView) }
    }

    /// One frame: the plan of every stage at this moment, drawn by Flair's renderer.
    private func draw() {
        guard let textView = (target?.host as? MacWritingPartnerHost)?.textView ?? (superview as? NSTextView) else { return }
        // Colours are read in the text view's own appearance. A system colour (the text's, the
        // page's, the partner's tint) read from a timer resolves in whatever appearance happens to
        // be current, which is not the window's: in Light Mode the old word was then covered in
        // the Dark Mode page colour while the new one was typed.
        textView.effectiveAppearance.performAsCurrentDrawingAppearance {
            self.drawFrame(in: textView)
        }
    }

    private func drawFrame(in textView: NSTextView) {
        guard let root = layer, let look = currentLook(in: textView) else { return }
        frame = textView.bounds
        let now = Self.now
        var plans: [FlairTextTreatmentPlan] = []
        var font: NSFont?

        // The partner's cursor: its selection, or the word it is typing, and the caret
        var live: [FlairTextTreatmentPlan] = []
        let carets = self.carets?.carets ?? []
        if carets.isEmpty {
            caretStart = nil
            selectStart = nil
            typingStart = nil
        } else if let target, let coordinator = (target.host as? MacWritingPartnerHost)?.coordinator {
            caretStart = caretStart ?? now
            let storage = { (agent: NSRange) -> NSRange in
                coordinator.storageRange(forRaw: target.realRange(forAgent: agent), in: textView)
            }
            for caret in carets {
                let head = caretRect(atAgent: caret.head, in: textView, coordinator: coordinator, target: target).map(Self.caret)
                // What it just changed: the `landed` stage starts, and runs on after the cursor has gone
                for range in caret.changed {
                    let lines = Self.rects(for: storage(range), in: textView)
                    guard !lines.isEmpty else { continue }
                    let end = Self.caretRect(at: NSMaxRange(storage(range)), in: textView).map(Self.caret)
                    let landed = FlairTreatmentTarget(lines: lines, caret: end ?? head)
                    if let index = playbacks.firstIndex(where: { $0.stage == .landed && $0.range == range }) {
                        playbacks[index].target = landed
                    } else {
                        playbacks.append(Playback(stage: .landed, start: now, target: landed, range: range))
                    }
                }
                if let ghost = target.ghost, let layout = ghostLayout(ghost, in: textView, coordinator: coordinator) {
                    // Typing begins while the selection still shows, so nothing is drawn behind the word twice
                    typingStart = typingStart ?? now
                    font = layout.attributes[.font] as? NSFont
                    let background = textView.drawsBackground ? textView.backgroundColor : NSColor.textBackgroundColor
                    let typing = FlairTreatmentTarget(lines: layout.covered, caret: head, text: ghost.text,
                                                      color: Self.rgba(layout.attributes[.foregroundColor] as? NSColor ?? textView.textColor, in: textView),
                                                      background: Self.rgba(background, in: textView))
                    live.append(look.plan(.typing, at: now - (typingStart ?? now), over: typing))
                    lastTyping = (typing, typingStart ?? now, font)
                } else if caret.selection.length > 0 {
                    typingStart = nil
                    selectStart = selectStart ?? now
                    let lines = Self.rects(for: storage(caret.selection), in: textView)
                    live.append(look.plan(.selecting, at: now - (selectStart ?? now), over: FlairTreatmentTarget(lines: lines, caret: head)))
                } else {
                    selectStart = nil
                    typingStart = nil
                }
                if let head {
                    live.append(look.plan(.caret, at: now - (caretStart ?? now), over: FlairTreatmentTarget(caret: head)))
                }
            }
        }

        if target?.ghost == nil, let typing = lastTyping {
            lastTyping = nil
            lastTypingEnded = (typing, now)
        }
        if let held = heldTyping {
            if now < held.until {
                live.append(look.plan(.typing, at: now - held.typing.start, over: held.typing.target))
                font = font ?? held.typing.font
            } else {
                heldTyping = nil
            }
        }

        // Sweeps and landed fixes, until each is done
        playbacks.removeAll { playback in
            let plan = look.plan(playback.stage, at: now - playback.start, over: playback.target)
            if plan.done { return true }
            plans.append(plan)
            return false
        }
        plans += live

        // MCP agents' carets, selections and changed ranges (raw-Markdown offsets), each in its colour
        if let store = externalCarets, !store.carets.isEmpty,
           let coordinator = externalCoordinator ?? (textView.delegate as? SwashTextView.Coordinator) {
            let storeNow = store.now()
            let storage = { (raw: NSRange) -> NSRange in coordinator.storageRange(forRaw: raw, in: textView) }
            for caret in store.carets {
                guard let agentLook = externalLook(colorHex: caret.color, in: textView) else { continue }
                let headLocation = storage(NSRange(location: caret.head, length: 0)).location
                let head = Self.caretRect(at: headLocation, in: textView).map(Self.caret)
                if !caret.changed.isEmpty, let changedSince = caret.changedSince {
                    let lines = caret.changed.flatMap { Self.rects(for: storage($0), in: textView) }
                    if !lines.isEmpty {
                        let landed = agentLook.plan(.landed, at: max(0, storeNow - changedSince), over: FlairTreatmentTarget(lines: lines))
                        if !landed.done { plans.append(landed) }
                    }
                }
                let stageTime = max(0, storeNow - caret.stageSince)
                if caret.selection.length > 0 {
                    let lines = Self.rects(for: storage(caret.selection), in: textView)
                    plans.append(agentLook.plan(.selecting, at: stageTime, over: FlairTreatmentTarget(lines: lines, caret: head, label: caret.name)))
                } else if let head {
                    plans.append(agentLook.plan(.caret, at: stageTime, over: FlairTreatmentTarget(caret: head, label: caret.name)))
                }
            }
        }

        guard !plans.isEmpty else {
            clear()
            return
        }
        drawsUnderText = textView.layoutManager is SwashLayoutManager
        if drawsUnderText {
            renderer.behindLayer.removeFromSuperlayer()
        } else if renderer.behindLayer.superlayer == nil {
            // A text view that only draws its own text: both go over it, the "behind" layers first
            root.insertSublayer(renderer.behindLayer, at: 0)
        }
        if renderer.aboveLayer.superlayer == nil { root.addSublayer(renderer.aboveLayer) }
        renderer.contentsScale = window?.backingScaleFactor ?? 2
        renderer.draw(plans, font: font)
        if drawsUnderText { redrawUnderText(plans, in: textView) }
    }

    /// The partner's insertion point at `position` (an offset in the director's text): inside or at
    /// the end of the word being typed, it follows the drawn word.
    private func caretRect(atAgent position: Int, in textView: NSTextView, coordinator: SwashTextView.Coordinator,
                           target: WritingPartnerTarget) -> NSRect? {
        if let ghost = target.ghost, let layout = ghostLayout(ghost, in: textView, coordinator: coordinator) {
            let typed = (ghost.text as NSString).length
            let offset = position - ghost.range.location
            if offset >= 0, offset <= typed {
                let prefix = NSAttributedString(string: (ghost.text as NSString).substring(to: offset), attributes: layout.attributes)
                return NSRect(x: layout.origin.x + prefix.size().width - 1, y: layout.line.minY, width: 2, height: layout.line.height)
            }
        }
        let raw = target.realPosition(forAgent: position)
        let location = coordinator.storageRange(forRaw: NSRange(location: raw, length: 0), in: textView).location
        return Self.caretRect(at: location, in: textView)
    }

    /// Where the word being typed goes: over the word it replaces (`covered`), in that word's font.
    private func ghostLayout(_ ghost: (range: NSRange, text: String), in textView: NSTextView,
                             coordinator: SwashTextView.Coordinator) -> (origin: NSPoint, line: NSRect, attributes: [NSAttributedString.Key: Any], covered: [NSRect])? {
        guard let storage = textView.textStorage, storage.length > 0 else { return nil }
        let range = coordinator.storageRange(forRaw: ghost.range, in: textView)
        guard let caret = Self.caretRect(at: range.location, in: textView) else { return nil }
        let index = min(range.location, storage.length - 1)
        var attributes: [NSAttributedString.Key: Any] = [:]
        for key in [NSAttributedString.Key.font, .foregroundColor, .kern] {
            if let value = storage.attribute(key, at: index, effectiveRange: nil) { attributes[key] = value }
        }
        return (NSPoint(x: caret.minX + 1, y: caret.minY), caret, attributes, Self.rects(for: range, in: textView))
    }
}

private extension FlairRGBA {
    var hex: String {
        String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }
}

// MARK: - Suggestion Prompt View

/// The inline prompt for structural suggestions ("make this a list", heading, math, alert, title).
/// Accessible by keyboard (Tab to accept, Esc to dismiss) and VoiceOver.
@MainActor
final class SuggestionPromptView: NSView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let whyLabel = NSTextField(labelWithString: "")
    private let acceptButton = NSButton(title: "Accept ⇥", target: nil, action: nil)
    private let dismissButton = NSButton(title: "Dismiss ⎋", target: nil, action: nil)
    private let iconView = NSImageView()

    var onAccept: (() -> Void)?
    var onDismiss: (() -> Void)?
    private(set) var currentSuggestion: JazzTextSuggestion?
    var currentTitle: String { titleLabel.stringValue }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) { nil }

    private func setup() {
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        layer?.borderColor = WritingPartnerOverlay.tint.withAlphaComponent(0.4).cgColor
        layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.96).cgColor
        shadow = NSShadow()
        shadow?.shadowColor = NSColor.black.withAlphaComponent(0.18)
        shadow?.shadowOffset = NSSize(width: 0, height: -2)
        shadow?.shadowBlurRadius = 8

        // Accessibility: group role with full descriptions
        setAccessibilityElement(true)
        setAccessibilityRole(.group)

        // Icon
        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = WritingPartnerOverlay.tint
        addSubview(iconView)

        // Title
        titleLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = NSColor.labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.isBezeled = false
        titleLabel.isEditable = false
        titleLabel.drawsBackground = false
        addSubview(titleLabel)

        // Why
        whyLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        whyLabel.textColor = NSColor.secondaryLabelColor
        whyLabel.lineBreakMode = .byTruncatingTail
        whyLabel.isBezeled = false
        whyLabel.isEditable = false
        whyLabel.drawsBackground = false
        addSubview(whyLabel)

        // Accept Button
        acceptButton.bezelStyle = .rounded
        acceptButton.target = self
        acceptButton.action = #selector(acceptClicked)
        acceptButton.keyEquivalent = "\t"
        acceptButton.toolTip = "Accept suggestion (Tab)"
        acceptButton.contentTintColor = WritingPartnerOverlay.tint
        acceptButton.setAccessibilityElement(true)
        acceptButton.setAccessibilityRole(.button)
        acceptButton.setAccessibilityLabel("Accept suggestion")
        addSubview(acceptButton)

        // Dismiss Button
        dismissButton.bezelStyle = .rounded
        dismissButton.target = self
        dismissButton.action = #selector(dismissClicked)
        dismissButton.keyEquivalent = "\u{1b}"
        dismissButton.toolTip = "Dismiss suggestion (Escape)"
        dismissButton.setAccessibilityElement(true)
        dismissButton.setAccessibilityRole(.button)
        dismissButton.setAccessibilityLabel("Dismiss suggestion")
        addSubview(dismissButton)
    }

    @objc private func acceptClicked() {
        onAccept?()
    }

    @objc private func dismissClicked() {
        onDismiss?()
    }

    func configure(
        with suggestion: JazzTextSuggestion,
        original: String? = nil,
        onAccept: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.currentSuggestion = suggestion
        self.onAccept = onAccept
        self.onDismiss = onDismiss

        let title = suggestion.promptTitle(replacing: original)
        titleLabel.stringValue = title
        whyLabel.stringValue = suggestion.why

        let symbolName: String
        switch suggestion.kind {
        case .list: symbolName = "list.bullet"
        case .heading: symbolName = "textformat.size"
        case .math: symbolName = "function"
        case .title: symbolName = "textformat.characters"
        case .alert: symbolName = "exclamationmark.triangle"
        case .quote: symbolName = "quote.opening"
        case .spelling, .wrongWord: symbolName = "textformat.abc"
        case .houseStyle: symbolName = "person.2"
        case .tone: symbolName = "waveform"
        case .punctuation: symbolName = "textformat"
        }
        iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)

        setAccessibilityLabel("Writing partner suggestion: \(title). \(suggestion.why). Press Tab to accept, Escape to dismiss.")
        setAccessibilityChildren([titleLabel, whyLabel, acceptButton, dismissButton])
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let padX: CGFloat = 10
        let padY: CGFloat = 7
        let iconSize: CGFloat = 18

        iconView.frame = NSRect(x: padX, y: (bounds.height - iconSize) / 2, width: iconSize, height: iconSize)

        let buttonH: CGFloat = 22
        let dismissW: CGFloat = 78
        let acceptW: CGFloat = 84

        let buttonsX = bounds.width - padX - dismissW - 6 - acceptW
        acceptButton.frame = NSRect(x: buttonsX, y: (bounds.height - buttonH) / 2, width: acceptW, height: buttonH)
        dismissButton.frame = NSRect(x: bounds.width - padX - dismissW, y: (bounds.height - buttonH) / 2, width: dismissW, height: buttonH)

        let textX = iconView.frame.maxX + 8
        let textW = max(50, buttonsX - textX - 8)

        if whyLabel.stringValue.isEmpty {
            titleLabel.frame = NSRect(x: textX, y: (bounds.height - 16) / 2, width: textW, height: 16)
            whyLabel.frame = .zero
        } else {
            titleLabel.frame = NSRect(x: textX, y: padY, width: textW, height: 15)
            whyLabel.frame = NSRect(x: textX, y: titleLabel.frame.maxY + 1, width: textW, height: 14)
        }
    }

    static func preferredSize(for suggestion: JazzTextSuggestion, original: String? = nil) -> NSSize {
        let title = suggestion.promptTitle(replacing: original)
        let titleW = (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold)]).width
        let whyW = (suggestion.why as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .regular)]).width
        let textW = max(titleW, whyW)
        let totalW = max(320, min(500, 10 + 18 + 8 + textW + 12 + 84 + 6 + 78 + 10))
        let height: CGFloat = suggestion.why.isEmpty ? 36 : 46
        return NSSize(width: totalW, height: height)
    }
}

// MARK: - Sample Sentence Preview View (#100, #112)

/// A sample sentence the partner's cursor changes in the chosen style, as the chosen level would
/// (#229, `WritingPartnerPreviewScript`). Used in Settings › Writing (looping) and in the first-run
/// introduction (#112, playing one sample fix).
final class WritingPartnerStylePreviewView: NSView {

    /// The script, in ms: the line starts empty and the writer types the sample a letter at a
    /// time, then the partner's cursor arrives, selects the word, types the new one, the fix lands
    /// and stays, then (when `loops` is true) it starts again.
    private static let writeMs: Double = 45
    private static let writePause: Double = 500
    private static let selectAt: Double = 700
    private static let typeMs: Double = 70
    private static let hold: Double = 2600

    /// How long the writer takes to type the sample before the partner steps in.
    private var writingDurationMs: Double {
        Self.writeMs * Double(script.original.count) + Self.writePause
    }

    var sampleFixDurationMs: Double {
        writingDurationMs + Self.selectAt + WritingPartnerOverlay.selectMs + Self.typeMs * Double(script.right.count + 1)
    }

    var style = WritingPartnerDefaults.defaultStyle {
        didSet { if style != oldValue { look = nil; start = WritingPartnerStylePreviewView.now } }
    }

    /// The level the preview demonstrates (#229).
    var level: WritingPartnerMode = .copyedit {
        didSet {
            guard level != oldValue else { return }
            script = WritingPartnerPreviewScript.script(for: level)
            setAccessibilityLabel(script.accessibilityLabel)
            restartAnimation()
        }
    }

    private var script = WritingPartnerPreviewScript.script(for: .copyedit)

    /// True in Settings › Writing (repeats forever); false in the first-run introduction (plays once and holds).
    var loops = true

    /// The sentence currently shown in the sample layer.
    private(set) var currentSampleText: String = WritingPartnerPreviewScript.script(for: .copyedit).original
    /// True once the sample fix has finished typing and landed.
    private(set) var hasCompletedSampleFix = false

    private let renderer = FlairTextTreatmentRenderer()
    private let label = CATextLayer()
    /// The writer's own caret while the sample is typed in.
    private let writerCaret = CALayer()
    private var look: WritingPartnerOverlay.Look?
    private var start = WritingPartnerStylePreviewView.now
    private var timer: Timer?
    private let font = NSFont.systemFont(ofSize: 15)

    private static var now: Double { CACurrentMediaTime() * 1000 }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 8
        label.font = font
        label.fontSize = font.pointSize
        label.actions = ["contents": NSNull(), "string": NSNull(), "foregroundColor": NSNull()]
        layer?.addSublayer(renderer.behindLayer)
        layer?.addSublayer(label)
        layer?.addSublayer(renderer.aboveLayer)
        writerCaret.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull()]
        layer?.addSublayer(writerCaret)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(script.accessibilityLabel)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        restartAnimation()
    }

    func restartAnimation() {
        timer?.invalidate()
        timer = nil
        start = Self.now
        hasCompletedSampleFix = false
        draw()
        guard window != nil, script.plays else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.draw() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        look = nil
    }

    private func width(_ text: String) -> CGFloat {
        NSAttributedString(string: text, attributes: [.font: font]).size().width
    }

    func draw(elapsedOverrideMs: Double? = nil) {
        let dark = WritingPartnerOverlay.isDark(self)
        if look == nil { look = WritingPartnerOverlay.look(id: style, dark: dark) }
        guard let look else { return }
        var background = NSColor.textBackgroundColor
        var ink = NSColor.textColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            background = NSColor.textBackgroundColor.usingColorSpace(.sRGB) ?? background
            ink = NSColor.textColor.usingColorSpace(.sRGB) ?? ink
        }
        layer?.backgroundColor = background.cgColor

        let lineHeight = NSLayoutManager().defaultLineHeight(for: font)
        let origin = NSPoint(x: 14, y: max(4, (bounds.height - lineHeight) / 2))
        let wordX = origin.x + width(script.before)
        let line = { (word: String) in NSRect(x: wordX, y: origin.y, width: self.width(word), height: lineHeight) }
        let caret = { (x: CGFloat) in FlairTreatmentCaret(x: Double(x), y: Double(origin.y), height: Double(lineHeight)) }

        let typeEnd = sampleFixDurationMs - writingDurationMs
        var time = elapsedOverrideMs ?? (Self.now - start)
        if loops && time > sampleFixDurationMs + Self.hold {
            start = Self.now
            time = 0
        }

        // First the writer types the sample into an empty line, with an ordinary caret
        var written: String?
        if script.plays && time < writingDurationMs {
            written = String(script.original.prefix(min(script.original.count, Int(time / Self.writeMs))))
        }
        time -= script.plays ? writingDurationMs : 0

        var plans: [FlairTextTreatmentPlan] = []
        var shown = script.wrong
        if written != nil {
            // The partner hasn't stepped in yet
        } else if !script.plays {
            // Off: the sentence as typed, and no partner
        } else if time < Self.selectAt {
            plans.append(look.plan(.caret, at: time, over: FlairTreatmentTarget(caret: caret(wordX + width(script.wrong)))))
        } else if time < Self.selectAt + WritingPartnerOverlay.selectMs {
            let target = FlairTreatmentTarget(lines: [line(script.wrong)], caret: caret(wordX + width(script.wrong)))
            plans.append(look.plan(.selecting, at: time - Self.selectAt, over: target))
            plans.append(look.plan(.caret, at: time, over: FlairTreatmentTarget(caret: target.caret)))
        } else if time < typeEnd {
            let typing = time - Self.selectAt - WritingPartnerOverlay.selectMs
            let typed = String(script.right.prefix(min(script.right.count, Int(typing / Self.typeMs))))
            let head = caret(wordX + width(typed))
            let target = FlairTreatmentTarget(lines: [line(script.wrong)], caret: head, text: typed,
                                              color: WritingPartnerOverlay.rgba(ink), background: WritingPartnerOverlay.rgba(background))
            plans.append(look.plan(.typing, at: typing, over: target))
            plans.append(look.plan(.caret, at: time, over: FlairTreatmentTarget(caret: head)))
        } else {
            shown = script.right
            hasCompletedSampleFix = true
            let target = FlairTreatmentTarget(lines: [line(script.right)], caret: caret(wordX + width(script.right)))
            let landed = look.plan(.landed, at: time - typeEnd, over: target)
            if !landed.done {
                plans.append(landed)
            } else if !loops {
                timer?.invalidate()
                timer = nil
            }
        }

        let fullString = written ?? (script.before + shown + script.after)
        currentSampleText = fullString
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        writerCaret.isHidden = written == nil
        if let written {
            writerCaret.backgroundColor = ink.cgColor
            writerCaret.frame = NSRect(x: origin.x + width(written), y: origin.y, width: 1.5, height: lineHeight)
        }
        label.contentsScale = window?.backingScaleFactor ?? 2
        label.foregroundColor = ink.cgColor
        label.string = fullString
        label.frame = NSRect(x: origin.x, y: origin.y, width: max(120, bounds.width - origin.x * 2), height: lineHeight + 2)
        CATransaction.commit()
        renderer.contentsScale = label.contentsScale
        renderer.draw(plans, font: font)
    }
}

// MARK: - First-Run Introduction View (#112)

/// In-place, non-modal introduction shown once per install the first time a document is edited.
/// Plays one sample fix on a sample sentence before the partner touches the user's words, states
/// plainly that default rules run on the device, and offers Copyedit, Ghostwrite, and Not now (#229).
@MainActor
final class PartnerIntroductionView: NSView {
    static let noteText = WritingPartnerCopy.introduction
    nonisolated static let privacyText = WritingPartnerCopy.privacy
    nonisolated static let signedInPrivacyText = WritingPartnerCopy.signedInPrivacy

    nonisolated static func privacyText(signedIn: Bool) -> String {
        WritingPartnerCopy.privacy(signedIn: signedIn)
    }

    static let preferredSize = NSSize(width: 420, height: 146)

    let titleLabel = NSTextField(labelWithString: PartnerIntroductionView.noteText)
    let sampleView = WritingPartnerStylePreviewView(frame: .zero)
    let privacyLabel = NSTextField(wrappingLabelWithString: PartnerIntroductionView.privacyText)
    let copyeditButton = NSButton(title: WritingPartnerMode.copyedit.title, target: nil, action: nil)
    let ghostwriteButton = NSButton(title: WritingPartnerMode.ghostwrite.title, target: nil, action: nil)
    let notNowButton = NSButton(title: "Not now", target: nil, action: nil)
    private let iconView = NSImageView()

    var onChooseMode: ((WritingPartnerMode) -> Void)?
    var onRequirePro: (() -> Void)?
    var onDismiss: (() -> Void)?
    private var isSubscribed: Bool = true

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) { nil }

    private func setup() {
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        layer?.borderColor = WritingPartnerOverlay.tint.withAlphaComponent(0.45).cgColor
        layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.97).cgColor
        shadow = NSShadow()
        shadow?.shadowColor = NSColor.black.withAlphaComponent(0.18)
        shadow?.shadowOffset = NSSize(width: 0, height: -2)
        shadow?.shadowBlurRadius = 10

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("WritingPartnerIntroductionView")

        iconView.image = NSImage(named: WritingPartnerMode.copyedit.symbolName)
            ?? NSImage(systemSymbolName: "character.cursor.ibeam", accessibilityDescription: nil)
        iconView.image?.accessibilityDescription = "Writing partner"
        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = WritingPartnerOverlay.tint
        addSubview(iconView)

        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = NSColor.labelColor
        titleLabel.isBezeled = false
        titleLabel.isEditable = false
        titleLabel.drawsBackground = false
        addSubview(titleLabel)

        sampleView.loops = false
        sampleView.style = WritingPartnerDefaults.style()
        sampleView.layer?.borderWidth = 1
        sampleView.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.5).cgColor
        addSubview(sampleView)

        privacyLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        privacyLabel.textColor = NSColor.secondaryLabelColor
        privacyLabel.isBezeled = false
        privacyLabel.isEditable = false
        privacyLabel.drawsBackground = false
        addSubview(privacyLabel)

        copyeditButton.bezelStyle = .rounded
        copyeditButton.target = self
        copyeditButton.action = #selector(copyeditClicked)
        // No Return key equivalent: Return while writing must start a new line, never opt in
        copyeditButton.contentTintColor = WritingPartnerOverlay.tint
        copyeditButton.toolTip = "Tidy up as you type: punctuation, spelling, grammar and formatting (⌥Return)"
        copyeditButton.setAccessibilityElement(true)
        copyeditButton.setAccessibilityRole(.button)
        copyeditButton.setAccessibilityLabel("Turn on Copyedit")
        copyeditButton.setAccessibilityIdentifier("IntroCopyeditButton")
        addSubview(copyeditButton)

        ghostwriteButton.bezelStyle = .rounded
        ghostwriteButton.target = self
        ghostwriteButton.action = #selector(ghostwriteClicked)
        ghostwriteButton.toolTip = "Copyedit, and rewrite what you wrote in place when you pause"
        ghostwriteButton.setAccessibilityElement(true)
        ghostwriteButton.setAccessibilityRole(.button)
        ghostwriteButton.setAccessibilityLabel("Turn on Ghostwrite")
        ghostwriteButton.setAccessibilityIdentifier("IntroGhostwriteButton")
        addSubview(ghostwriteButton)

        notNowButton.bezelStyle = .rounded
        notNowButton.target = self
        notNowButton.action = #selector(notNowClicked)
        notNowButton.keyEquivalent = "\u{1b}"
        notNowButton.toolTip = "Keep the writing partner off for now (Escape)"
        notNowButton.setAccessibilityElement(true)
        notNowButton.setAccessibilityRole(.button)
        notNowButton.setAccessibilityLabel("Not now")
        notNowButton.setAccessibilityIdentifier("IntroNotNowButton")
        addSubview(notNowButton)

        setAccessibilityLabel("\(Self.noteText). \(Self.privacyText) Choose Copyedit, Ghostwrite, or Not now.")
        setAccessibilityChildren([titleLabel, sampleView, privacyLabel, copyeditButton, ghostwriteButton, notNowButton])
    }

    func configure(
        onChooseMode: @escaping (WritingPartnerMode) -> Void,
        onRequirePro: (() -> Void)? = nil,
        isSubscribed: Bool = WritingBandleaderFactory.isPixerateAvailable(),
        onDismiss: @escaping () -> Void
    ) {
        self.onChooseMode = onChooseMode
        self.onRequirePro = onRequirePro
        self.isSubscribed = isSubscribed
        self.onDismiss = onDismiss
        sampleView.style = WritingPartnerDefaults.style()
        let privacy = Self.privacyText(signedIn: WritingPartnerDefaults.provider() == .pixerate)
        privacyLabel.stringValue = privacy
        if isSubscribed {
            ghostwriteButton.title = WritingPartnerMode.ghostwrite.title
            ghostwriteButton.image = nil
            ghostwriteButton.toolTip = "Copyedit, and rewrite what you wrote in place when you pause"
            ghostwriteButton.setAccessibilityLabel("Turn on Ghostwrite")
            setAccessibilityLabel("\(Self.noteText). \(privacy) Choose Copyedit, Ghostwrite, or Not now.")
        } else {
            ghostwriteButton.title = "\(WritingPartnerMode.ghostwrite.title) · Pro"
            ghostwriteButton.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)
            ghostwriteButton.imagePosition = .imageLeading
            ghostwriteButton.toolTip = "Ghostwrite comes with Swash Pro: rewrites and fills out what you wrote when you pause"
            ghostwriteButton.setAccessibilityLabel("Ghostwrite, requires Swash Pro")
            setAccessibilityLabel("\(Self.noteText). \(privacy) Choose Copyedit, Ghostwrite with Swash Pro, or Not now.")
        }
        needsLayout = true
    }

    func startSamplePreview() {
        sampleView.restartAnimation()
    }

    @objc private func copyeditClicked() {
        onChooseMode?(.copyedit)
    }

    @objc private func ghostwriteClicked() {
        if isSubscribed {
            onChooseMode?(.ghostwrite)
        } else {
            onRequirePro?()
        }
    }

    @objc private func notNowClicked() {
        onDismiss?()
    }

    var isPresentedAsSheet: Bool = false {
        didSet {
            updateSheetStyling()
        }
    }

    private func updateSheetStyling() {
        if isPresentedAsSheet {
            layer?.borderWidth = 0
            layer?.borderColor = nil
            shadow = nil
            layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            copyeditButton.keyEquivalent = "\r"
            copyeditButton.toolTip = "Tidy up as you type: punctuation, spelling, grammar and formatting (Return)"
        } else {
            layer?.borderWidth = 1
            layer?.borderColor = WritingPartnerOverlay.tint.withAlphaComponent(0.45).cgColor
            layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.97).cgColor
            shadow = NSShadow()
            shadow?.shadowColor = NSColor.black.withAlphaComponent(0.18)
            shadow?.shadowOffset = NSSize(width: 0, height: -2)
            shadow?.shadowBlurRadius = 10
            copyeditButton.keyEquivalent = ""
            copyeditButton.toolTip = "Tidy up as you type: punctuation, spelling, grammar and formatting (⌥Return)"
        }
    }

    override func layout() {
        super.layout()
        let padX: CGFloat = isPresentedAsSheet ? 16 : 12
        let padY: CGFloat = 10
        let iconSize: CGFloat = 16

        iconView.frame = NSRect(x: padX, y: padY + 1, width: iconSize, height: iconSize)
        titleLabel.frame = NSRect(x: iconView.frame.maxX + 6, y: padY, width: bounds.width - iconView.frame.maxX - 6 - padX, height: 18)

        let sampleY = titleLabel.frame.maxY + 6
        sampleView.frame = NSRect(x: padX, y: sampleY, width: bounds.width - padX * 2, height: 38)

        let privacyY = sampleView.frame.maxY + 6
        privacyLabel.frame = NSRect(x: padX, y: privacyY, width: bounds.width - padX * 2, height: 28)

        let buttonH: CGFloat = 24
        let buttonY = bounds.height - padY - buttonH
        let notNowW: CGFloat = 76
        let ghostwriteW: CGFloat = isSubscribed ? 92 : 128
        let copyeditW: CGFloat = 92

        if isPresentedAsSheet {
            // macOS HIG sheet button arrangement: dismissal on the left, the default (Copyedit) on the right
            notNowButton.frame = NSRect(x: padX, y: buttonY, width: notNowW, height: buttonH)
            copyeditButton.frame = NSRect(x: bounds.width - padX - copyeditW, y: buttonY, width: copyeditW, height: buttonH)
            ghostwriteButton.frame = NSRect(x: copyeditButton.frame.minX - 8 - ghostwriteW, y: buttonY, width: ghostwriteW, height: buttonH)
        } else {
            notNowButton.frame = NSRect(x: bounds.width - padX - notNowW, y: buttonY, width: notNowW, height: buttonH)
            ghostwriteButton.frame = NSRect(x: notNowButton.frame.minX - 6 - ghostwriteW, y: buttonY, width: ghostwriteW, height: buttonH)
            copyeditButton.frame = NSRect(x: ghostwriteButton.frame.minX - 6 - copyeditW, y: buttonY, width: copyeditW, height: buttonH)
        }
    }
}

// MARK: - First-Undo Quiet Reminder View (#112)

/// Quiet, non-modal reminder shown once per install the first time a partner fix is undone,
/// explaining where to pause the partner for this document or turn it off in Settings › Writing.
@MainActor
final class PartnerUndoReminderView: NSView {
    nonisolated static let messageText = "Pause for this document in Edit › Writing Partner (⌥⌘P), or turn it off there."
    nonisolated static let preferredSize = NSSize(width: 460, height: 42)

    let messageLabel = NSTextField(wrappingLabelWithString: PartnerUndoReminderView.messageText)
    let pauseButton = NSButton(title: "Pause Here", target: nil, action: nil)
    let dismissButton = NSButton(title: "Dismiss", target: nil, action: nil)

    var onPause: (() -> Void)?
    var onDismiss: (() -> Void)?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) { nil }

    private func setup() {
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        layer?.borderColor = WritingPartnerOverlay.tint.withAlphaComponent(0.35).cgColor
        layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.96).cgColor
        shadow = NSShadow()
        shadow?.shadowColor = NSColor.black.withAlphaComponent(0.14)
        shadow?.shadowOffset = NSSize(width: 0, height: -2)
        shadow?.shadowBlurRadius = 6

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("WritingPartnerUndoReminderView")

        messageLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        messageLabel.textColor = NSColor.secondaryLabelColor
        messageLabel.isBezeled = false
        messageLabel.isEditable = false
        messageLabel.drawsBackground = false
        addSubview(messageLabel)

        pauseButton.bezelStyle = .rounded
        pauseButton.target = self
        pauseButton.action = #selector(pauseClicked)
        pauseButton.setAccessibilityElement(true)
        pauseButton.setAccessibilityRole(.button)
        pauseButton.setAccessibilityLabel("Pause Writing Partner for this document")
        pauseButton.setAccessibilityIdentifier("UndoReminderPauseButton")
        addSubview(pauseButton)

        dismissButton.bezelStyle = .rounded
        dismissButton.target = self
        dismissButton.action = #selector(dismissClicked)
        dismissButton.keyEquivalent = "\u{1b}"
        dismissButton.setAccessibilityElement(true)
        dismissButton.setAccessibilityRole(.button)
        dismissButton.setAccessibilityLabel("Dismiss reminder")
        dismissButton.setAccessibilityIdentifier("UndoReminderDismissButton")
        addSubview(dismissButton)

        setAccessibilityLabel(Self.messageText)
        setAccessibilityChildren([messageLabel, pauseButton, dismissButton])
    }

    func configure(onPause: @escaping () -> Void, onDismiss: @escaping () -> Void) {
        self.onPause = onPause
        self.onDismiss = onDismiss
        needsLayout = true
    }

    @objc private func pauseClicked() {
        onPause?()
    }

    @objc private func dismissClicked() {
        onDismiss?()
    }

    override func layout() {
        super.layout()
        let padX: CGFloat = 10
        let buttonH: CGFloat = 22
        let dismissW: CGFloat = 68
        let pauseW: CGFloat = 86

        dismissButton.frame = NSRect(x: bounds.width - padX - dismissW, y: (bounds.height - buttonH) / 2, width: dismissW, height: buttonH)
        pauseButton.frame = NSRect(x: dismissButton.frame.minX - 6 - pauseW, y: (bounds.height - buttonH) / 2, width: pauseW, height: buttonH)

        let textW = max(80, pauseButton.frame.minX - padX - 8)
        messageLabel.frame = NSRect(x: padX, y: (bounds.height - 28) / 2, width: textW, height: 28)
    }
}

// MARK: - Choices for a clicked mark

/// The choices a click on a mark opens, like a small menu tied to the word: each candidate (the
/// one shown in place marked ⇥), Keep as Written (⎋) and, for a misspelt word, Learn Spelling.
/// A view in the overlay rather than a popover, so the text view keeps the keyboard.
final class PartnerChoicesView: NSView {
    private let labelField = NSTextField(wrappingLabelWithString: "")
    private(set) var rows: [PartnerChoiceRow] = []
    private let stack = NSStackView()
    private var onChoose: ((PartnerChoices.Action) -> Void)?
    private(set) var choices: PartnerChoices?

    static let width: CGFloat = 240

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        layer?.borderColor = WritingPartnerOverlay.tint.withAlphaComponent(0.4).cgColor
        layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.97).cgColor
        shadow = NSShadow()
        shadow?.shadowColor = NSColor.black.withAlphaComponent(0.18)
        shadow?.shadowOffset = NSSize(width: 0, height: -2)
        shadow?.shadowBlurRadius = 8
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("WritingPartnerChoicesView")

        labelField.font = NSFont.systemFont(ofSize: 11)
        labelField.textColor = .secondaryLabelColor
        labelField.preferredMaxLayoutWidth = Self.width - 20
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 1
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 6, bottom: 6, right: 6)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            widthAnchor.constraint(equalToConstant: Self.width),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func configure(with choices: PartnerChoices, onChoose: @escaping (PartnerChoices.Action) -> Void) {
        self.choices = choices
        self.onChoose = onChoose
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        labelField.stringValue = choices.label
        let labelBox = NSView()
        labelBox.translatesAutoresizingMaskIntoConstraints = false
        labelField.translatesAutoresizingMaskIntoConstraints = false
        labelBox.addSubview(labelField)
        NSLayoutConstraint.activate([
            labelField.leadingAnchor.constraint(equalTo: labelBox.leadingAnchor, constant: 6),
            labelField.trailingAnchor.constraint(equalTo: labelBox.trailingAnchor, constant: -6),
            labelField.topAnchor.constraint(equalTo: labelBox.topAnchor),
            labelField.bottomAnchor.constraint(equalTo: labelBox.bottomAnchor, constant: -4),
        ])
        stack.addArrangedSubview(labelBox)
        labelBox.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -12).isActive = true
        rows = choices.items.map { item in
            let row = PartnerChoiceRow(item: item, isPrimary: item.shortcut == PartnerChoices.acceptKey)
            row.target = self
            row.action = #selector(rowClicked(_:))
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -12).isActive = true
            return row
        }
        setAccessibilityLabel("Writing partner: \(choices.label)")
        layoutSubtreeIfNeeded()
    }

    @objc private func rowClicked(_ sender: PartnerChoiceRow) {
        onChoose?(sender.item.action)
    }

    /// Chooses the row titled `title` (for tests).
    func choose(titled title: String) {
        rows.first { $0.item.title == title }.map { rowClicked($0) }
    }
}

/// One choice: its title on the left, its key on the right, highlighted under the pointer.
final class PartnerChoiceRow: NSButton {
    let item: PartnerChoices.Item
    private var isHovered = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?

    init(item: PartnerChoices.Item, isPrimary: Bool) {
        self.item = item
        super.init(frame: .zero)
        title = item.title
        isBordered = false
        setButtonType(.momentaryChange)
        font = NSFont.systemFont(ofSize: 13, weight: isPrimary ? .semibold : .regular)
        setAccessibilityLabel(item.shortcut == PartnerChoices.acceptKey ? "\(item.title), Tab"
                              : item.shortcut == PartnerChoices.keepKey ? "\(item.title), Escape" : item.title)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 24).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    override func draw(_ dirtyRect: NSRect) {
        if isHovered || isHighlighted {
            NSColor.selectedContentBackgroundColor.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        }
        let color: NSColor = isHovered || isHighlighted ? .alternateSelectedControlTextColor : .labelColor
        let titleAttributes: [NSAttributedString.Key: Any] = [.font: font ?? NSFont.systemFont(ofSize: 13), .foregroundColor: color]
        let titleSize = (item.title as NSString).size(withAttributes: titleAttributes)
        (item.title as NSString).draw(at: NSPoint(x: 8, y: (bounds.height - titleSize.height) / 2), withAttributes: titleAttributes)
        if let key = item.shortcut {
            let keyAttributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12),
                .foregroundColor: isHovered || isHighlighted ? color : NSColor.secondaryLabelColor,
            ]
            let keySize = (key as NSString).size(withAttributes: keyAttributes)
            (key as NSString).draw(at: NSPoint(x: bounds.width - 8 - keySize.width, y: (bounds.height - keySize.height) / 2),
                                   withAttributes: keyAttributes)
        }
    }
}

/// The small triangle that points from a callout to its word or lines.
final class PartnerCalloutArrowView: NSView {
    static let size = NSSize(width: 14, height: 7)
    var edge: PartnerCallout.Edge = .below

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath()
        let b = bounds
        switch edge {
        case .below: // callout under the anchor: points up
            path.move(to: NSPoint(x: b.minX, y: b.maxY)); path.line(to: NSPoint(x: b.midX, y: b.minY)); path.line(to: NSPoint(x: b.maxX, y: b.maxY))
        case .above: // callout over the anchor: points down
            path.move(to: NSPoint(x: b.minX, y: b.minY)); path.line(to: NSPoint(x: b.midX, y: b.maxY)); path.line(to: NSPoint(x: b.maxX, y: b.minY))
        case .trailing: // callout to the right: points left
            path.move(to: NSPoint(x: b.maxX, y: b.minY)); path.line(to: NSPoint(x: b.minX, y: b.midY)); path.line(to: NSPoint(x: b.maxX, y: b.maxY))
        }
        NSColor.windowBackgroundColor.withAlphaComponent(0.97).setFill()
        path.fill()
        WritingPartnerOverlay.tint.withAlphaComponent(0.4).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

#Preview("Choices for a mark") {
    let mark = PartnerUncertainMark(
        id: 1,
        edit: PartnerEdit(range: NSRange(location: 7, length: 4), original: "form", replacement: "from",
                          rules: [.spelling], spellingWords: ["form"], actionName: WritingPartnerDefaults.suggestionActionName),
        candidates: ["from", "for"])
    let view = PartnerChoicesView(frame: .zero)
    view.configure(with: .forMark(mark), onChoose: { _ in })
    return view
}

#Preview("Choices for an unknown word") {
    let mark = PartnerUncertainMark(
        id: 2,
        edit: PartnerEdit(range: NSRange(location: 0, length: 5), original: "qwzxv", replacement: "qwzxv",
                          rules: [.spelling], spellingWords: ["qwzxv"], actionName: WritingPartnerDefaults.suggestionActionName),
        candidates: [])
    let view = PartnerChoicesView(frame: .zero)
    view.configure(with: .forMark(mark), onChoose: { _ in })
    return view
}
#endif
