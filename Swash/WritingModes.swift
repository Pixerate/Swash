//
//  WritingModes.swift
//  Swash
//
//  Focus mode (dims all but the current paragraph or sentence), typewriter scrolling (keeps the
//  caret line centred) and distraction-free writing (full screen, no toolbar, a readable column).
//  Focus and typewriter belong to each document (`WritingAids`, `DocumentActivityModel.aids`), seeded
//  from the last choice; distraction-free is per window.
//  All three are writing aids: they apply only while a document is being written
//  (docs/READING_AND_WRITING.md, principle 5).
//

import SwiftUI

/// A writing partner mode in a menu or picker: its symbol and title, with a "Swash Pro" badge when
/// choosing it needs Swash Pro (Ghostwrite without it).
struct WritingPartnerModeMenuLabel: View {
    let mode: WritingPartnerMode
    var needsPro = false

    var body: some View {
        Label(mode.title, image: mode.symbolName)
            .badge(needsPro ? Text("Swash Pro") : nil)
    }
}

#Preview("Mode labels", traits: .sizeThatFitsLayout) {
    VStack(alignment: .leading, spacing: 8) {
        ForEach(WritingPartnerMode.allCases) { mode in
            WritingPartnerModeMenuLabel(mode: mode, needsPro: mode == .ghostwrite)
        }
    }
    .padding()
}

/// Settings › Writing's choice of the mode new documents start with (GOTCHAS #208). Each document
/// then has its own: choosing one in a document (the toolbar switch, Edit › Writing Partner)
/// changes that document only, and this default doesn't change with it.
struct WritingPartnerDefaultModePicker: View {
    @Binding var mode: WritingPartnerMode
    var proBridge: WritingPartnerProBridge = .shared

    var body: some View {
        Picker(selection: $mode) {
            ForEach(WritingPartnerMode.allCases) { mode in
                WritingPartnerModeMenuLabel(mode: mode, needsPro: proBridge.needsPro(mode)).tag(mode)
            }
        } label: {
            Text("New Documents")
            Text("Each document keeps its own mode, chosen from Writing Partner while writing.")
        }
    }
}

#Preview("Default mode picker", traits: .sizeThatFitsLayout) {
    @Previewable @State var mode = WritingPartnerMode.copyedit
    Form {
        WritingPartnerDefaultModePicker(mode: $mode, proBridge: .preview(isSubscribed: false))
    }
    .frame(width: 460)
}

/// Optional writing-craft style brief selector for Ghostwrite mode (#511).
struct WritingPartnerGhostwriteStylePicker: View {
    @Binding var style: JazzGhostwriteStyle

    var body: some View {
        Picker(selection: $style) {
            ForEach(JazzGhostwriteStyle.allCases) { option in
                Text(option.title).tag(option)
            }
        } label: {
            Text("Ghostwrite Style")
            Text(style.summary)
        }
    }
}

#Preview("Ghostwrite style picker", traits: .sizeThatFitsLayout) {
    @Previewable @State var style = JazzGhostwriteStyle.general
    Form {
        WritingPartnerGhostwriteStylePicker(style: $style)
    }
    .frame(width: 460)
}

/// Regional English spelling variant selector (#SWA-182). Affects local spell checking and
/// on-device Copyedit even when the Writing Partner is off for new documents.
struct WritingPartnerEnglishDialectPicker: View {
    @Binding var dialect: EnglishDialect

    var body: some View {
        Picker(selection: $dialect) {
            ForEach(EnglishDialect.allCases) { option in
                Text(option.pickerTitle()).tag(option)
            }
        } label: {
            Text("English Spelling")
            Text("Applies to spell checking and on-device Writing Partner.")
        }
    }
}

#Preview("English spelling picker", traits: .sizeThatFitsLayout) {
    @Previewable @State var dialect = EnglishDialect.automatic
    Form {
        WritingPartnerEnglishDialectPicker(dialect: $dialect)
    }
    .frame(width: 460)
}

#if os(iOS)
/// Opens the Swash Pro paywall from an iPadOS hardware-keyboard menu command (GOTCHAS #142).
struct ProPaywallAction {
    let show: () -> Void
    func callAsFunction() { show() }
}

struct ProPaywallActionKey: FocusedValueKey {
    typealias Value = ProPaywallAction
}

extension FocusedValues {
    var showProPaywall: ProPaywallAction? {
        get { self[ProPaywallActionKey.self] }
        set { self[ProPaywallActionKey.self] = newValue }
    }
}

/// iPadOS Edit › Writing Partner commands and hardware keyboard shortcuts (`⌃⌥⌘0/1/2`, #269).
struct IOSWritingPartnerCommands: Commands {
    @AppStorage(WritingPartnerDefaults.mode) private var storedPartnerMode: WritingPartnerMode = .copyedit
    @FocusedValue(\.documentActivity) private var activity
    @FocusedValue(\.showProPaywall) private var showProPaywall
    /// The focused document's own mode: the commands change that document only (GOTCHAS #208)
    @FocusedValue(\.writingPartnerMode) private var partnerMode

    private var proBridge: WritingPartnerProBridge { .shared }
    private var effectiveMode: WritingPartnerMode {
        proBridge.effectiveMode(for: partnerMode?.storedMode(default: storedPartnerMode) ?? storedPartnerMode)
    }
    private var isEnabled: Bool { activity != .reading && showProPaywall != nil && partnerMode != nil }

    var body: some Commands {
        CommandGroup(after: .undoRedo) {
            Divider()
            Menu("Writing Partner") {
                ForEach(WritingPartnerMode.allCases) { mode in
                    Toggle(isOn: Binding(
                        get: { effectiveMode == mode },
                        set: { isOn in
                            guard isOn else { return }
                            proBridge.selectMode(mode, for: partnerMode?.model) {
                                showProPaywall?()
                            }
                        }
                    )) {
                        WritingPartnerModeMenuLabel(mode: mode, needsPro: proBridge.needsPro(mode))
                    }
                    .keyboardShortcut(KeyEquivalent(mode.shortcutDigit), modifiers: [.command, .option, .control])
                    .disabled(!isEnabled)
                }
            }
        }
    }
}
#endif

#if os(macOS)
import AppKit
#endif

/// What the editor applies on top of the document's styling.
struct WritingOptions: Equatable {
    var focus: FocusUnit? = nil
    var typewriter = false
    /// Centres the text in a column of `columnWidth` points.
    var readableColumn = false
    /// Width of the readable column (it grows with the text size).
    var columnWidth: CGFloat = WritingOptions.readableWidth

    static let readableWidth: CGFloat = EditorTypography.readableWidth
}

extension WritingOptions {
    /// The options for a document in `activity`. Focus dimming and typewriter scrolling are writing
    /// aids, so a document being read gets neither; the readable column is layout from
    /// Settings › Appearance and applies in both states, so nothing reflows at the switch
    /// (docs/READING_AND_WRITING.md, principles 2 and 5).
    init(activity: DocumentActivity, focus: FocusUnit?, typewriter: Bool, readableColumn: Bool,
         columnWidth: CGFloat = WritingOptions.readableWidth) {
        let isWriting = activity == .writing
        self.init(focus: isWriting ? focus : nil, typewriter: isWriting && typewriter,
                  readableColumn: readableColumn, columnWidth: columnWidth)
    }
}

extension FocusUnit {
    /// The part of `text` that stays at full strength around `selection`.
    static func range(_ unit: FocusUnit, around selection: NSRange, in text: NSString) -> NSRange {
        let paragraph = text.paragraphRange(for: selection)
        guard unit == .sentence, paragraph.length > 0 else { return paragraph }
        var sentences: [NSRange] = []
        text.enumerateSubstrings(in: paragraph, options: [.bySentences, .substringNotRequired]) { _, _, enclosing, _ in
            sentences.append(enclosing)
        }
        guard let last = sentences.last else { return paragraph }
        func sentence(at location: Int) -> NSRange {
            sentences.first { location >= $0.location && location < NSMaxRange($0) } ?? last
        }
        let first = sentence(at: selection.location)
        let end = sentence(at: max(selection.location, NSMaxRange(selection) - 1))
        return NSUnionRange(first, end)
    }
}

struct DistractionFreeToggle {
    let isOn: Bool
    let toggle: () -> Void
}

/// Whether the focused document is being read or written, for the Writing menu.
struct DocumentActivityKey: FocusedValueKey {
    typealias Value = DocumentActivity
}

struct DistractionFreeToggleKey: FocusedValueKey {
    typealias Value = DistractionFreeToggle
}

extension FocusedValues {
    var distractionFreeToggle: DistractionFreeToggle? {
        get { self[DistractionFreeToggleKey.self] }
        set { self[DistractionFreeToggleKey.self] = newValue }
    }
}

/// The focused document's writing aids, for the Writing menu and its shortcuts. It carries the
/// model, not a closure: a closure published as a focused value looks new on every pass and loops
/// the scene (GOTCHAS #116, #142), while this changes only with the aids or the document.
struct WritingAidsControl {
    let aids: WritingAids
    let model: DocumentActivityModel

    @MainActor init(_ model: DocumentActivityModel) {
        self.aids = model.aids
        self.model = model
    }

    /// Changes the document's aids and remembers the change as the starting point.
    @MainActor func change(_ aids: WritingAids) { model.changeAids(aids) }
}

struct WritingAidsControlKey: FocusedValueKey {
    typealias Value = WritingAidsControl
}

extension FocusedValues {
    var writingAids: WritingAidsControl? {
        get { self[WritingAidsControlKey.self] }
        set { self[WritingAidsControlKey.self] = newValue }
    }
}

/// The focused document's writing partner mode, for Edit › Writing Partner and ⌃⌥⌘0/1/2 (GOTCHAS
/// #208). Like `WritingAidsControl` it carries the model, not a closure, so it changes only with
/// the mode or the document (GOTCHAS #116, #142).
struct WritingPartnerModeControl {
    /// The mode chosen in the document, or nil while it follows the default.
    let chosen: WritingPartnerMode?
    let model: DocumentActivityModel

    @MainActor init(_ model: DocumentActivityModel) {
        self.chosen = model.chosenPartnerMode
        self.model = model
    }

    /// The document's mode before Swash Pro gating, given the default.
    func storedMode(default defaultMode: WritingPartnerMode) -> WritingPartnerMode {
        chosen ?? defaultMode
    }
}

struct WritingPartnerModeControlKey: FocusedValueKey {
    typealias Value = WritingPartnerModeControl
}

extension FocusedValues {
    var writingPartnerMode: WritingPartnerModeControl? {
        get { self[WritingPartnerModeControlKey.self] }
        set { self[WritingPartnerModeControlKey.self] = newValue }
    }
}

extension DocumentActivityModel {
    /// A binding to this document's aids: setting it is `changeAids(_:)`, which remembers the change.
    var aidsBinding: Binding<WritingAids> {
        Binding(get: { self.aids }, set: { self.changeAids($0) })
    }
}

extension FocusedValues {
    var documentActivity: DocumentActivity? {
        get { self[DocumentActivityKey.self] }
        set { self[DocumentActivityKey.self] = newValue }
    }
}

/// What the Writing menu (View › Focus Mode, Typewriter Scrolling, Distraction-Free Writing) offers
/// for the focused document. While it's being read the items are disabled, still showing the state
/// writing will start with (READING_AND_WRITING_PLAN.md, section 2). With no document focused, Focus
/// and Typewriter stay available: they set what writing starts with (plan section 4).
struct WritingMenuState: Equatable {
    let aidsEnabled: Bool
    let distractionFreeEnabled: Bool

    init(activity: DocumentActivity?, hasDistractionFreeToggle: Bool) {
        aidsEnabled = activity != .reading
        distractionFreeEnabled = hasDistractionFreeToggle && activity != .reading
    }
}

/// View › Focus Mode, Typewriter Scrolling and Distraction-Free Writing. Focus and Typewriter change
/// the focused document's aids (and remember the change as the starting point); with no document
/// focused, they change the starting point alone.
struct WritingModeCommands: Commands {
    @AppStorage(WritingDefaults.focusMode) private var focusMode = false
    @AppStorage(WritingDefaults.focusUnit) private var focusUnit: FocusUnit = .paragraph
    @AppStorage(WritingDefaults.typewriterScrolling) private var typewriterScrolling = false
    @FocusedValue(\.distractionFreeToggle) private var distractionFree
    @FocusedValue(\.documentActivity) private var activity
    @FocusedValue(\.writingAids) private var documentAids

    /// The focused document's aids, or the starting point with no document focused.
    private var aids: Binding<WritingAids> {
        if let documentAids {
            return Binding(get: { documentAids.aids }, set: { documentAids.change($0) })
        }
        return Binding(
            get: { WritingAids(focusMode: focusMode, focusUnit: focusUnit, typewriter: typewriterScrolling) },
            set: { aids in
                focusMode = aids.focusMode
                focusUnit = aids.focusUnit
                typewriterScrolling = aids.typewriter
            }
        )
    }

    var body: some Commands {
        let state = WritingMenuState(activity: activity, hasDistractionFreeToggle: distractionFree != nil)
        let aids = self.aids
        CommandGroup(before: .toolbar) {
            Toggle("Focus Mode", isOn: aids.focusMode)
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(!state.aidsEnabled)
            // The unit only matters while Focus Mode is on (#381)
            if aids.wrappedValue.focusMode {
                Picker("Focus On", selection: aids.focusUnit) {
                    ForEach(FocusUnit.allCases) { unit in
                        Text(unit.title).tag(unit)
                    }
                }
                .disabled(!state.aidsEnabled)
            }
            Toggle("Typewriter Scrolling", isOn: aids.typewriter)
                .keyboardShortcut("t", modifiers: [.command, .control])
                .disabled(!state.aidsEnabled)
            Button(distractionFree?.isOn == true ? "Exit Distraction-Free Writing" : "Distraction-Free Writing") {
                distractionFree?.toggle()
            }
            .keyboardShortcut("f", modifiers: [.command, .control, .shift])
            .disabled(!state.distractionFreeEnabled)
            Divider()
        }
    }
}

#if os(macOS)
extension SwashTextView.Coordinator {
    /// Applies changed writing options to the text view. Turning Focus on fades the dimming in
    /// rather than snapping, as it does when the document enters writing (plan section 3, item 3).
    func applyWritingOptions(_ options: WritingOptions, in textView: NSTextView) {
        guard options != lastWritingOptions else { return }
        let fadesFocusIn = lastWritingOptions.focus == nil && options.focus != nil
        lastWritingOptions = options
        updateWritingInsets(in: textView)
        if fadesFocusIn { Self.fadeNextDraw(of: textView) }
        applyFocus(in: textView)
        centerCaret(in: textView)
    }

    /// How long Focus dimming takes to fade in.
    static let focusFadeDuration: CFTimeInterval = 0.2

    /// Cross-fades what `textView` draws next, so a change of colour (Focus dimming) fades in.
    static func fadeNextDraw(of textView: NSTextView) {
        guard let layer = textView.enclosingScrollView?.contentView.layer ?? textView.layer else { return }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = focusFadeDuration
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(fade, forKey: "focusFade")
    }

    /// Typewriter scrolling needs half a screen of space above and below the text so the first and
    /// last lines can be centred; the readable column insets the sides. Turning typewriter on or off
    /// moves the scroll origin by the change in the top inset in the same pass, so the text stays
    /// where it is (typewriter turns on as the document enters writing, plan section 3, item 2).
    func updateWritingInsets(in textView: NSTextView) {
        guard let scrollView = textView.enclosingScrollView else { return }
        let clip = scrollView.contentView
        let options = parent.writingOptions
        let width = options.readableColumn ? max(20, ((clip.bounds.width - options.columnWidth) / 2).rounded()) : 20
        let height = options.typewriter ? max(20, (clip.bounds.height / 2).rounded()) : 20
        let inset = NSSize(width: width, height: height)
        let typewriterChanged = insetsAllowTypewriter.map { $0 != options.typewriter } ?? false
        insetsAllowTypewriter = options.typewriter
        let previous = textView.textContainerInset
        guard previous != inset else { return }
        textView.textContainerInset = inset
        let shift = inset.height - previous.height
        if typewriterChanged, shift != 0 {
            // The frame grows (or shrinks) by the insets first, so the clip view can reach the new origin
            textView.sizeToFit()
            let y = max(0, clip.bounds.origin.y + shift)
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
            scrollView.reflectScrolledClipView(clip)
            lastKnownScrollOrigin = clip.bounds.origin
        }
        centerCaret(in: textView)
    }

    /// Holds typewriter centring as the document enters writing: the text stays where it was
    /// read, and centring starts with the first edit or caret move after the trigger that entered
    /// writing has placed its caret (a click's tracking loop runs in the event-tracking mode, so
    /// the hold is armed on the next pass of the default mode).
    func holdCaretCentringForEntry() {
        isCaretCentringHeld = true
        isCaretCentringHoldArmed = false
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            guard let self, self.isCaretCentringHeld else { return }
            self.isCaretCentringHoldArmed = true
        }
    }

    /// The caret moved, or the text changed, after entering writing: centring starts again, and its
    /// first scroll is animated.
    func releaseCaretCentringHold() {
        guard isCaretCentringHeld, isCaretCentringHoldArmed else { return }
        isCaretCentringHeld = false
        isCaretCentringHoldArmed = false
        animatesNextCentring = true
    }

    /// Dims everything outside the focused paragraph or sentence. Temporary attributes leave the
    /// document's styling alone; markers hidden with a clear colour stay hidden.
    func applyFocus(in textView: NSTextView) {
        guard let layoutManager = textView.layoutManager, let storage = textView.textStorage else { return }
        let whole = NSRange(location: 0, length: storage.length)
        layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: whole)
        guard let unit = parent.writingOptions.focus, storage.length > 0 else { return }
        let focus = FocusUnit.range(unit, around: textView.selectedRange(), in: storage.string as NSString)
        let dimmed = [NSRange(location: 0, length: focus.location),
                      NSRange(location: NSMaxRange(focus), length: storage.length - NSMaxRange(focus))]
        let color = NSColor.tertiaryLabelColor
        for range in dimmed where range.length > 0 {
            storage.enumerateAttribute(.foregroundColor, in: range, options: []) { value, run, _ in
                if (value as? NSColor) == .clear { return }
                layoutManager.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: run)
            }
        }
    }

    /// Scrolls so the caret's line sits in the middle of the view (not while the mouse is selecting,
    /// nor while centring is held after entering writing).
    func centerCaret(in textView: NSTextView) {
        guard parent.writingOptions.typewriter, !isCaretCentringHeld, NSEvent.pressedMouseButtons & 1 == 0,
              let layoutManager = textView.layoutManager, let storage = textView.textStorage,
              let scrollView = textView.enclosingScrollView else { return }
        let location = textView.selectedRange().location
        var line: NSRect
        if location >= storage.length, !layoutManager.extraLineFragmentRect.isEmpty {
            line = layoutManager.extraLineFragmentRect
        } else if layoutManager.numberOfGlyphs > 0 {
            let glyph = layoutManager.glyphIndexForCharacter(at: min(location, storage.length - 1))
            line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        } else {
            return
        }
        line.origin.y += textView.textContainerOrigin.y
        let clip = scrollView.contentView
        let maxY = max(0, textView.frame.height - clip.bounds.height)
        let y = min(max(0, (line.midY - clip.bounds.height / 2).rounded()), maxY)
        let animated = animatesNextCentring
        animatesNextCentring = false
        guard abs(clip.bounds.origin.y - y) > 0.5 else { return }
        let target = NSPoint(x: clip.bounds.origin.x, y: y)
        // An off-screen window doesn't run the animation, so it would never get there
        if animated, textView.window?.isVisible == true {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25
                context.allowsImplicitAnimation = true
                clip.animator().setBoundsOrigin(target)
            } completionHandler: { [weak scrollView] in
                scrollView?.reflectScrolledClipView(clip)
            }
        } else {
            clip.scroll(to: target)
            scrollView.reflectScrolledClipView(clip)
        }
    }
}
#endif
